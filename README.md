# Polyglot Mobile (Polyglot PDA)

Native Android (and future iOS) **Polyglot PDA** client for the [Polyglot](https://github.com/polyglot-acp/polyglot-client) multi-agent ecosystem, built on [ADR 0011](https://github.com/polyglot-acp/polyglot-client/blob/main/docs/adr/0011-mobile-pda-repo-split-and-package-extraction.md).

## Stage 1 Capabilities

- **Zero Desktop/FFI Coupling**: Consumes `packages/acp`, `packages/polyglot_core`, and `packages/polyglot_ui_kit` from `polyglot-client` at pinned commits.
- **Relay Hub Pairing & Resilience**: Pair with any `polyglot-server` Relay Hub (`POST /v1/pair`, `role: client`), verify `/v1/health`, and maintain automatic exponential-backoff WebSocket reconnection with `fromSeq` delta catch-up.
- **Mission Control**: Browse online Cloud Sandbox (C2S) and Desktop (C2C) Nodes, inspect live session states and pending approval badges, and create new remote sessions on any online node.
- **Aerospace Mobile Transcript & Composer**:
  - Full Deep Field Dark & Flight Manual Light themes with all 5 Aerospace accent presets and bundled `Newsreader`, `IBM Plex Sans`, and `JetBrains Mono` typography.
  - Streaming Markdown with upright CJK emphasis, LaTeX, syntax-highlighted code cards, pure-Dart Mermaid previews, ANSI shell cards, and collapsible thought/tool cards.
  - Thumb-ergonomic remote Permission & Question approval cards pinned above the composer.
  - Inline `/compact`, `!` / `!!` remote shell shortcuts, and a slim Code Quick-Bar above the soft keyboard.

## Architecture

```text
lib/
  main.dart                    # Bootstraps license registration, PdaController, and PdaApp
  state/
    pda_settings_store.dart    # Atomic persisted pairing credentials & theme/accent preferences
    pda_session_mirror.dart    # Pure-Dart snapshot/delta mirror store (SessionSyncTracker + approvals)
    pda_controller.dart        # ChangeNotifier orchestrating HubClientTransport + mirrors + settings
  ui/
    pda_app.dart               # Root MaterialApp wired to Polyglot Aerospace themes
    pairing_screen.dart        # Hub URL health check, pairing code redemption, theme/accent picker
    nodes_sessions_screen.dart # Online Nodes, remote sessions, create-session sheet, PDA settings
    chat_screen.dart           # Streaming Aerospace transcript, config sheet, composer & approvals
    widgets/
      transcript_entry_card.dart
      approval_sheet_card.dart
      code_quick_bar.dart
```

## Development Setup

### Standard build (pinned `polyglot-client` Git dependencies)

```bash
flutter pub get
flutter analyze --fatal-infos
flutter test
flutter build apk --debug
```

### Sibling co-development with `../polyglot`

Create a local gitignored `pubspec_overrides.yaml`:

```yaml
dependency_overrides:
  acp:
    path: ../polyglot/packages/acp
  polyglot_core:
    path: ../polyglot/packages/polyglot_core
  polyglot_ui_kit:
    path: ../polyglot/packages/polyglot_ui_kit
```

### Install on an Android device via ADB

```bash
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

> Release builds in `android/app/src/main/AndroidManifest.xml` enforce HTTPS/WSS by default. `android/app/src/debug/AndroidManifest.xml` enables cleartext traffic strictly for debug LAN testing against local `polyglot-server` instances.

## License

Licensed under the [Apache License 2.0](LICENSE).
