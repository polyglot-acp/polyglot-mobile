# Agent Guidelines (`polyglot-mobile`)

Working conventions for coding agents operating in this repository.

## Architectural Guardrails (ADR 0011)

- **Zero Desktop/FFI Coupling**: Never add desktop-only plugins (`window_manager`, `tray_manager`, `screen_retriever`, `webview_cef`, `flutter_acrylic`, `dart:ffi` `acpd` bindings, or SQLite native desktop wrappers) to `polyglot-mobile`.
- **Shared Packages First**: Protocol types, Hub WebSocket transport, sync primitives, and Aerospace UI tokens/Markdown components live in `polyglot-client/packages/{acp,polyglot_core,polyglot_ui_kit}`. Fix shared bugs upstream instead of forking them locally.
- **Pinned Git Refs**: In `pubspec.yaml`, always pin `acp`, `polyglot_core`, and `polyglot_ui_kit` to a specific `polyglot-client` commit SHA (never a floating branch) before merging or pushing. Keep sibling path overrides strictly in gitignored `pubspec_overrides.yaml`.
- **Layering**: Keep `lib/state/` free of Flutter widget imports (pure Dart + `package:flutter/foundation.dart` for `ChangeNotifier`). All UI lives under `lib/ui/`.
- **Security**: Keep `android/app/src/main/AndroidManifest.xml` HTTPS/WSS-strict (`usesCleartextTraffic` is permitted only in `android/app/src/debug/AndroidManifest.xml`).

## Public Repository Hygiene

- Use synthetic, standards-reserved placeholders in all tests, docs, comments, and PRs (`hub.example.com`, `192.0.2.0/24`, `example0001`).
- Never commit real hostnames, IP addresses, credentials, pairing tokens, or local machine paths.

## Verification Before Commit

- Keep `flutter analyze --fatal-infos`, `flutter test`, and `flutter build apk --debug` green.
- Use LF line endings across Dart, YAML, XML, and Markdown files.
- Follow Conventional Commits and never bypass configured Git hooks.
