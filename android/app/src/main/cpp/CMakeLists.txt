cmake_minimum_required(VERSION 3.22.1)
project(keyring_jni C)

add_library(keyring_jni SHARED keyring_jni.c)

target_compile_options(keyring_jni PRIVATE -Wall -Wextra -Werror)
target_link_options(keyring_jni PRIVATE -Wl,-z,max-page-size=16384)

find_library(dl-lib dl)

target_link_libraries(keyring_jni ${dl-lib})
