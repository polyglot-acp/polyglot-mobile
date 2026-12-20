#!/usr/bin/env python3
"""Cross-compile Android ARM64 PRoot (libproot.so + libproot_loader.so) via Android NDK.

Downloads SHA-256 verified upstream sources for:
  - termux/proot v5.1.107.105 (GPL-2.0)
  - Samba talloc 2.6.0 (LGPL-3.0 / GPL-3.0)

Compiles them statically linked against talloc using the local Android NDK
aarch64-linux-android28-clang toolchain, and outputs Android jniLibs:
  - android/app/src/main/jniLibs/arm64-v8a/libproot.so
  - android/app/src/main/jniLibs/arm64-v8a/libproot_loader.so

Both `.so` outputs are ignored by Git (`.gitignore`) and packaged into the
sideload APK via `jniLibs.useLegacyPackaging = true` so Android extracts them
into `applicationInfo.nativeLibraryDir` with executable permissions.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tarfile
import urllib.request
import zipfile
from pathlib import Path

PROOT_VERSION = "5.1.107.105"
PROOT_URL = f"https://github.com/termux/proot/archive/v{PROOT_VERSION}.zip"
PROOT_SHA256 = "d41ccba799f2998b19f13b89cf1bcc756cdd1f264f8d74f41fbf6bcf77990971"

TALLOC_VERSION = "2.6.0"
TALLOC_URL = f"https://www.samba.org/ftp/talloc/talloc-{TALLOC_VERSION}.tar.gz"
TALLOC_SHA256 = "26e4cfaaf37ef924b453079fcc08ef5deb612caf6579b11fe29ebedd6f60d93d"

PROOT_SOURCES = [
    "cli/cli.c",
    "cli/proot.c",
    "cli/note.c",
    "execve/enter.c",
    "execve/exit.c",
    "execve/shebang.c",
    "execve/elf.c",
    "execve/ldso.c",
    "execve/auxv.c",
    "execve/aoxp.c",
    "path/binding.c",
    "path/glue.c",
    "path/canon.c",
    "path/f2fs-bug.c",
    "path/path.c",
    "path/proc.c",
    "path/temp.c",
    "syscall/seccomp.c",
    "syscall/syscall.c",
    "syscall/chain.c",
    "syscall/enter.c",
    "syscall/exit.c",
    "syscall/sysnum.c",
    "syscall/socket.c",
    "syscall/heap.c",
    "syscall/rlimit.c",
    "syscall/pipe_shadow.c",
    "syscall/netlink_fds.c",
    "tracee/tracee.c",
    "tracee/mem.c",
    "tracee/reg.c",
    "tracee/event.c",
    "tracee/seccomp.c",
    "tracee/statx.c",
    "ptrace/ptrace.c",
    "ptrace/user.c",
    "ptrace/wait.c",
    "extension/extension.c",
    "extension/ashmem_memfd/ashmem_memfd.c",
    "extension/kompat/kompat.c",
    "extension/fake_id0/chown.c",
    "extension/fake_id0/getsockopt.c",
    "extension/fake_id0/sendmsg.c",
    "extension/fake_id0/socket.c",
    "extension/fake_id0/open.c",
    "extension/fake_id0/unlink.c",
    "extension/fake_id0/rename.c",
    "extension/fake_id0/chmod.c",
    "extension/fake_id0/utimensat.c",
    "extension/fake_id0/access.c",
    "extension/fake_id0/exec.c",
    "extension/fake_id0/link.c",
    "extension/fake_id0/symlink.c",
    "extension/fake_id0/mk.c",
    "extension/fake_id0/stat.c",
    "extension/fake_id0/helper_functions.c",
    "extension/fake_id0/fake_id0.c",
    "extension/hidden_files/hidden_files.c",
    "extension/mountinfo/mountinfo.c",
    "extension/port_switch/port_switch.c",
    "extension/sysvipc/sysvipc.c",
    "extension/sysvipc/sysvipc_msg.c",
    "extension/sysvipc/sysvipc_sem.c",
    "extension/sysvipc/sysvipc_shm.c",
    "extension/link2symlink/link2symlink.c",
    "extension/fix_symlink_size/fix_symlink_size.c",
]

LOADER_ADDRESS_ARM64 = "0x5400000000"


def find_ndk(explicit: str | None) -> Path:
    if explicit:
        p = Path(explicit)
        if p.is_dir():
            return p
        raise SystemExit(f"Specified NDK path not found: {p}")

    for env_key in ("ANDROID_NDK_HOME", "ANDROID_NDK_ROOT"):
        val = os.environ.get(env_key)
        if val and Path(val).is_dir():
            return Path(val)

    sdk_candidates = [
        os.environ.get("ANDROID_SDK_ROOT"),
        os.environ.get("ANDROID_HOME"),
        str(Path.home() / "develop" / "android-sdk"),
        str(Path.home() / "AppData" / "Local" / "Android" / "Sdk"),
        str(Path.home() / "Library" / "Android" / "sdk"),
        str(Path.home() / "Android" / "Sdk"),
    ]
    for sdk in sdk_candidates:
        if not sdk:
            continue
        ndk_root = Path(sdk) / "ndk"
        if ndk_root.is_dir():
            versions = sorted([d for d in ndk_root.iterdir() if d.is_dir()])
            if versions:
                return versions[-1]
    raise SystemExit("Android NDK not found. Pass --ndk or set ANDROID_NDK_HOME.")


def toolchain_bin(ndk: Path) -> Path:
    prebuilt = ndk / "toolchains" / "llvm" / "prebuilt"
    if not prebuilt.is_dir():
        raise SystemExit(f"NDK llvm prebuilt dir not found: {prebuilt}")
    hosts = [d for d in prebuilt.iterdir() if d.is_dir()]
    if not hosts:
        raise SystemExit(f"No host toolchain found under {prebuilt}")
    return hosts[0] / "bin"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(1024 * 1024):
            h.update(chunk)
    return h.hexdigest()


def download_verified(url: str, dest: Path, expected_sha256: str) -> None:
    if dest.is_file() and sha256_file(dest) == expected_sha256:
        print(f"[cache] {dest.name} (SHA-256 verified)")
        return
    print(f"[download] {url}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "polyglot-mobile-build/1.0"})
    with urllib.request.urlopen(req, timeout=60) as resp, tmp.open("wb") as out:
        shutil.copyfileobj(resp, out)
    actual = sha256_file(tmp)
    if actual != expected_sha256:
        tmp.unlink(missing_ok=True)
        raise SystemExit(
            f"SHA-256 mismatch for {dest.name}:\n  expected: {expected_sha256}\n  actual:   {actual}"
        )
    tmp.replace(dest)
    print(f"[verified] {dest.name} ({dest.stat().st_size} bytes)")


def run_cmd(cmd: list[str], cwd: Path | None = None) -> str:
    proc = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise SystemExit(
            f"Command failed ({proc.returncode}): {' '.join(cmd)}\n"
            f"--- stdout ---\n{proc.stdout}\n--- stderr ---\n{proc.stderr}"
        )
    return proc.stdout


def main() -> None:
    parser = argparse.ArgumentParser(description="Build Android ARM64 libproot.so + libproot_loader.so")
    parser.add_argument("--ndk", help="Path to Android NDK root")
    parser.add_argument(
        "--out-dir",
        default="android/app/src/main/jniLibs/arm64-v8a",
        help="Output jniLibs directory (relative to repo root)",
    )
    parser.add_argument(
        "--work-dir",
        default="build/proot-arm64",
        help="Scratch build directory (relative to repo root)",
    )
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    ndk = find_ndk(args.ndk)
    tbin = toolchain_bin(ndk)
    exe_ext = ".exe" if os.name == "nt" else ""
    cc_cmd = str(tbin / ("aarch64-linux-android28-clang.cmd" if os.name == "nt" else "aarch64-linux-android28-clang"))
    if not Path(cc_cmd).is_file():
        # Fall back to clang --target=aarch64-linux-android28 directly
        cc = [str(tbin / f"clang{exe_ext}"), "--target=aarch64-linux-android28"]
    else:
        cc = [cc_cmd]
    readelf = str(tbin / f"llvm-readelf{exe_ext}")
    strip = str(tbin / f"llvm-strip{exe_ext}")

    print(f"[ndk] {ndk}")
    print(f"[cc]  {' '.join(cc)}")

    work_dir = (repo_root / args.work_dir).resolve()
    dl_dir = work_dir / "downloads"
    src_dir = work_dir / "src"
    obj_dir = work_dir / "obj"
    out_dir = (repo_root / args.out_dir).resolve()
    obj_dir.mkdir(parents=True, exist_ok=True)
    out_dir.mkdir(parents=True, exist_ok=True)

    # 1. Download & extract upstream termux/proot + talloc
    proot_zip = dl_dir / f"proot-v{PROOT_VERSION}.zip"
    talloc_tgz = dl_dir / f"talloc-{TALLOC_VERSION}.tar.gz"
    download_verified(PROOT_URL, proot_zip, PROOT_SHA256)
    download_verified(TALLOC_URL, talloc_tgz, TALLOC_SHA256)

    proot_root = src_dir / f"proot-{PROOT_VERSION}"
    if not proot_root.is_dir():
        with zipfile.ZipFile(proot_zip, "r") as zf:
            zf.extractall(src_dir)

    talloc_root = src_dir / f"talloc-{TALLOC_VERSION}"
    if not talloc_root.is_dir():
        with tarfile.open(talloc_tgz, "r:gz") as tf:
            tf.extractall(src_dir)

    # 2. Build standalone talloc.o (with minimal Android Bionic shim header)
    talloc_inc = obj_dir / "talloc_inc"
    talloc_inc.mkdir(parents=True, exist_ok=True)
    (talloc_inc / "replace.h").write_text(
        """#ifndef POLYGLOT_TALLOC_REPLACE_H
#define POLYGLOT_TALLOC_REPLACE_H
#define _GNU_SOURCE
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/types.h>
#include <unistd.h>
#ifndef MIN
#define MIN(a,b) ((a)<(b)?(a):(b))
#endif
#ifndef MAX
#define MAX(a,b) ((a)>(b)?(a):(b))
#endif
#ifndef _PUBLIC_
#define _PUBLIC_ __attribute__((visibility("default")))
#endif
#ifndef _DEPRECATED_
#define _DEPRECATED_
#endif
#ifndef PRINTF_ATTRIBUTE
#define PRINTF_ATTRIBUTE(a1, a2) __attribute__((format(printf, a1, a2)))
#endif
#ifndef likely
#define likely(x) __builtin_expect(!!(x), 1)
#endif
#ifndef unlikely
#define unlikely(x) __builtin_expect(!!(x), 0)
#endif
#ifndef HAVE_STRNLEN
#define HAVE_STRNLEN 1
#endif
#ifndef HAVE_VASPRINTF
#define HAVE_VASPRINTF 1
#endif
#ifndef HAVE_VA_COPY
#define HAVE_VA_COPY 1
#endif
#ifndef HAVE_MEMMOVE
#define HAVE_MEMMOVE 1
#endif
#ifndef HAVE_CONSTRUCTOR_ATTRIBUTE
#define HAVE_CONSTRUCTOR_ATTRIBUTE 1
#endif
#ifndef HAVE_DESTRUCTOR_ATTRIBUTE
#define HAVE_DESTRUCTOR_ATTRIBUTE 1
#endif
#ifndef HAVE_GETAUXVAL
#define HAVE_GETAUXVAL 1
#endif
#ifndef FALL_THROUGH
#define FALL_THROUGH __attribute__((fallthrough))
#endif
static inline void *memset_explicit(void *s, int c, size_t n) {
    volatile unsigned char *p = (volatile unsigned char *)s;
    while (n--) {
        *p++ = (unsigned char)c;
    }
    return s;
}
#endif
""",
        encoding="utf-8",
    )
    (talloc_inc / "system").mkdir(exist_ok=True)
    (talloc_inc / "system" / "wait.h").write_text("#include <sys/wait.h>\n", encoding="utf-8")

    talloc_obj = obj_dir / "talloc.o"
    print("[cc]  talloc.c")
    run_cmd(
        cc
        + [
            "-O2",
            "-fPIC",
            "-DTALLOC_BUILD_VERSION_MAJOR=2",
            "-DTALLOC_BUILD_VERSION_MINOR=6",
            "-DTALLOC_BUILD_VERSION_RELEASE=0",
            f"-I{talloc_inc}",
            f"-I{talloc_root}",
            "-c",
            str(talloc_root / "talloc.c"),
            "-o",
            str(talloc_obj),
        ]
    )

    # 3. Generate proot build.h
    proot_src = proot_root / "src"
    gen_dir = obj_dir / "gen"
    gen_dir.mkdir(parents=True, exist_ok=True)
    (gen_dir / "build.h").write_text(
        f"""/* Auto-generated by build_android_proot.py */
#ifndef BUILD_H
#define BUILD_H
#undef VERSION
#define VERSION "{PROOT_VERSION}-polyglot"
#define HAVE_PROCESS_VM
#define HAVE_SECCOMP_FILTER
#endif /* BUILD_H */
""",
        encoding="utf-8",
    )

    common_flags = [
        "-D_FILE_OFFSET_BITS=64",
        "-D_GNU_SOURCE",
        "-DARG_MAX=131072",
        f'-DVERSION="{PROOT_VERSION}-polyglot"',
        # Runtime loader path is supplied via PROOT_LOADER env var pointing to
        # applicationInfo.nativeLibraryDir/libproot_loader.so.
        '-DPROOT_UNBUNDLE_LOADER="/system/bin/false"',
        "-O2",
        "-include",
        "string.h",
        "-Wall",
        "-Wno-unused-parameter",
        "-Wno-sign-compare",
        f"-I{gen_dir}",
        f"-I{proot_src}",
        f"-I{talloc_root}",
    ]

    # 4. Build ARM64 freestanding loader ELF (libproot_loader.so)
    loader_dir = obj_dir / "loader"
    loader_dir.mkdir(parents=True, exist_ok=True)
    loader_c_obj = loader_dir / "loader.o"
    loader_s_obj = loader_dir / "assembly.o"
    loader_bin = loader_dir / "loader"

    print("[cc]  loader/loader.c + loader/assembly.S")
    loader_flags = [
        "-D_FILE_OFFSET_BITS=64",
        "-D_GNU_SOURCE",
        "-O2",
        "-fPIC",
        "-ffreestanding",
        f"-I{gen_dir}",
        f"-I{proot_src}",
    ]
    run_cmd(cc + loader_flags + ["-c", str(proot_src / "loader" / "loader.c"), "-o", str(loader_c_obj)])
    run_cmd(cc + loader_flags + ["-c", str(proot_src / "loader" / "assembly.S"), "-o", str(loader_s_obj)])
    run_cmd(
        cc
        + [
            "-static",
            "-nostdlib",
            f"-Wl,--build-id=none,-Ttext={LOADER_ADDRESS_ARM64},--rosegment,-z,noexecstack",
            "-o",
            str(loader_bin),
            str(loader_c_obj),
            str(loader_s_obj),
        ]
    )

    # 5. Generate loader-info.c (HAS_POKEDATA_WORKAROUND on ARM64)
    syms = run_cmd([readelf, "-s", str(loader_bin)])
    start_addr = None
    pokedata_addr = None
    for line in syms.splitlines():
        parts = line.split()
        if len(parts) < 8:
            continue
        name = parts[-1]
        if name == "_start":
            start_addr = int(parts[1], 16)
        elif name == "pokedata_workaround":
            pokedata_addr = int(parts[1], 16)
    if start_addr is None or pokedata_addr is None:
        raise SystemExit(
            f"Failed to locate _start ({start_addr}) or pokedata_workaround ({pokedata_addr}) in loader symbols"
        )
    offset = pokedata_addr - start_addr
    loader_info_c = loader_dir / "loader-info.c"
    loader_info_c.write_text(
        f"#include <unistd.h>\nconst ssize_t offset_to_pokedata_workaround = {offset};\n",
        encoding="utf-8",
    )
    loader_info_obj = loader_dir / "loader-info.o"
    run_cmd(cc + common_flags + ["-c", str(loader_info_c), "-o", str(loader_info_obj)])
    print(f"[gen] loader-info.c (offset_to_pokedata_workaround = {offset})")

    # 6. Compile all proot C sources in parallel
    def compile_one(rel: str) -> Path:
        src_path = proot_src / rel
        obj_path = obj_dir / "proot" / Path(rel).with_suffix(".o")
        obj_path.parent.mkdir(parents=True, exist_ok=True)
        run_cmd(cc + common_flags + ["-c", str(src_path), "-o", str(obj_path)])
        return obj_path

    print(f"[cc]  Compiling {len(PROOT_SOURCES)} proot translation units...")
    with concurrent.futures.ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as ex:
        proot_objs = list(ex.map(compile_one, PROOT_SOURCES))

    # 7. Link proot binary + strip both outputs into jniLibs/arm64-v8a/
    proot_bin = obj_dir / "proot.bin"
    print("[ld]  Linking libproot.so")
    run_cmd(
        cc
        + [
            "-Wl,-z,noexecstack",
            "-o",
            str(proot_bin),
            *[str(o) for o in proot_objs],
            str(loader_info_obj),
            str(talloc_obj),
        ]
    )

    out_proot = out_dir / "libproot.so"
    out_loader = out_dir / "libproot_loader.so"
    shutil.copy2(proot_bin, out_proot)
    shutil.copy2(loader_bin, out_loader)
    run_cmd([strip, str(out_proot)])
    run_cmd([strip, str(out_loader)])

    print(f"[ok]  {out_proot} ({out_proot.stat().st_size:,} bytes)")
    print(f"[ok]  {out_loader} ({out_loader.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
