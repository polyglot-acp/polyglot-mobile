# Technical Debt & Known Limits (`polyglot-mobile`)

Track intentional shortcuts and verified device-level operational gaps here before scheduling implementation waves.

## Active Debt

1. **[HIGH PRIORITY] Background Keep-Alive Blind Spot for Agent Background Tasks & Scheduled Timers (`lib/state/pda_keep_alive_coordinator.dart`, `android/.../LocalKeepAliveService.kt`)**
   - **Observed symptom:** Under the default `L1 (Task Guard)` sleep tier, `PdaKeepAliveCoordinator` releases `LocalKeepAliveService` and wake locks 25 seconds (`kKeepAliveIdleGraceDuration`) after the last foreground turn finishes. When an on-device agent session still holds pending `schedule` timers, subagents, or async background tasks while the screen is locked, dropping FGS demotes the process out of `PERCEPTIBLE_APP` (`oom_score_adj=200`), causing aggressive OEM background managers / Android Doze to send `SIGTERM` to `acp-server` within ~10 minutes and wipe in-memory timers/tasks.
   - **Target fixes:**
     1. **Background-workload awareness in L1:** Extend `PdaKeepAliveCoordinator` workload tracking beyond foreground turn streaming so active local agent background tasks, subagents, and pending `schedule` timers keep FGS (and optional `WakeLock`) active until completion or explicit cancellation.
     2. **FGS type for long-lived workstation sessions:** `LocalKeepAliveService` currently declares `foregroundServiceType="dataSync"`, which carries a 6-hour rolling quota timeout on Android 15+ (`onTimeout`). Evaluate migrating long-running local terminal/agent hosting (`L2`/`L3`) to `specialUse` (with proper `PROPERTY_SPECIAL_USE_FGS_SUBTYPE` declaration) if `targetSdk` is bumped beyond the current `targetSdk = 28` sideload profile.
     3. **In-app OEM keep-alive checklist:** Surface a compact diagnostic checklist in Keep-Alive settings guiding users through battery-optimization exemption, unrestricted background activity / auto-start, and Android's "Disable child process restrictions" (`PhantomProcessKiller` protection for PRoot child processes).
   - **Workaround until fixed:** Switch Keep-Alive tier to `L2 (Standby Node)` or `L3 (Workstation)`, exempt the app in OS battery/background settings, and run long-lived remote jobs inside remote `tmux` rather than holding a phone-side blocking SSH process.
