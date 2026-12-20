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

## Stage 1.5: On-Device Local Agent (Android Sideload Profile)

Polyglot PDA can also run ACP agents **100% on-device** with zero remote server required (`Continue in Local Mode` or alongside a paired Relay Hub):

- **In-Process Rust Engine (`libacpd_ffi.so`)**: Embeds `polyglot-acpd` (`aarch64-linux-android`, 16 KB page aligned) directly via `dart:ffi`—no local TCP ports, no external Termux app IPC.
- **Relocatable Bionic ARM64 Runtime**: Pins `targetSdk = 28` (while compiling with Android 16 SDK) for sideload distribution so an app-private `files/runtime/` sandbox (`Node.js LTS`, `npm`, `BusyBox`, `OpenSSL` + CA bundle, and relative `#!/system/bin/sh` wrapper shims) executes natively via Android `netd` DNS.
- **One-Click Bootstrap & Agent Catalog**:
  - Install **Antigravity (AGY)** directly as a first-party native Android ARM64 Bionic binary (SHA-512 verified, zero Node.js runtime required) with one-tap Android browser OAuth via the built-in sandbox `xdg-open` bridge.
  - Download `polyglot-runtime-arm64.tar.gz` directly inside **Local Providers → Sandbox Runtime** (built reproducibly via `scripts/build_android_runtime.py` and published by `.github/workflows/build-runtime.yml`), or stage it into the app's external files directory for offline unpacking.
  - Install supported Node ACP agents (such as **Gemini CLI** `@google/gemini-cli` and **Claude Agent ACP** `@agentclientprotocol/claude-agent-acp`) with one tap, optional npm mirror selection, automatic wrapper shim generation, API Key configuration, and in-app OAuth sign-in.

## Architecture

```text
lib/
  main.dart                      # Bootstraps license registration, PdaController, and PdaApp
  state/
    pda_settings_store.dart      # Atomic persisted pairing credentials & theme/accent preferences
    pda_session_mirror.dart      # Pure-Dart snapshot/delta mirror store (SessionSyncTracker + approvals)
    local_acpd_service.dart      # In-process libacpd_ffi.so bridge, sandbox env overlay, provider persistence
    local_runtime_installer.dart # Runtime tarball downloader/verifier and one-click npm ACP catalog installer
    pda_controller.dart          # ChangeNotifier routing remote Relay Hub nodes and local-phone FFI node
  ui/
    pda_app.dart                 # Root MaterialApp wired to Polyglot Aerospace themes
    pairing_screen.dart          # Hub URL health check, pairing code redemption, Continue in Local Mode
    nodes_sessions_screen.dart   # Online Nodes, collapsible project folders, inline pagination
    project_folder_groups.dart   # Workspace folder grouping matching desktop Polyglot
    chat_screen.dart             # Streaming Aerospace transcript, config sheet, composer & approvals
    sheets/
      settings_sheet.dart        # On-Device Engine diagnostics, theme/accent picker, pairing actions
      local_providers_sheet.dart # Runtime bootstrap, one-click ACP agent catalog, probe/auth/custom CLI
    widgets/
      aerospace_controls.dart
      transcript_entry_card.dart
      approval_sheet_card.dart
      code_quick_bar.dart
scripts/
  build_android_acpd_ffi.ps1     # Cross-compiles aarch64-linux-android libacpd_ffi.so (16 KB aligned)
  build_android_runtime.py       # Reproducibly packages relocatable ARM64 Bionic Node/npm/BusyBox runtime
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
