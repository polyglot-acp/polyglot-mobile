#!/usr/bin/env python3
"""Build a path-relocatable ARM64 Android Bionic runtime tarball for Polyglot PDA.

Downloads official Termux aarch64 Bionic .deb packages (Node.js LTS, npm,
BusyBox, OpenSSL, ICU, CA certificates, and required shared libraries),
strips the /data/data/com.termux/files/usr/ prefix, removes headers/docs,
and installs self-contained #!/system/bin/sh wrapper shims for node, npm,
npx, busybox, and sh so the runtime works from any app private directory
(e.g. /data/user/0/dev.polyglot.polyglot_mobile/files/runtime).

Usage:
    python scripts/build_android_runtime.py --output build/polyglot-runtime-arm64.tar.gz
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import json
import os
import posixpath
import sys
import tarfile
import urllib.request
from pathlib import Path

TERMUX_REPO = "https://packages-cf.termux.dev/apt/termux-main"
PACKAGES_INDEX_URL = f"{TERMUX_REPO}/dists/stable/main/binary-aarch64/Packages"
TERMUX_PREFIX = "data/data/com.termux/files/usr/"

ROOT_PACKAGES = [
    "nodejs-lts",
    "npm",
    "busybox",
    "ca-certificates",
]

# Skip packages that are unneeded inside an app-private runtime or redundant on Android.
SKIP_PACKAGES = {
    "termux-tools",
    "termux-exec",
    "termux-keyring",
    "bash",
    "dash",
    "debianutils",
    "resolv-conf",
}

# Directory prefixes inside usr/ that are build-time / documentation bloat.
STRIP_DIR_PREFIXES = (
    "include/",
    "share/doc/",
    "share/man/",
    "share/info/",
    "lib/cmake/",
    "lib/pkgconfig/",
    "lib/icu/",
)

NODE_SHIM = """#!/system/bin/sh
DIR="$(cd "$(dirname "$0")/.." && pwd)"
export LD_LIBRARY_PATH="$DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export OPENSSL_CONF="$DIR/etc/tls/openssl.cnf"
export OPENSSL_MODULES="$DIR/lib/ossl-modules"
export SSL_CERT_FILE="$DIR/etc/tls/cert.pem"
export NODE_EXTRA_CA_CERTS="$DIR/etc/tls/cert.pem"
export HOME="${HOME:-$DIR/home}"
export TMPDIR="${TMPDIR:-$DIR/tmp}"
exec "$DIR/bin/node.bin" "$@"
"""

NPM_SHIM = """#!/system/bin/sh
DIR="$(cd "$(dirname "$0")/.." && pwd)"
export LD_LIBRARY_PATH="$DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export OPENSSL_CONF="$DIR/etc/tls/openssl.cnf"
export OPENSSL_MODULES="$DIR/lib/ossl-modules"
export SSL_CERT_FILE="$DIR/etc/tls/cert.pem"
export NODE_EXTRA_CA_CERTS="$DIR/etc/tls/cert.pem"
export NPM_CONFIG_PREFIX="${NPM_CONFIG_PREFIX:-$DIR/npm-global}"
export NPM_CONFIG_CACHE="${NPM_CONFIG_CACHE:-$DIR/tmp/npm-cache}"
export HOME="${HOME:-$DIR/home}"
export TMPDIR="${TMPDIR:-$DIR/tmp}"
export PATH="$DIR/bin:$DIR/npm-global/bin:/system/bin:/system/xbin"
exec "$DIR/bin/node.bin" "$DIR/lib/node_modules/npm/bin/npm-cli.js" "$@"
"""

NPX_SHIM = """#!/system/bin/sh
DIR="$(cd "$(dirname "$0")/.." && pwd)"
export LD_LIBRARY_PATH="$DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export OPENSSL_CONF="$DIR/etc/tls/openssl.cnf"
export OPENSSL_MODULES="$DIR/lib/ossl-modules"
export SSL_CERT_FILE="$DIR/etc/tls/cert.pem"
export NODE_EXTRA_CA_CERTS="$DIR/etc/tls/cert.pem"
export NPM_CONFIG_PREFIX="${NPM_CONFIG_PREFIX:-$DIR/npm-global}"
export NPM_CONFIG_CACHE="${NPM_CONFIG_CACHE:-$DIR/tmp/npm-cache}"
export HOME="${HOME:-$DIR/home}"
export TMPDIR="${TMPDIR:-$DIR/tmp}"
export PATH="$DIR/bin:$DIR/npm-global/bin:/system/bin:/system/xbin"
exec "$DIR/bin/node.bin" "$DIR/lib/node_modules/npm/bin/npx-cli.js" "$@"
"""

BUSYBOX_SHIM = """#!/system/bin/sh
DIR="$(cd "$(dirname "$0")/.." && pwd)"
export LD_LIBRARY_PATH="$DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$DIR/bin/busybox.bin" "$@"
"""

SH_SHIM = """#!/system/bin/sh
DIR="$(cd "$(dirname "$0")/.." && pwd)"
export LD_LIBRARY_PATH="$DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$DIR/bin/busybox.bin" sh "$@"
"""


def fetch_bytes(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "polyglot-runtime-builder/1.0"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        return resp.read()


def parse_packages_index(text: str) -> dict[str, dict[str, str]]:
    pkgs: dict[str, dict[str, str]] = {}
    cur: dict[str, str] = {}
    for line in text.splitlines():
        if not line.strip():
            if "Package" in cur:
                pkgs[cur["Package"]] = cur
            cur = {}
            continue
        if ":" in line and not line.startswith(" "):
            k, v = line.split(":", 1)
            cur[k.strip()] = v.strip()
    if "Package" in cur:
        pkgs[cur["Package"]] = cur
    return pkgs


def resolve_closure(index: dict[str, dict[str, str]], roots: list[str]) -> list[str]:
    visited: set[str] = set()
    root_set = set(roots)
    queue = list(roots)
    while queue:
        pkg = queue.pop(0)
        if pkg in visited or pkg in SKIP_PACKAGES:
            continue
        if pkg not in index:
            print(f"[warn] package not found in index: {pkg}", file=sys.stderr)
            continue
        visited.add(pkg)
        deps_raw = index[pkg].get("Depends", "")
        for part in deps_raw.split(","):
            part = part.strip()
            if not part:
                continue
            alts = [a.strip().split("(")[0].strip() for a in part.split("|") if a.strip()]
            if not alts:
                continue
            # If any alternative is already satisfied by roots/visited, keep that choice.
            if any(a in visited or a in root_set for a in alts):
                continue
            dep = alts[0]
            if dep and dep not in visited and dep not in SKIP_PACKAGES:
                queue.append(dep)
    return sorted(visited)


def extract_deb_data_tar(deb_bytes: bytes) -> tuple[str, bytes]:
    """Minimal ar archive parser for .deb files (returns (member_name, payload))."""
    if not deb_bytes.startswith(b"!<arch>\n"):
        raise ValueError("Invalid .deb (missing ar magic header)")
    offset = 8
    while offset < len(deb_bytes):
        if offset % 2 == 1:
            offset += 1
        if offset + 60 > len(deb_bytes):
            break
        header = deb_bytes[offset : offset + 60]
        name = header[0:16].decode("ascii").strip().rstrip("/")
        size = int(header[48:58].decode("ascii").strip())
        data_start = offset + 60
        data_end = data_start + size
        if name.startswith("data.tar"):
            return name, deb_bytes[data_start:data_end]
        offset = data_end
    raise ValueError("No data.tar.* member found in .deb")


def open_data_tar(name: str, payload: bytes) -> tarfile.TarFile:
    if name.endswith(".xz"):
        import lzma

        return tarfile.open(fileobj=io.BytesIO(lzma.decompress(payload)), mode="r:")
    if name.endswith(".gz"):
        return tarfile.open(fileobj=io.BytesIO(gzip.decompress(payload)), mode="r:")
    if name.endswith(".zst"):
        raise RuntimeError(f"Unsupported compression {name} (install zstandard)")
    return tarfile.open(fileobj=io.BytesIO(payload), mode="r:")


def should_skip_relpath(rel: str) -> bool:
    if not rel or rel == ".":
        return True
    for prefix in STRIP_DIR_PREFIXES:
        if rel.startswith(prefix) or rel == prefix.rstrip("/"):
            return True
    if rel.endswith(".a") or rel.endswith(".la"):
        return True
    return False


def add_shim(tar_out: tarfile.TarFile, path: str, content: str) -> None:
    encoded = content.replace("\r\n", "\n").encode("utf-8")
    ti = tarfile.TarInfo(name=path)
    ti.size = len(encoded)
    ti.mode = 0o755
    ti.uid = 0
    ti.gid = 0
    ti.uname = ""
    ti.gname = ""
    ti.mtime = 0
    tar_out.addfile(ti, io.BytesIO(encoded))


def add_dir(tar_out: tarfile.TarFile, path: str) -> None:
    ti = tarfile.TarInfo(name=path)
    ti.type = tarfile.DIRTYPE
    ti.mode = 0o755
    ti.uid = 0
    ti.gid = 0
    ti.uname = ""
    ti.gname = ""
    ti.mtime = 0
    tar_out.addfile(ti)


def main() -> int:
    parser = argparse.ArgumentParser(description="Build relocatable ARM64 Android runtime tarball")
    parser.add_argument("--output", required=True, help="Output .tar.gz path")
    parser.add_argument("--cache-dir", default="", help="Optional cache dir for Packages & .deb files")
    args = parser.parse_args()

    out_path = Path(args.output).resolve()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    cache_dir = Path(args.cache_dir).resolve() if args.cache_dir else None
    if cache_dir:
        cache_dir.mkdir(parents=True, exist_ok=True)

    index_cache = (cache_dir / "termux_packages.txt") if cache_dir else None
    if index_cache and index_cache.exists():
        print(f"[cache] reading {index_cache}")
        index_text = index_cache.read_text(encoding="utf-8", errors="replace")
    else:
        print(f"[fetch] {PACKAGES_INDEX_URL}")
        index_bytes = fetch_bytes(PACKAGES_INDEX_URL)
        index_text = index_bytes.decode("utf-8", errors="replace")
        if index_cache:
            index_cache.write_bytes(index_bytes)

    index = parse_packages_index(index_text)
    selected = resolve_closure(index, ROOT_PACKAGES)
    print(f"[resolve] {len(selected)} packages: {', '.join(selected)}")

    debs_dir = (cache_dir / "debs") if cache_dir else None
    if debs_dir:
        debs_dir.mkdir(parents=True, exist_ok=True)

    manifest_pkgs: list[dict[str, str]] = []
    seen_paths: set[str] = set()

    # Overridden paths that we replace with relocatable wrapper shims.
    shim_overridden = {"bin/node", "bin/npm", "bin/npx", "bin/busybox", "bin/sh", "bin/ash"}

    with tarfile.open(out_path, mode="w:gz", compresslevel=9) as tar_out:
        for base_dir in ("bin", "lib", "etc", "home", "tmp", "npm-global"):
            add_dir(tar_out, base_dir)
            seen_paths.add(base_dir)

        for pkg in selected:
            meta = index[pkg]
            rel_url = meta["Filename"]
            version = meta.get("Version", "unknown")
            expected_sha256 = meta.get("SHA256", "")
            deb_name = posixpath.basename(rel_url)
            deb_cache = (debs_dir / deb_name) if debs_dir else None

            if deb_cache and deb_cache.exists():
                deb_bytes = deb_cache.read_bytes()
            else:
                url = f"{TERMUX_REPO}/{rel_url}"
                print(f"[fetch] {pkg} ({version})")
                deb_bytes = fetch_bytes(url)
                if deb_cache:
                    deb_cache.write_bytes(deb_bytes)

            actual_sha256 = hashlib.sha256(deb_bytes).hexdigest()
            if expected_sha256 and actual_sha256.lower() != expected_sha256.lower():
                raise RuntimeError(
                    f"SHA256 mismatch for {pkg}: expected {expected_sha256}, got {actual_sha256}"
                )

            manifest_pkgs.append(
                {"package": pkg, "version": version, "sha256": actual_sha256}
            )

            data_name, data_payload = extract_deb_data_tar(deb_bytes)
            with open_data_tar(data_name, data_payload) as data_tar:
                for member in data_tar.getmembers():
                    clean_name = member.name.lstrip("./")
                    if not clean_name.startswith(TERMUX_PREFIX):
                        continue
                    rel = clean_name[len(TERMUX_PREFIX) :].rstrip("/")
                    if should_skip_relpath(rel):
                        continue

                    # Relocate raw ELF binaries behind shims.
                    if rel == "bin/node":
                        rel = "bin/node.bin"
                    elif rel == "bin/busybox":
                        rel = "bin/busybox.bin"
                    elif rel in shim_overridden:
                        continue

                    if rel in seen_paths:
                        continue
                    seen_paths.add(rel)

                    ti = tarfile.TarInfo(name=rel)
                    ti.uid = 0
                    ti.gid = 0
                    ti.uname = ""
                    ti.gname = ""
                    ti.mtime = 0

                    if member.isdir():
                        ti.type = tarfile.DIRTYPE
                        ti.mode = 0o755
                        tar_out.addfile(ti)
                    elif member.issym():
                        ti.type = tarfile.SYMTYPE
                        linkname = member.linkname
                        if linkname.startswith("/" + TERMUX_PREFIX):
                            linkname = posixpath.relpath(
                                linkname[len("/" + TERMUX_PREFIX) :],
                                posixpath.dirname(rel) or ".",
                            )
                        ti.linkname = linkname
                        tar_out.addfile(ti)
                    elif member.isfile():
                        ti.type = tarfile.REGTYPE
                        ti.size = member.size
                        is_exec = bool(member.mode & 0o111) or rel.startswith("bin/") or rel.endswith(".so") or ".so." in rel
                        ti.mode = 0o755 if is_exec else 0o644
                        f = data_tar.extractfile(member)
                        assert f is not None
                        tar_out.addfile(ti, f)

        # Install relocatable #!/system/bin/sh wrapper shims.
        add_shim(tar_out, "bin/node", NODE_SHIM)
        add_shim(tar_out, "bin/npm", NPM_SHIM)
        add_shim(tar_out, "bin/npx", NPX_SHIM)
        add_shim(tar_out, "bin/busybox", BUSYBOX_SHIM)
        add_shim(tar_out, "bin/sh", SH_SHIM)

        # Write runtime manifest.
        manifest = {
            "schemaVersion": 1,
            "arch": "aarch64-linux-android",
            "packages": manifest_pkgs,
        }
        manifest_bytes = (json.dumps(manifest, indent=2) + "\n").encode("utf-8")
        mi = tarfile.TarInfo(name="runtime-manifest.json")
        mi.size = len(manifest_bytes)
        mi.mode = 0o644
        mi.mtime = 0
        tar_out.addfile(mi, io.BytesIO(manifest_bytes))

    size_mb = out_path.stat().st_size / (1024 * 1024)
    print(f"[done] wrote {out_path} ({size_mb:.2f} MB)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
