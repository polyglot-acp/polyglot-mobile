/*
 * Minimal JNI glue bridging Android Kotlin (`KeyringBridgeHandler` /
 * `KeyringKeystoreWrapper`) to `libkeyring_ffi.so` via dynamic `dlopen`.
 *
 * Threading & safety invariants (aligned with `keyring_ffi.h`):
 * - All 7 `keyring_*` C-ABI symbols are loaded dynamically with
 *   `dlopen("libkeyring_ffi.so", RTLD_NOW)` so builds without a bundled Rust
 *   `.so` fail closed with structured `vault_unavailable` JSON rather than
 *   crashing at startup.
 * - Host callbacks (`wrap_kek`, `unwrap_kek`, `delete_kek`) may execute on any
 *   native OS thread (including Rust Tokio workers); each callback calls
 *   `GetEnv` / `AttachCurrentThread`, clears any pending Java exception before
 *   returning to Rust, and detaches if it attached the thread.
 * - Plaintext KEK byte arrays created on the Java heap are explicitly zeroed
 *   before releasing their local references.
 * - Teardown calls `keyring_destroy(handle)` FIRST (draining all in-flight
 *   callbacks and stopping the Tokio runtime) and ONLY THEN calls
 *   `DeleteGlobalRef(wrapper)` and `free(ctx)` to prevent UAF.
 */

#include <dlfcn.h>
#include <jni.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct KeyringHandle KeyringHandle;

typedef int32_t (*KeyringWrapKekFn)(
    void* user_data,
    const uint8_t* plaintext_ptr,
    size_t plaintext_len,
    uint8_t* out_buf,
    size_t out_cap,
    size_t* out_len);

typedef int32_t (*KeyringUnwrapKekFn)(
    void* user_data,
    const uint8_t* wrapped_ptr,
    size_t wrapped_len,
    uint8_t* out_buf,
    size_t out_cap,
    size_t* out_len);

typedef int32_t (*KeyringDeleteKekFn)(void* user_data);

typedef struct KeyringKeyWrapCallbacks {
    void* user_data;
    KeyringWrapKekFn wrap_kek;
    KeyringUnwrapKekFn unwrap_kek;
    KeyringDeleteKekFn delete_kek;
} KeyringKeyWrapCallbacks;

typedef uint32_t (*KeyringProtocolVersionFn)(void);
typedef KeyringHandle* (*KeyringCreateWithCallbacksFn)(
    const char* config_json,
    const KeyringKeyWrapCallbacks* callbacks,
    char** out_error_json);
typedef KeyringHandle* (*KeyringCreateDefaultFn)(
    const char* config_json,
    char** out_error_json);
typedef char* (*KeyringCallJsonFn)(
    KeyringHandle* handle,
    const char* request_json);
typedef void (*KeyringFreeStringFn)(char* ptr);
typedef void (*KeyringDestroyFn)(KeyringHandle* handle);

typedef struct KeyringSymbols {
    void* lib_handle;
    int attempted;
    int loaded;
    KeyringProtocolVersionFn protocol_version;
    KeyringCreateWithCallbacksFn create_with_callbacks;
    KeyringCreateDefaultFn create_default;
    KeyringCallJsonFn call_control_json;
    KeyringCallJsonFn call_data_json;
    KeyringFreeStringFn free_string;
    KeyringDestroyFn destroy;
} KeyringSymbols;

typedef struct JniKeyringContext {
    JavaVM* jvm;
    jobject wrapper_global_ref;
    jmethodID wrap_method;
    jmethodID unwrap_method;
    jmethodID delete_method;
    KeyringHandle* rust_handle;
} JniKeyringContext;

static pthread_mutex_t g_symbols_mutex = PTHREAD_MUTEX_INITIALIZER;
static KeyringSymbols g_syms = {0};
static JavaVM* g_jvm = NULL;

static const char* kVaultUnavailableJson =
    "{\"version\":1,\"ok\":false,\"error\":{\"code\":\"vault_unavailable\","
    "\"message\":\"libkeyring_ffi.so is not available in this build.\"}}";

static const char* kInvalidHandleJson =
    "{\"version\":1,\"ok\":false,\"error\":{\"code\":\"vault_unavailable\","
    "\"message\":\"Keyring native handle is not initialized.\"}}";

static const char* kInvalidArgJson =
    "{\"version\":1,\"ok\":false,\"error\":{\"code\":\"invalid_request\","
    "\"message\":\"Invalid native UTF-8 request buffer.\"}}";

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* reserved) {
    (void)reserved;
    g_jvm = vm;
    return JNI_VERSION_1_6;
}

static int ensure_keyring_symbols(void) {
    pthread_mutex_lock(&g_symbols_mutex);
    if (g_syms.attempted) {
        int loaded = g_syms.loaded;
        pthread_mutex_unlock(&g_symbols_mutex);
        return loaded;
    }
    g_syms.attempted = 1;

    void* handle = dlopen("libkeyring_ffi.so", RTLD_NOW);
    if (handle == NULL) {
        pthread_mutex_unlock(&g_symbols_mutex);
        return 0;
    }

    KeyringProtocolVersionFn protocol_version =
        (KeyringProtocolVersionFn)dlsym(handle, "keyring_protocol_version");
    KeyringCreateWithCallbacksFn create_with_callbacks =
        (KeyringCreateWithCallbacksFn)dlsym(handle, "keyring_create_with_callbacks");
    KeyringCreateDefaultFn create_default =
        (KeyringCreateDefaultFn)dlsym(handle, "keyring_create_default");
    KeyringCallJsonFn call_control_json =
        (KeyringCallJsonFn)dlsym(handle, "keyring_call_control_json");
    KeyringCallJsonFn call_data_json =
        (KeyringCallJsonFn)dlsym(handle, "keyring_call_data_json");
    KeyringFreeStringFn free_string =
        (KeyringFreeStringFn)dlsym(handle, "keyring_free_string");
    KeyringDestroyFn destroy =
        (KeyringDestroyFn)dlsym(handle, "keyring_destroy");

    if (protocol_version == NULL ||
        create_with_callbacks == NULL ||
        create_default == NULL ||
        call_control_json == NULL ||
        call_data_json == NULL ||
        free_string == NULL ||
        destroy == NULL) {
        dlclose(handle);
        pthread_mutex_unlock(&g_symbols_mutex);
        return 0;
    }

    g_syms.lib_handle = handle;
    g_syms.protocol_version = protocol_version;
    g_syms.create_with_callbacks = create_with_callbacks;
    g_syms.create_default = create_default;
    g_syms.call_control_json = call_control_json;
    g_syms.call_data_json = call_data_json;
    g_syms.free_string = free_string;
    g_syms.destroy = destroy;
    g_syms.loaded = 1;

    pthread_mutex_unlock(&g_symbols_mutex);
    return 1;
}

static int acquire_jni_env(JavaVM* jvm, JNIEnv** out_env, int* out_attached) {
    *out_env = NULL;
    *out_attached = 0;
    if (jvm == NULL) {
        return 0;
    }
    jint rc = (*jvm)->GetEnv(jvm, (void**)out_env, JNI_VERSION_1_6);
    if (rc == JNI_OK && *out_env != NULL) {
        return 1;
    }
    if (rc == JNI_EDETACHED) {
        JavaVMAttachArgs args;
        args.version = JNI_VERSION_1_6;
        args.name = "keyring-ffi-cb";
        args.group = NULL;
        if ((*jvm)->AttachCurrentThread(jvm, out_env, &args) == JNI_OK && *out_env != NULL) {
            *out_attached = 1;
            return 1;
        }
    }
    return 0;
}

static void zero_java_byte_array(JNIEnv* env, jbyteArray arr) {
    if (arr == NULL) {
        return;
    }
    jsize len = (*env)->GetArrayLength(env, arr);
    if (len <= 0) {
        return;
    }
    jbyte zeros[64];
    memset(zeros, 0, sizeof(zeros));
    jsize offset = 0;
    while (offset < len) {
        jsize chunk = len - offset;
        if (chunk > (jsize)sizeof(zeros)) {
            chunk = (jsize)sizeof(zeros);
        }
        (*env)->SetByteArrayRegion(env, arr, offset, chunk, zeros);
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
            break;
        }
        offset += chunk;
    }
}

static int32_t jni_wrap_kek(
    void* user_data,
    const uint8_t* plaintext_ptr,
    size_t plaintext_len,
    uint8_t* out_buf,
    size_t out_cap,
    size_t* out_len) {
    if (user_data == NULL || plaintext_ptr == NULL || out_buf == NULL || out_len == NULL ||
        plaintext_len == 0 || plaintext_len > (size_t)INT32_MAX) {
        return -1;
    }
    JniKeyringContext* ctx = (JniKeyringContext*)user_data;
    JNIEnv* env = NULL;
    int attached = 0;
    if (!acquire_jni_env(ctx->jvm, &env, &attached)) {
        return -2;
    }

    int32_t status = -3;
    jsize res_len = 0;
    jbyteArray in_arr = (*env)->NewByteArray(env, (jsize)plaintext_len);
    jbyteArray res_arr = NULL;
    if (in_arr == NULL || (*env)->ExceptionCheck(env)) {
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
        }
        goto cleanup;
    }

    (*env)->SetByteArrayRegion(env, in_arr, 0, (jsize)plaintext_len, (const jbyte*)plaintext_ptr);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        goto cleanup;
    }

    res_arr = (jbyteArray)(*env)->CallObjectMethod(
        env,
        ctx->wrapper_global_ref,
        ctx->wrap_method,
        in_arr);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        goto cleanup;
    }
    if (res_arr == NULL) {
        status = -4;
        goto cleanup;
    }

    res_len = (*env)->GetArrayLength(env, res_arr);
    if (res_len <= 0 || (size_t)res_len > out_cap) {
        status = -5;
        goto cleanup;
    }

    (*env)->GetByteArrayRegion(env, res_arr, 0, res_len, (jbyte*)out_buf);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        status = -6;
        goto cleanup;
    }

    *out_len = (size_t)res_len;
    status = 0;

cleanup:
    if (in_arr != NULL) {
        zero_java_byte_array(env, in_arr);
        (*env)->DeleteLocalRef(env, in_arr);
    }
    if (res_arr != NULL) {
        (*env)->DeleteLocalRef(env, res_arr);
    }
    if (attached) {
        (*ctx->jvm)->DetachCurrentThread(ctx->jvm);
    }
    return status;
}

static int32_t jni_unwrap_kek(
    void* user_data,
    const uint8_t* wrapped_ptr,
    size_t wrapped_len,
    uint8_t* out_buf,
    size_t out_cap,
    size_t* out_len) {
    if (user_data == NULL || wrapped_ptr == NULL || out_buf == NULL || out_len == NULL ||
        wrapped_len == 0 || wrapped_len > (size_t)INT32_MAX) {
        return -1;
    }
    JniKeyringContext* ctx = (JniKeyringContext*)user_data;
    JNIEnv* env = NULL;
    int attached = 0;
    if (!acquire_jni_env(ctx->jvm, &env, &attached)) {
        return -2;
    }

    int32_t status = -3;
    jsize res_len = 0;
    jbyteArray in_arr = (*env)->NewByteArray(env, (jsize)wrapped_len);
    jbyteArray res_arr = NULL;
    if (in_arr == NULL || (*env)->ExceptionCheck(env)) {
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
        }
        goto cleanup;
    }

    (*env)->SetByteArrayRegion(env, in_arr, 0, (jsize)wrapped_len, (const jbyte*)wrapped_ptr);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        goto cleanup;
    }

    res_arr = (jbyteArray)(*env)->CallObjectMethod(
        env,
        ctx->wrapper_global_ref,
        ctx->unwrap_method,
        in_arr);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        goto cleanup;
    }
    if (res_arr == NULL) {
        status = -4;
        goto cleanup;
    }

    res_len = (*env)->GetArrayLength(env, res_arr);
    if (res_len <= 0 || (size_t)res_len > out_cap) {
        status = -5;
        goto cleanup;
    }

    (*env)->GetByteArrayRegion(env, res_arr, 0, res_len, (jbyte*)out_buf);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        status = -6;
        goto cleanup;
    }

    *out_len = (size_t)res_len;
    status = 0;

cleanup:
    if (in_arr != NULL) {
        (*env)->DeleteLocalRef(env, in_arr);
    }
    if (res_arr != NULL) {
        zero_java_byte_array(env, res_arr);
        (*env)->DeleteLocalRef(env, res_arr);
    }
    if (attached) {
        (*ctx->jvm)->DetachCurrentThread(ctx->jvm);
    }
    return status;
}

static int32_t jni_delete_kek(void* user_data) {
    if (user_data == NULL) {
        return -1;
    }
    JniKeyringContext* ctx = (JniKeyringContext*)user_data;
    JNIEnv* env = NULL;
    int attached = 0;
    if (!acquire_jni_env(ctx->jvm, &env, &attached)) {
        return -2;
    }

    jboolean ok = (*env)->CallBooleanMethod(
        env,
        ctx->wrapper_global_ref,
        ctx->delete_method);
    int32_t status = (ok == JNI_TRUE) ? 0 : -3;
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        status = -4;
    }

    if (attached) {
        (*ctx->jvm)->DetachCurrentThread(ctx->jvm);
    }
    return status;
}

static char* copy_jbytearray_as_cstring(JNIEnv* env, jbyteArray arr) {
    if (arr == NULL) {
        return NULL;
    }
    jsize len = (*env)->GetArrayLength(env, arr);
    if (len < 0) {
        return NULL;
    }
    char* buf = (char*)malloc((size_t)len + 1);
    if (buf == NULL) {
        return NULL;
    }
    if (len > 0) {
        (*env)->GetByteArrayRegion(env, arr, 0, len, (jbyte*)buf);
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
            free(buf);
            return NULL;
        }
    }
    buf[len] = '\0';
    return buf;
}

static jbyteArray cstring_to_jbytearray(JNIEnv* env, const char* str) {
    const char* safe = (str != NULL) ? str : kVaultUnavailableJson;
    size_t len = strlen(safe);
    jbyteArray out = (*env)->NewByteArray(env, (jsize)len);
    if (out == NULL) {
        return NULL;
    }
    if (len > 0) {
        (*env)->SetByteArrayRegion(env, out, 0, (jsize)len, (const jbyte*)safe);
    }
    return out;
}

static void store_error_out(JNIEnv* env, jobjectArray error_out, const char* json) {
    if (error_out == NULL || json == NULL) {
        return;
    }
    if ((*env)->GetArrayLength(env, error_out) < 1) {
        return;
    }
    jbyteArray err_bytes = cstring_to_jbytearray(env, json);
    if (err_bytes != NULL) {
        (*env)->SetObjectArrayElement(env, error_out, 0, err_bytes);
        (*env)->DeleteLocalRef(env, err_bytes);
    }
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
    }
}

JNIEXPORT jboolean JNICALL
Java_dev_polyglot_polyglot_1mobile_KeyringNativeBridge_nativeIsLibraryAvailable(
    JNIEnv* env,
    jobject thiz) {
    (void)env;
    (void)thiz;
    return ensure_keyring_symbols() ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jlong JNICALL
Java_dev_polyglot_polyglot_1mobile_KeyringNativeBridge_nativeCreateWithCallbacks(
    JNIEnv* env,
    jobject thiz,
    jbyteArray config_json_utf8,
    jobject wrapper_obj,
    jobjectArray error_out) {
    (void)thiz;
    if (!ensure_keyring_symbols()) {
        store_error_out(env, error_out, kVaultUnavailableJson);
        return 0;
    }
    if (config_json_utf8 == NULL || wrapper_obj == NULL) {
        store_error_out(env, error_out, kInvalidArgJson);
        return 0;
    }

    JavaVM* jvm = g_jvm;
    if (jvm == NULL && (*env)->GetJavaVM(env, &jvm) != JNI_OK) {
        store_error_out(env, error_out, kVaultUnavailableJson);
        return 0;
    }

    jclass wrapper_cls = (*env)->GetObjectClass(env, wrapper_obj);
    if (wrapper_cls == NULL) {
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
        }
        store_error_out(env, error_out, kVaultUnavailableJson);
        return 0;
    }

    jmethodID wrap_mid = (*env)->GetMethodID(env, wrapper_cls, "wrapKek", "([B)[B");
    jmethodID unwrap_mid = (*env)->GetMethodID(env, wrapper_cls, "unwrapKek", "([B)[B");
    jmethodID delete_mid = (*env)->GetMethodID(env, wrapper_cls, "deleteKek", "()Z");
    (*env)->DeleteLocalRef(env, wrapper_cls);

    if (wrap_mid == NULL || unwrap_mid == NULL || delete_mid == NULL ||
        (*env)->ExceptionCheck(env)) {
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
        }
        store_error_out(env, error_out, kVaultUnavailableJson);
        return 0;
    }

    char* cfg_cstr = copy_jbytearray_as_cstring(env, config_json_utf8);
    if (cfg_cstr == NULL) {
        store_error_out(env, error_out, kInvalidArgJson);
        return 0;
    }

    JniKeyringContext* ctx = (JniKeyringContext*)calloc(1, sizeof(JniKeyringContext));
    if (ctx == NULL) {
        free(cfg_cstr);
        store_error_out(env, error_out, kVaultUnavailableJson);
        return 0;
    }

    ctx->jvm = jvm;
    ctx->wrapper_global_ref = (*env)->NewGlobalRef(env, wrapper_obj);
    ctx->wrap_method = wrap_mid;
    ctx->unwrap_method = unwrap_mid;
    ctx->delete_method = delete_mid;

    if (ctx->wrapper_global_ref == NULL) {
        free(cfg_cstr);
        free(ctx);
        store_error_out(env, error_out, kVaultUnavailableJson);
        return 0;
    }

    KeyringKeyWrapCallbacks callbacks;
    callbacks.user_data = ctx;
    callbacks.wrap_kek = jni_wrap_kek;
    callbacks.unwrap_kek = jni_unwrap_kek;
    callbacks.delete_kek = jni_delete_kek;

    char* err_json = NULL;
    KeyringHandle* rust_handle = g_syms.create_with_callbacks(cfg_cstr, &callbacks, &err_json);
    free(cfg_cstr);

    if (rust_handle == NULL) {
        if (err_json != NULL) {
            store_error_out(env, error_out, err_json);
            g_syms.free_string(err_json);
        } else {
            store_error_out(env, error_out, kVaultUnavailableJson);
        }
        (*env)->DeleteGlobalRef(env, ctx->wrapper_global_ref);
        free(ctx);
        return 0;
    }

    if (err_json != NULL) {
        g_syms.free_string(err_json);
    }
    ctx->rust_handle = rust_handle;
    return (jlong)(uintptr_t)ctx;
}

static void secure_zero_cstring(char* str) {
    if (str == NULL) {
        return;
    }
    volatile unsigned char* p = (volatile unsigned char*)str;
    while (*p != '\0') {
        *p++ = 0;
    }
}

static jbyteArray dispatch_plane_json(
    JNIEnv* env,
    jlong handle_ptr,
    jbyteArray request_json_utf8,
    int is_control) {
    if (!ensure_keyring_symbols()) {
        return cstring_to_jbytearray(env, kVaultUnavailableJson);
    }
    if (handle_ptr == 0) {
        return cstring_to_jbytearray(env, kInvalidHandleJson);
    }
    char* req_cstr = copy_jbytearray_as_cstring(env, request_json_utf8);
    if (req_cstr == NULL) {
        return cstring_to_jbytearray(env, kInvalidArgJson);
    }

    JniKeyringContext* ctx = (JniKeyringContext*)(uintptr_t)handle_ptr;
    char* resp_cstr = is_control
        ? g_syms.call_control_json(ctx->rust_handle, req_cstr)
        : g_syms.call_data_json(ctx->rust_handle, req_cstr);
    secure_zero_cstring(req_cstr);
    free(req_cstr);

    jbyteArray out = cstring_to_jbytearray(env, resp_cstr);
    if (resp_cstr != NULL) {
        g_syms.free_string(resp_cstr);
    }
    return out;
}

JNIEXPORT jbyteArray JNICALL
Java_dev_polyglot_polyglot_1mobile_KeyringNativeBridge_nativeCallControlJson(
    JNIEnv* env,
    jobject thiz,
    jlong handle_ptr,
    jbyteArray request_json_utf8) {
    (void)thiz;
    return dispatch_plane_json(env, handle_ptr, request_json_utf8, 1);
}

JNIEXPORT jbyteArray JNICALL
Java_dev_polyglot_polyglot_1mobile_KeyringNativeBridge_nativeCallDataJson(
    JNIEnv* env,
    jobject thiz,
    jlong handle_ptr,
    jbyteArray request_json_utf8) {
    (void)thiz;
    return dispatch_plane_json(env, handle_ptr, request_json_utf8, 0);
}

JNIEXPORT void JNICALL
Java_dev_polyglot_polyglot_1mobile_KeyringNativeBridge_nativeDestroy(
    JNIEnv* env,
    jobject thiz,
    jlong handle_ptr) {
    (void)thiz;
    if (handle_ptr == 0) {
        return;
    }
    JniKeyringContext* ctx = (JniKeyringContext*)(uintptr_t)handle_ptr;
    if (ensure_keyring_symbols() && ctx->rust_handle != NULL) {
        /* Drain all in-flight Tokio callbacks before releasing the global ref. */
        g_syms.destroy(ctx->rust_handle);
        ctx->rust_handle = NULL;
    }
    if (ctx->wrapper_global_ref != NULL) {
        (*env)->DeleteGlobalRef(env, ctx->wrapper_global_ref);
        ctx->wrapper_global_ref = NULL;
    }
    free(ctx);
}
