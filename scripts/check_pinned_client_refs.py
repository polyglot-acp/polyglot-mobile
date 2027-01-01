#!/usr/bin/env python3
"""Verify pinned polyglot-client git refs in pubspec.yaml.

Hard gate (exits non-zero):
- `acp`, `polyglot_core`, `polyglot_ui_kit`, `polyglot_iroh_transport`, and
  `polyglot_iroh_flutter` must each be pinned to an explicit 40-character commit
  SHA from `polyglot-client.git`, and all five refs must be identical.

Advisory notice (`--check-upstream`, never fails):
- Compares the pinned commit against upstream `polyglot-acp/polyglot-client`
  `main`. If upstream `main` is ahead and touched any of the shared packages,
  emits a warning and lists the relevant commits.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

EXPECTED_PACKAGES = (
    ("acp", "packages/acp"),
    ("polyglot_core", "packages/polyglot_core"),
    ("polyglot_ui_kit", "packages/polyglot_ui_kit"),
    ("polyglot_iroh_transport", "packages/polyglot_iroh_transport"),
    ("polyglot_iroh_flutter", "packages/polyglot_iroh_flutter"),
)
UPSTREAM_REPO = "polyglot-acp/polyglot-client"
UPSTREAM_BRANCH = "main"
SHA_RE = re.compile(r"^[0-9a-f]{40}$")


def parse_pinned_git_refs(pubspec_text: str) -> dict[str, dict[str, str]]:
    """Extract git url/ref/path for expected packages under `dependencies:`."""
    refs: dict[str, dict[str, str]] = {}
    in_dependencies = False
    current_pkg: str | None = None
    in_git_block = False
    expected_names = {name for name, _ in EXPECTED_PACKAGES}

    for raw_line in pubspec_text.splitlines():
        stripped = raw_line.strip()
        if not stripped or stripped.startswith("#"):
            continue

        indent = len(raw_line) - len(raw_line.lstrip(" "))
        if indent == 0:
            in_dependencies = stripped == "dependencies:"
            current_pkg = None
            in_git_block = False
            continue

        if not in_dependencies:
            continue

        if indent == 2 and stripped.endswith(":"):
            pkg_name = stripped[:-1].strip()
            current_pkg = pkg_name if pkg_name in expected_names else None
            in_git_block = False
            if current_pkg is not None:
                refs[current_pkg] = {}
            continue

        if current_pkg is None:
            continue

        if indent == 4:
            in_git_block = stripped == "git:"
            continue

        if in_git_block and indent >= 6 and ":" in stripped:
            key, value = stripped.split(":", 1)
            key = key.strip()
            value = value.strip().strip("'\"")
            if key in {"url", "ref", "path"}:
                refs[current_pkg][key] = value

    return refs


def validate_refs(refs: dict[str, dict[str, str]]) -> tuple[str | None, list[str]]:
    errors: list[str] = []
    found_shas: dict[str, str] = {}

    for pkg, expected_path in EXPECTED_PACKAGES:
        entry = refs.get(pkg)
        if not entry:
            errors.append(f"Missing git dependency block for `{pkg}` in pubspec.yaml.")
            continue
        url = entry.get("url", "")
        if "polyglot-client" not in url:
            errors.append(
                f"`{pkg}` git url must point to polyglot-client, got {url!r}."
            )
        path = entry.get("path", "")
        if path != expected_path:
            errors.append(
                f"`{pkg}` git path must be {expected_path!r}, got {path!r}."
            )
        ref = entry.get("ref", "")
        if not SHA_RE.match(ref):
            errors.append(
                f"`{pkg}` git ref must be a 40-char lowercase commit SHA, got {ref!r}."
            )
        else:
            found_shas[pkg] = ref

    unique_shas = set(found_shas.values())
    if len(unique_shas) > 1:
        detail = ", ".join(f"{pkg}={sha}" for pkg, sha in found_shas.items())
        errors.append(
            f"Pinned polyglot-client refs must match across all {len(EXPECTED_PACKAGES)} packages: {detail}"
        )

    pinned_sha = next(iter(unique_shas)) if len(unique_shas) == 1 and not errors else None
    return pinned_sha, errors


def github_get_json(url: str, token: str | None) -> object:
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "polyglot-mobile-ref-check",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=15) as resp:
        return json.loads(resp.read().decode("utf-8"))


def check_upstream_lag(pinned_sha: str, token: str | None) -> None:
    """Warn (without failing) if upstream main has newer commits touching the 3 packages."""
    compare_url = (
        f"https://api.github.com/repos/{UPSTREAM_REPO}/compare/"
        f"{pinned_sha}...{UPSTREAM_BRANCH}"
    )
    try:
        compare = github_get_json(compare_url, token)
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
        print(
            f"::notice::Skipped upstream polyglot-client lag check ({exc}).",
            file=sys.stderr,
        )
        return

    if not isinstance(compare, dict):
        return

    ahead_by = int(compare.get("ahead_by") or 0)
    if ahead_by <= 0:
        print(
            f"Pinned ref {pinned_sha[:12]} is up to date with {UPSTREAM_REPO}@{UPSTREAM_BRANCH}."
        )
        return

    prefixes = tuple(f"{pkg_path}/" for _, pkg_path in EXPECTED_PACKAGES)
    changed_files = compare.get("files") or []
    touched_packages = {
        pkg_path
        for _, pkg_path in EXPECTED_PACKAGES
        if any(
            isinstance(f, dict) and str(f.get("filename", "")).startswith(f"{pkg_path}/")
            for f in changed_files
        )
    }

    if not touched_packages:
        print(
            f"Upstream {UPSTREAM_REPO}@{UPSTREAM_BRANCH} is {ahead_by} commit(s) ahead of "
            f"{pinned_sha[:12]}, with no changes under {', '.join(p for _, p in EXPECTED_PACKAGES)}."
        )
        return

    compare_shas = {
        str(c.get("sha", ""))
        for c in (compare.get("commits") or [])
        if isinstance(c, dict) and c.get("sha")
    }
    relevant_commits: dict[str, tuple[str, set[str]]] = {}

    for _, pkg_path in EXPECTED_PACKAGES:
        if pkg_path not in touched_packages:
            continue
        query = urllib.parse.urlencode(
            {"sha": UPSTREAM_BRANCH, "path": pkg_path, "per_page": "50"}
        )
        commits_url = f"https://api.github.com/repos/{UPSTREAM_REPO}/commits?{query}"
        try:
            commits = github_get_json(commits_url, token)
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError):
            commits = []
        if not isinstance(commits, list):
            continue
        for item in commits:
            if not isinstance(item, dict):
                continue
            sha = str(item.get("sha") or "")
            if sha == pinned_sha:
                break
            if compare_shas and sha not in compare_shas:
                continue
            message = str((item.get("commit") or {}).get("message") or "").splitlines()[0]
            entry = relevant_commits.setdefault(sha, (message, set()))
            entry[1].add(pkg_path)

    # Preserve compare chronological order (oldest -> newest) when listing commits.
    ordered_lines: list[str] = []
    for c in compare.get("commits") or []:
        if not isinstance(c, dict):
            continue
        sha = str(c.get("sha") or "")
        if sha in relevant_commits:
            msg, pkgs = relevant_commits[sha]
            pkg_list = ", ".join(sorted(pkgs))
            ordered_lines.append(f"- `{sha[:7]}` ({pkg_list}): {msg}")

    if not ordered_lines:
        for sha, (msg, pkgs) in relevant_commits.items():
            ordered_lines.append(f"- `{sha[:7]}` ({', '.join(sorted(pkgs))}): {msg}")

    summary_lines = [
        f"Pinned `polyglot-client` ref `{pinned_sha[:12]}` is behind `{UPSTREAM_REPO}@{UPSTREAM_BRANCH}` "
        f"with changes in shared packages ({', '.join(sorted(touched_packages))}):",
        *ordered_lines,
    ]
    print(f"::warning::{summary_lines[0]}")
    for line in ordered_lines:
        print(line)

    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with open(summary_path, "a", encoding="utf-8", newline="\n") as fh:
            fh.write("\n### Upstream `polyglot-client` Package Updates\n\n")
            for line in summary_lines:
                fh.write(f"{line}\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--pubspec",
        type=Path,
        default=Path("pubspec.yaml"),
        help="Path to pubspec.yaml (default: pubspec.yaml)",
    )
    parser.add_argument(
        "--check-upstream",
        action="store_true",
        help="Emit a non-blocking warning if upstream main changed the shared packages.",
    )
    args = parser.parse_args(argv)

    pubspec_text = args.pubspec.read_text(encoding="utf-8")
    refs = parse_pinned_git_refs(pubspec_text)
    pinned_sha, errors = validate_refs(refs)
    if errors:
        for err in errors:
            print(f"::error::{err}", file=sys.stderr)
        return 1

    assert pinned_sha is not None
    pkg_names = ", ".join(name for name, _ in EXPECTED_PACKAGES)
    print(f"OK: {pkg_names} are uniformly pinned to {pinned_sha}.")
    if args.check_upstream:
        token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
        check_upstream_lag(pinned_sha, token)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
