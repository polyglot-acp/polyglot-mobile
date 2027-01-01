# Agent Guidelines (`polyglot-mobile`)

Working conventions for coding agents operating in this repository.

## Architectural Guardrails (ADR 0011 & ADR 0012)

- **Zero Desktop Coupling**: Never add desktop-only plugins (`window_manager`, `tray_manager`, `screen_retriever`, `webview_cef`, `flutter_acrylic`, or desktop SQLite native wrappers) to `polyglot-mobile`. The approved on-device local runtime profile uses the Android ARM64 `libacpd_ffi.so` library via `package:acp` (`AcpdFfiRuntime`) alongside the `targetSdk = 28` sideload profile documented in `polyglot-client/docs/adr/0012-polyglot-mobile-ux-and-governance.md`.
- **Shared Packages First**: Protocol types, Hub WebSocket transport, sync primitives, and Aerospace UI tokens/Markdown components live in `polyglot-client/packages/{acp,polyglot_core,polyglot_ui_kit}`. Fix shared bugs upstream instead of forking them locally.
- **Pinned Git Refs**: In `pubspec.yaml`, always pin `acp`, `polyglot_core`, and `polyglot_ui_kit` to a specific `polyglot-client` commit SHA (never a floating branch) before merging or pushing. Keep sibling path overrides strictly in gitignored `pubspec_overrides.yaml`. When an upstream fix in these packages affects mobile behavior, the fix is not complete until a follow-up PR here bumps all three refs to the same merged commit. Link that PR from the upstream one.
- **Layering**: Keep `lib/state/` free of Flutter widget imports (`package:flutter/material.dart`, `package:flutter/widgets.dart`, `package:flutter/cupertino.dart`, `package:material_ui/`, `package:polyglot_ui_kit/`). `package:flutter/foundation.dart` is permitted for `ChangeNotifier` / `ValueListenable`, and `package:flutter/services.dart` is permitted strictly inside allowlisted platform-channel bridge files. All UI lives under `lib/ui/`.
- **Directory READMEs**: Before entering a directory, read its `README.md` (or the nearest ancestor directory's `README.md` if absent) and use it to decide which files to open. When adding or removing files or changing a directory's responsibilities, update its `README.md` in the same PR.
- **Structural Decomposition Governance**: Split files strictly by cohesive responsibilities and dependency direction—never by mechanical line count or Dart `part`/`part of` fake splits. Org-wide `polyglot_guard` (`polyglot-acp/.github` `reusable-guard.yml`) enforces the two hard structural gates in CI (no new cross-file import cycles and no new handwritten Dart `part`/`part of` directives), while reporting import fan-out, mutable class fields, and cognitive complexity as non-blocking PR review advisories.
- **Single-Writer Session Field Ownership**: Every serialized field on `LocalSessionRecord` and `HubRemoteSession` has exactly one authoritative writer—structural/immutable (`schemaVersion`, `sessionId`/`id`, `nodeId`, `createdAt`), persisted user-owned (`customTitle`, `pinned`, `updatedAt`, `bypassPermissions`), or live engine-owned (`status`, `seq`, `entries`, `hasPendingPermission`, `hasPendingQuestion`, `activeBranchCount`, etc.). Non-content engine control-plane envelopes (`session.hydrate` ack, no-op `session.snapshot`, `node.inventory`, and control-plane `session.delta` ops) MUST never overwrite persisted user-owned fields or `createdAt`; only real conversational activity (`entry_append`, `text_append`, etc.) advances `updatedAt`. Enforce this invariant via behavioral poisoning and authorized live-write tests in `test/single_writer_ownership_gate_test.dart` (never via hand-maintained key-enumeration matrices).
- **No Manual Enumeration by Default (如非必要切勿穷举)**: Never introduce hand-maintained field/op/keyword enumeration lists, blacklists, or exhaustive key maps when a structural invariant, single positive trigger source, schema validation, or compiler/type check solves the problem cleanly.
- **Security**: Keep `android/app/src/main/AndroidManifest.xml` HTTPS/WSS-strict (`usesCleartextTraffic` is permitted only in `android/app/src/debug/AndroidManifest.xml`).

## Public Repository Hygiene

- Use synthetic, standards-reserved placeholders in all tests, docs, comments, and PRs (`hub.example.com`, `192.0.2.0/24`, `example0001`).
- Never commit real hostnames, IP addresses, credentials, pairing tokens, or local machine paths.

## Verification Before Commit

- Locally run only the tests for the code being edited (plus `flutter analyze --fatal-infos` when touching Dart code); CI runs the full `flutter test` suite and Android debug APK build on every PR.
- Use LF line endings across Dart, YAML, XML, and Markdown files.
- Follow Conventional Commits and never bypass configured Git hooks.
