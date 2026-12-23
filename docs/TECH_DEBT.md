# Technical Debt & Known Limits (`polyglot-mobile`)

Track intentional shortcuts and verified device-level operational gaps here before scheduling implementation waves.

## Active Debt / Upstream Boundaries

1. **Background Keep-Alive — Upstream Provider-Private Timer Visibility & OS/OEM Limits (`lib/state/pda_keep_alive_coordinator.dart`, `android/.../LocalKeepAliveService.kt`)**
   - **What is now shipped:**
     1. **L1 background-workload awareness (zero polling):** `PdaSessionMirrorStore`, `PdaController._syncKeepAliveWorkload`, and `LocalAcpdService` now track `acpd-core`'s `backgroundTasks` snapshot field and `background_tasks_replace` delta op alongside active foreground turns, queued/steered prompts, active side branches, running `local_shell`/`tool_call` entries, and Linux Terminal commands. `LocalAcpdService` also suppresses its 10-minute idle child-process disconnect while a tracked background task is running.
     2. **API 34+ `specialUse` FGS hardening (preserving `targetSdk = 28` sideload profile):** `AndroidManifest.xml` declares `FOREGROUND_SERVICE_SPECIAL_USE`, `foregroundServiceType="specialUse|dataSync"`, and `PROPERTY_SPECIAL_USE_FGS_SUBTYPE`; `LocalKeepAliveService.kt` prefers `FOREGROUND_SERVICE_TYPE_SPECIAL_USE` on Android 14+ with an automatic `try/catch` fallback to `dataSync` (and keeps `onTimeout` compliance wired back to `PdaKeepAliveCoordinator.handleNativeTimeout`).
     3. **In-app OEM Keep-Alive checklist:** Settings now surfaces battery-optimization whitelist status (`Allow`), App Info shortcut for unrestricted background/auto-start, and Developer Options shortcut for "Disable child process restrictions" (`PhantomProcessKiller` protection for Ubuntu PRoot child processes), plus clear L2/L3 guidance for long scheduled jobs.
   - **Remaining upstream / OS boundaries (not solvable in mobile UI without polling hacks):**
     1. **Opaque provider-internal timers:** `acpd-core` only classifies detached timers/cron/daemons/subagents that surface through ACP tool calls (`schedule`, `CronCreate`, `Monitor`, `IsDaemon`, etc.) or ACP v2 `state_update.background` / `_meta.asyncTasks`. If a provider holds an internal timer without emitting ACP background-task metadata, L1 cannot observe it; upstream ACP / agent runtimes must expose live background-task state explicitly.
     2. **OEM ROM policy & Play Store distribution:** Aggressive OEM task killers still require the user to complete the Settings OEM checklist manually, and any future `targetSdk` bump for Play Store distribution will require formal Play Console justification for `specialUse`.
   - **Recommended workflow for unattended / long-running timers:** Switch Keep-Alive to `L2 (Standby Node)` or `L3 (Workstation)`, complete the Settings OEM checklist, and keep long-lived remote jobs inside remote `tmux`.

2. **Active Background Task / Timer Blocks Seamless Foreground Chat Continuation (`lib/ui/chat_screen_composer.dart`, `lib/state/pda_controller_prompts.dart`, `lib/state/pda_session_mirror_reducer.dart`)**
   - **Observed device symptom:** When an agent schedules an in-session background task or timer (e.g. `schedule` tool), the mobile UI treats the session as actively busy / occupied in the foreground composer flow. Sending the next user turn requires interrupting/cancelling the active background task (triggering `[Notice] All your subagents and background tasks have been stopped due to user force cancellation`) rather than letting the background timer coexist cleanly with normal conversational turns.
   - **Target fix:** Decouple **detached background tasks / timers** (`backgroundTasks`) from **foreground turn lock** in mobile composer/session-status UX so users can keep chatting smoothly while background timers or subagents stay alive, with an explicit per-task cancel action instead of implicit force-cancellation on next prompt.

3. **Agent-Adjustable Per-Session Reasoning Effort MCP (`lib/state/pda_mcp_tool_definitions.dart`, `lib/state/pda_mcp_app_dispatch.dart`, `lib/state/pda_controller_session_actions.dart`)**
   - **Observed UX gap:** Today `polyglot_app` exposes `polyglot_set_cot_visibility` for toggling thought-card visibility, but does not expose an allowlisted per-session `reasoning_effort` switcher. Casual 3-word chat turns stay locked at medium/high reasoning effort (adding latency and unnecessary thinking tokens), while agents cannot proactively dial effort up/down when transitioning between light conversation and deep architecture/debugging.
   - **Target design:** Add a session-scoped `polyglot_set_reasoning_effort` (or allowlisted `polyglot_set_session_config`) MCP tool wrapping the existing `setSessionConfigOption` RPC, enforcing a safe lower bound (`low`, never `none/off` so the agent retains tool-use judgment to dial back up), preserving explicit user manual override precedence, and resetting cleanly per session.

## Resolved

- **Per-Session Chain-of-Thought (CoT) Visibility Isolation (`lib/state/pda_settings_store.dart`, `lib/state/pda_mcp_app_dispatch.dart`, `lib/ui/chat_screen.dart`):**
  - App-wide `showChainOfThought` in Settings remains the default; per-session overrides (`sessionChainOfThoughtOverrides`) are persisted per `sessionId` and cleaned up on session deletion.
  - `ChatScreen` top-bar CoT toggle reads/writes only the active session; `polyglot_set_cot_visibility` defaults to `args['sessionId'] ?? callerSessionId` (with optional `scope: 'global'` and backward-compatible global fallback when no session ID is present).
  - *Optional cross-repo follow-up:* Mirror the `sessionId` / `scope` schema parameters in upstream desktop `polyglot-client` if desktop adds per-session CoT overrides.


