# `lib/state` — Widget-Free Mobile State, Local FFI, Sync & Platform Services

Headless application state, session mirror, in-process `libacpd_ffi.so` engine and sandbox runtime management, loopback MCP server, Relay host bridge, voice capture/STT, Phone Use, and atomic persistence layer.

## Boundaries (Must NOT Enter)
- **No Flutter widget or UI-kit imports:** `package:flutter/material.dart`, `widgets.dart`, `cupertino.dart`, `package:material_ui/`, and `package:polyglot_ui_kit/` are forbidden (`test/architecture_boundary_test.dart`); `package:flutter/foundation.dart` is permitted for `ChangeNotifier` / `ValueListenable`.
- **Allowlisted platform channels only:** `package:flutter/services.dart` is restricted to the nine allowlisted bridges in `test/architecture_boundary_test.dart` (`lan_mdns_discovery.dart`, `local_acpd_service.dart`, `pda_attachments.dart`, `pda_keep_alive_coordinator.dart`, `pda_keyring_channel.dart`, `pda_secret_store.dart`, `pda_self_updater.dart`, `pda_voice_audio_bridge.dart`, `phone_use_service.dart`).
- **Non-blocking persistence & structural decomposition:** `local_session_store.dart` forbids synchronous `writeAsStringSync` (persist via `AsyncFileWriteQueue`, enforced by `test/architecture_boundary_test.dart`). Split files by cohesive responsibilities and dependency direction rather than mechanical line count; org-wide `polyglot_guard` blocks new cross-file import cycles and new handwritten Dart `part`/`part of` directives (fan-out, mutable fields, and complexity are non-blocking PR advisories).

## File Responsibility Index

### App Controller & Workspace State
- `pda_controller.dart` — Top-level `ChangeNotifier` composition root wiring Relay Hub transport, `LocalAcpdService`, session mirrors, settings, voice, Phone Use, knowledge sync, and acyclic state collaborators with unified disposal ownership.
- `pda_connection_coordinator.dart` — Relay Hub pairing/reconnection, Local Mode entry/exit, local runtime/provider proxy actions, node inventory visibility, knowledge tenant binding, and app background/resume lifecycle hooks.
- `pda_direct_transport_router.dart` — Unified E2E direct-link frame & attachment chunk router multiplexing node-bound `HubEnvelope` RPC/control/delta frames and `node.file.transfer.*` uploads over `PeerRouteCoordinator.activeLinkFor(nodeId)` with fail-closed peer-binding validation, offline LAN inventory, and zero-drop failover to Relay WS/HTTP.
- `pda_envelope_router.dart` — Routes local engine and remote Hub envelopes, manages auto-resubscribe budgets, triggers room-pack refresh on delta, and projects mirror change events onto granular slices.
- `pda_session_dispatcher.dart` — Dispatches prompts, `/compact`, inline `!`/`!!` shell commands, prompt-queue controls, approvals, config writes, attachments, history pagination, side-branch RPCs, and cancel recovery watchdogs.
- `pda_session_lifecycle_service.dart` — Session subscription, forced resync, session creation, provider switching, rename/pin mutations, and coordinated local/remote session deletion.
- `pda_project_service.dart` — Capability-checked project add, rename, and remove across local and remote nodes.
- `pda_settings_controller.dart` — Persisted settings mutations, Room/Studio UI mode transitions (including MCP manual-respect window), room-pack loading, sleep-tier/Phone Use/compaction policies, and per-node preferred agent state.
- `pda_voice_coordinator.dart` — Voice settings, BYOK STT API key lifecycle, audio playback controls, live STT session creation, and multimodal voice message dispatch.
- `pda_keep_alive_workload_tracker.dart` — Tracks active local turns, terminal busy state, container installs, and provider auth flows to synchronize `PdaKeepAliveCoordinator` workloads.
- `pda_session_config_overlay.dart` — Per-controller-instance optimistic session config option overlay with monotonic generation LWW reconciliation (replaces static `Expando` tables).
- `pda_workspace_catalog_service.dart` — Slash commands, local/remote skill scanning, workspace file listing, and mentionable session discovery.
- `pda_controller_mcp_delegate.dart` — Standalone `PdaMcpDelegate` adapter bridging narrow composition-root callbacks to `PdaMcpServer` without importing `pda_controller.dart`.
- `pda_controller_slices.dart` — Granular `Listenable` slices (`nodes`, `settings`, per-session) isolating streaming deltas from backgrounded screens.
- `singularity_workspace_controller.dart` — Durable collection, card-kind, and fusion-group state for the isomorphic `Black Hole <-> KB` spatial workspace deck.

### Session Mirror, Sync & Transcript Helpers
- `pda_session_mirror.dart` — Pure-Dart sequenced session mirror store tracking snapshots, deltas, approvals, attachments, and side branches.
- `pda_session_mirror_reducer.dart` — `part` of `pda_session_mirror.dart`: authoritative `session.snapshot` and `session.delta` envelope reducer.
- `pda_session_mirror_background.dart` — `part` of `pda_session_mirror.dart`: detached background-task lifecycle and `orchestration.child_completed` reconciliation.
- `pda_session_mirror_models.dart` — Immutable queued-prompt, background-task, child-completion, runtime-state, and run-phase mirror models.
- `pda_remote_catalog_state.dart` — Immutable ADR 0007 remote catalog overlay, image-asset refs, approval pagination state, and strict catalog-to-mirror projection helpers.
- `pda_remote_detail_manager.dart` — On-demand remote entry detail fetcher, running-entry `detailTag` pull scheduler, approval detail pager, and disconnect/resync stale retention manager.
- `pda_branches.dart` — Immutable ADR 0007 `PdaSideBranch` / `PdaBranchTargetSpec` models and anchor-strip filtering helpers.
- `branch_entry_index.dart` — Incremental per-`branchId` entry index preserving unchanged list references across streaming deltas.
- `auto_resubscribe_budget.dart` — Per-session rate-limit budget bounding automatic `session.subscribe` retries and surfacing sync-paused state.
- `streaming_delta_coalescer.dart` — Re-export of `polyglot_core`'s `StreamingDeltaCoalescer` and `HubMirrorChangeEvent` (`PdaMirrorChangeEvent` alias).
- `transcript_entry_lifecycle.dart` — Single source of truth for active-entry/session detection and terminal settlement across mirrors, inventory, and hydration.
- `tool_call_normalizer.dart` — Extracts normalized command strings and output text from raw `tool_call` content and input maps.
- `quoted_prompt_parser.dart` — Parses and formats multi-segment quoted context snippets and Markdown blockquote prefixes.

### On-Device `acpd-ffi` Engine, Local Persistence & Sandbox Runtime
- `local_acpd_service.dart` — In-process `libacpd_ffi.so` engine manager, private sandbox directories, and dynamic loopback MCP server injection.
- `local_acpd_runtime.dart` — `part` of `local_acpd_service.dart`: sandbox runtime and PRoot container bootstrap, provider/session hydration, and FFI event loop.
- `local_acpd_providers.dart` — `part` of `local_acpd_service.dart`: local provider CRUD, probe/auth flows, local shell execution, exec probe, and shim management.
- `local_acpd_sessions.dart` — `part` of `local_acpd_service.dart`: local session lifecycle, prompt/queue control, approvals, config options, and branches.
- `local_acpd_auth.dart` — `part` of `local_acpd_service.dart`: CLI OAuth authentication bridges (`agy`, PRoot `claude`) and sandbox `open_url` IPC watcher.
- `local_acpd_models.dart` — `part` of `local_acpd_service.dart`: local node constants, runtime diagnostics, provider configs, and compaction policy resolver types.
- `local_linux_container.dart` — Canonical Ubuntu 24.04 ARM64 PRoot rootfs installer, status probe, launch-spec builder, and leaf `LocalProcessRunner` typedef.
- `local_runtime_installer.dart` — Relocatable ARM64 Bionic runtime tarball downloader, native binary agent installer, and npm ACP agent catalog installer.
- `local_runtime_installer_proot.dart` — `part` of `local_runtime_installer.dart`: PRoot `.tar.gz` agent installation and tar path-safety validation.
- `local_session_store.dart` — Debounced event-driven atomic JSON persistence store with lightweight `sessions_index.json` cold-start indexing and bounded full-record LRU cache for on-device local sessions.
- `local_session_index.dart` — Lightweight header/preview/config index entry model (`LocalSessionIndexEntry`) decoupling cold-start session lists from full transcript JSON payloads.
- `local_session_record.dart` — Serialized `LocalSessionRecord` schema matching `acpd-core`'s `SessionHydrateRequest` contract and schema migration.
- `local_session_inventory_projector.dart` — Projects local session records into `HubNodeInfo` inventories and running-session counts.
- `async_file_write_queue.dart` — Per-path serialized, coalescing async atomic file write and delete queue.

### Relay Host Bridge & Loopback MCP Server
- `pda_relay_host_bridge.dart` — Dual-role Relay Hub host bridge registering the phone as a controllable `mobile` node and publishing inventory.
- `pda_relay_host_bridge_rpc.dart` — `part` of `pda_relay_host_bridge.dart`: inbound peer C2C session, prompt, branch, and file RPC handlers.
- `pda_relay_host_catalog_bridge.dart` — Mobile-as-host ADR 0007 adapter around `HubWireSessionBridge` & `HubOutboundFrameScheduler` (256 KiB catalog/detail pagination, 250 ms running-entry throttle, and 64 MiB `entry_asset` streaming).
- `pda_mcp_server.dart` — Loopback HTTP JSON-RPC MCP server mounting `polyglot_app`, knowledge/taxonomy, and `polyglot_phone_use` tools for local agents.
- `pda_mcp_app_dispatch.dart` — `part` of `pda_mcp_server.dart`: `polyglot_app` JSON-RPC routing, node/project listing, and remote forwarding.
- `pda_mcp_session_handlers.dart` — `part` of `pda_mcp_server.dart`: local session CRUD, transcript reading/search/diff, and prompt dispatch handlers.
- `pda_mcp_reasoning_effort.dart` — `part` of `pda_mcp_server.dart`: session-scoped `polyglot_set_reasoning_effort` resolution and lower-bound enforcement.
- `pda_mcp_phone_use.dart` — `part` of `pda_mcp_server.dart`: `/pu` JSON-RPC dispatch and tool schemas for on-device Phone Use.
- `pda_mcp_tool_definitions.dart` — Declarative `tools/list` JSON schemas for `polyglot_app` MCP tools.
- `pda_mcp_tool_result.dart` — Leaf HTTP status + JSON body result model shared by `PdaMcpServer` and `lib/knowledge/` MCP handlers.
- `mcp_http_security.dart` — Loopback `Host`/`Origin` validation, bounded UTF-8 body reader (2 MiB cap), and constant-time comparison.

### Voice Capture, BYOK STT & Audio Storage
- `pda_voice_audio_bridge.dart` — Android `AudioRecord` platform-channel bridge streaming PCM16 frames and managing record permissions.
- `pda_voice_stt.dart` — Live WebSocket streaming STT session emitting anti-flicker `confirmedText` / `interimStash` updates.
- `pda_voice_stt_provider.dart` — STT provider registry (`DashScopeVoiceSttProvider`), endpoint/model configs, and repetition-collapse sanitization.
- `pda_voice_context_extractor.dart` — Deterministic L0/L1 technical context sidecar extractor for STT vocabulary biasing.
- `pda_voice_store.dart` — Atomic JSON-indexed voice clip metadata store with sliding-window LRU eviction, pin exemption, and orphan GC.
- `pda_voice_secret_store.dart` — Android Keystore-backed persistence contract for BYOK voice STT API keys.
- `pda_voice_models.dart` — Voice provider constants, storage/playback state, waveform bar counts, and staged clip models.

### Phone Use Automation
- `phone_use_service.dart` — Opt-in safety, policy, emergency-stop, and audit gateway for on-device Android Phone Use.
- `phone_use_actions.dart` — `part` of `phone_use_service.dart`: click, swipe, typing, key, app-launch, and batch action handlers.
- `phone_use_backend.dart` — `part` of `phone_use_service.dart`: run-state, status, and audit models plus the Android `MethodChannel` backend.
- `phone_use_observations.dart` — `part` of `phone_use_service.dart`: post-action observation bundling and parameter/target clipping helpers.
- `pu_screenshot_cache.dart` — Atomic timestamped JPEG screenshot cache with bounded LRU eviction.

### Settings, Media, Security & Platform Utilities
- `pda_settings_store.dart` — Persisted pairing credentials, theme/accent, UI mode, and per-model auto-compaction policy store.
- `pda_keyring_channel.dart` — Android platform-channel `KeyringGatewayClient` bridging Control/Data JSON planes and strict `https://` OAuth URL launch to `KeyringBridgeHandler.kt`.
- `pda_external_mcp_controller.dart` — Widget-free `ChangeNotifier` managing local keyring vault status, external MCP connectors, bounded OAuth 2.1 polling/manual fallback, and `ExternalMcpGatewayDispatcher`.
- `pda_secret_store.dart` — `AndroidKeyStore` AES-256-GCM platform-channel cipher and in-memory test cipher for encrypted secrets.
- `pda_peer_identity_store.dart` — Keystore-backed persistent Ed25519 device identity (`PdaSecretCipher`), canonical PoP signing (`polyglot-pair-key-v1:` / `polyglot-peer-key-v1:`), and direct-transcript signing for `PLG-41`/`PLG-42`.
- `pda_peer_trust_store.dart` — Atomic file-backed `PeerTrustCache` persistence, monotonic `revocationEpoch` pruning, `HubNodeInfo` direct-hint absorption, and `polyglot-server` peer-key / trusted-peers HTTP sync with 404/405 legacy graceful downgrade.
- `lan_direct_hub_connector.dart` — `HubTransportConnector` (`HubTransportKind.lanDirect`) racing cached/hinted LAN unicast endpoints within the `800 ms` probe budget with `SecurityContext(withTrustedRoots: false)` authoritative TLS SHA-256 cert pinning, 500 ms mutual Ed25519 WSS handshake (`DirectAuthTranscript`), lightweight active keepalive (`5 s` / `2.5 s`), and same-port HTTPS binary transfer channel (`httpFileToken`).
- `lan_mdns_discovery.dart` — Serialized on-demand bounded (`<= 1500 ms`) `_polyglot-node._tcp` mDNS/NSD discovery fallback (orchestrated outside the `800 ms` unicast budget by `PdaConnectionCoordinator`) with `try / finally` Android `MulticastLock` protection and `ConnectivityManager.NetworkCallback` platform channel bridge.
- `pda_iroh_route_bridge.dart` — Mobile `HubTransportConnector` (`HubTransportKind.irohP2p`) and lazy per-relay endpoint pool coordinator (`PLG-43`) wrapping `polyglot_iroh_transport` / `polyglot_iroh_flutter` with fail-closed self-hosted `https://` relay enforcement, strict `PeerTrustCache` (`irohEndpointId == peerPublicKey`) authority, Ed25519 seed zeroization, 8.0 s Direct UDP upgrade budget (with cold native bind excluded and async pre-warm once Hub + trust + relay URL are ready), Web guard, and OS network-change / idle-rebind / revocation teardown hygiene.
- `pda_keep_alive_coordinator.dart` — Android foreground-service / wake-lock sleep-tier coordinator with post-turn cooldown.
- `pda_self_updater.dart` — Installed APK version inspection and GitHub Releases manifest self-update checker/installer.
- `pda_app_version_info.dart` — Leaf installed-APK version value object shared by `PdaSelfUpdater` and `PdaDiagnosticsLog`.
- `pda_attachments.dart` — Android media/file picker bridge, pending-attachment lifecycle models, and upload preparation.
- `pda_remote_media_cache.dart` — Async disk cache with revalidation and LRU eviction for remote Relay Hub media assets.
- `pda_image_magic_sniffer.dart` — Magic-byte image MIME validation and animated GIF detection for remote media payloads.
- `pda_room_pack_loader.dart` — Loader and pure data models for optional local `room_pack.json` decorative stroke overlays.
- `pda_diagnostics_log.dart` — Bounded in-memory diagnostic ring buffer and global error/debugPrint capture hooks.
- `rich_inline_capabilities.dart` — Single source of truth for allowlisted rich inline HTML rendering capabilities.
- `workspace_path_guard.dart` — Re-export of `WorkspacePathGuard` from `package:polyglot_core`.
- `hooks/` (`mobile_session_hook_pipeline.dart`, `one_shot_reset_aware_prompt_hook.dart`, `mobile_capability_bootstrap_hook.dart`) — ADR 0008 `before_prompt` hook pipeline, reset-aware one-shot base class, and capability bootstrap hook.

## Upstream / Downstream Map
- **Upstream callers:** `lib/main.dart`, `lib/ui/` (and all `lib/ui/*` subdirectories), `lib/knowledge/`, `lib/state/hooks/`.
- **Downstream callees:** `package:acp`, `package:polyglot_core`, `package:flutter/foundation.dart`, allowlisted `package:flutter/services.dart` channels, `lib/knowledge/`, `lib/state/hooks/`.
