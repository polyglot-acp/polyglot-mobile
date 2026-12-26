# Technical Debt & Parallel Execution DAG (`polyglot-mobile`)

Living tracker for intentional shortcuts, verified operational limits, and architectural follow-ups—structured explicitly around **disjoint write-sets** and **dependency waves** so multiple agents can execute in parallel without hot-file merge conflicts.

## Multi-Agent Dispatch Rules

1. **One Lock Domain = One Active Agent:** Never run two parallel PRs whose **Write-Set** overlaps the same hot file (especially `lib/ui/chat_screen*.dart`, `pubspec.yaml`, or `lib/state/pda_mcp_*`).
2. **Split Cross-Repo & Foundation Work First:** Land shared tokens (`TD-009`), shared packages (`TD-004a`), and protocol foundations (`TD-002a`) in Wave 0 before wiring `ChatScreen` consumers in Wave 1/2.
3. **Stable IDs:** Reference `TD-XXX` in branch names, PR titles, and commits; move completed items to **Resolved** without renumbering active IDs.
4. **Universal Done Gate:** Every PR must satisfy ADR 0012 (`< 1,000` LOC/file, pure LF), `flutter analyze --fatal-infos`, high-signal backbone/boundary tests (no speculative mock bloat), and `360×792` narrow-viewport checks for UI changes.

## Parallel Execution Matrix (Waves & Tracks)

| Wave | ID | Title | Repo(s) | Exclusive Write-Set (Lock Domain) | Depends On | Status |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Upstream** | `TD-001` | Background Keep-Alive OEM & Upstream Timer Limits | `polyglot-mobile` / Upstream | OS / Provider ACP boundaries | — | `boundary` |
| **Wave 0** | `TD-009` | Closed Design & Motion Tokens + Spatial Primitives (ADR 0014) | `polyglot-mobile` | `lib/ui/sky_islands/*` *(new files only)* | ADR 0014 | `done (PR #26)` |
| **Wave 0** | `TD-003` | Per-Session `polyglot_set_reasoning_effort` MCP | `polyglot-mobile` | `lib/state/pda_mcp_*`, `pda_controller_session_actions.dart` | — | `done (PR #21)` |
| **Wave 0** | `TD-004a` | Shared `PolyglotToolPresenter` & Desktop Portals | `polyglot-client` | `packages/polyglot_ui_kit/*`, desktop tool cards | — | `done (PR #35)` |
| **Wave 0** | `TD-002a` | Non-Blocking Child Async Push (`orchestration.child_completed`) | `polyglot-acpd`, `polyglot-server` | Rust/Go orchestration & hub wire events | — | `done (acpd #30, server #20)` |
| **Wave 1** | `TD-005` + `TD-006` + `TD-007` + `TD-008a` | **ChatScreen Main-Flow Bundle (ADR 0014):** Spatial Header/Composer, `ROOM↔STUDIO` CoT Absorption (Clean-Break), Retire Legacy Quote, Mechanical Effort Lever | `polyglot-mobile` | `lib/ui/chat_screen*.dart`, `chat_floating_header.dart`, `morphing_bubble_dock.dart`, `code_quick_bar.dart`, `room_quote_strip.dart`, `pda_settings_store.dart`, `pda_mcp_*` | `TD-009` | `done (PR #28)` |
| **Wave 1** | `TD-004b` | Mobile Semantic MCP Chips & Clickable Session Portals | `polyglot-mobile` | `pubspec.yaml` (`polyglot_ui_kit` ref), `room_action_whitelist.dart`, `activity_step_group_card.dart`, `transcript_entry_card.dart` | `TD-004a` | `done (PR #24)` |
| **Wave 1** | `TD-010` | Structured `ask_question` Elicitation & Fast `Approval` Altitude-2 Island | `polyglot-mobile` | `lib/ui/widgets/approval_sheet_card.dart` | `TD-009` | `done (PR #23)` |
| **Wave 1** | `TD-011` | Responsive Wide Markdown Table Auto-Pivot & Sticky-Col Lightbox | `polyglot-mobile` | `lib/ui/widgets/rich_inline_markdown.dart`, `assistant_markdown_blocks.dart` | — | `done (PR #25)` |
| **Wave 2** | `TD-002b` | Mobile Non-Blocking Composer & `⚡ N running` Fleet Drawer | `polyglot-mobile` | `pda_controller_prompts.dart`, `pda_session_mirror_reducer.dart`, composer fleet drawer | `TD-002a`, Wave 1 Bundle | `done (PR #29)` |
| **Wave 2** | `TD-008b` | Card-Collision `EngineProfile` Preset Forging (`Neon · Low`, etc.) | `polyglot-mobile` | `lib/ui/sky_islands/*`, profile store | Wave 1 Bundle | `backlog` |
| **Wave 3** | `Sky Islands Polish & Unification` | 120Hz QA Polish (#31), Portal `rawInput` / `nodeId` / `acpd_ffi` `47f115a` (#32), 120Hz Effort/FlipTile & Back-Orb Removal (#33), Solo Translucent Composer (#34), Unified Sky Islands Home + Omnibar + Black Hole + Projects (#35), Liquid Frosted Glass + Smooth Draft Lift + Exterior Acoustic Voice (#36) | `polyglot-mobile` | `lib/ui/sky_islands/*`, `lib/ui/home/*`, `lib/ui/nodes_sessions_screen*.dart`, `lib/ui/chat_screen*.dart`, `lib/state/pda_mcp_*`, `.github/workflows/build-apk.yml` | Wave 1–2 | `done (PR #31–#36)` |
| **Wave 4** | `TD-012a` | Eradicate Wall-Clock `Future.delayed` Flakes Across 11 Domain Test Files | `polyglot-mobile` | 11 domain test files in `test/` | PR #36 | `in_progress` |
| **Wave 4** | `TD-012b` | Retire 17 `wave*`/`p1_*`/`td*` Archaeology Test Files into Lean Domain Invariants + Static Boundary Ratchet | `polyglot-mobile` | Legacy `test/wave*`, `test/p1_*`, `test/td*`, `test/architecture_boundary_test.dart` | PR #36 | `in_progress` |
| **Wave 4** | `TD-012c` | Sync `docs/TECH_DEBT.md` & ADR 0014 SoT + Read-Only Legacy Widget Audit | `polyglot-mobile`, `polyglot-client` | `docs/TECH_DEBT.md`, `docs/adr/0014-sky-islands-spatial-design-system.md` *(docs only)* | PR #36 | `in_progress` |
| **Wave 4** | `TD-012d` | Legacy `FloatingIsland` / `AerospaceSheet` Remaining Surface Audit & Retirement | `polyglot-mobile` | `lib/ui/widgets/floating_island.dart`, `aerospace_sheet.dart`, `aerospace_controls.dart` + audited consumers | `TD-012c` | `backlog` |
| **Deferred** | `TD-013` | ColorOS 16 Fluid Cloud / Android 16 Live Updates (Add-On) | `polyglot-mobile` / Companion | Android notification surface (`targetSdk = 28` vs companion bridge) | ADR 0011 | `deferred` |

---

## Active & Backlog Debt Specs

### `TD-001` — Background Keep-Alive: Upstream Provider-Private Timers & OS/OEM Limits
- **Status:** `boundary` (L1 + API 34+ `specialUse` FGS + OEM checklist shipped; remaining limits are upstream/OS)
- **Files:** `lib/state/pda_keep_alive_coordinator.dart`, `android/.../LocalKeepAliveService.kt`
- **Shipped:**
  1. L1 background-workload awareness (zero polling) tracking `acpd-core` `backgroundTasks` snapshots, `background_tasks_replace` deltas, foreground turns, queued/steered prompts, side branches, and active shell/tool entries; suppresses 10-min idle child-process disconnect while tracked tasks run.
  2. API 34+ `specialUse` FGS hardening (preserving `targetSdk = 28` sideload profile) with automatic `dataSync` fallback and `onTimeout` handling.
  3. In-app OEM Keep-Alive checklist (battery whitelist, unrestricted auto-start, PhantomProcessKiller protection).
- **Remaining boundaries:**
  1. Provider-internal timers that do not emit ACP background-task metadata (`state_update.background` / `_meta.asyncTasks` / tracked tool calls) cannot be observed without polling hacks.
  2. Aggressive OEM ROM policies require manual user checklist completion; future Play Store `targetSdk` bumps will need formal `specialUse` justification.
- **Recommended workflow:** Use `L2 (Standby Node)` / `L3 (Workstation)` + remote `tmux` for unattended long-running jobs.

---

### `TD-008b` — Card-Collision `EngineProfile` Preset Forging
- **Status:** `backlog` (Wave 2 follow-up after `TD-008a` shipped in PR #28)
- **Repo & Write-Set:** `polyglot-mobile` (`lib/ui/sky_islands/*`, profile store)
- **Architecture:** Runtime axes remain orthogonal & ACP-driven (`provider` = harness/handoff, `model` = weights, `reasoningEffort?` = optional hot-swappable `configOption`).
- **Target:** Add low-frequency card-collision preset forging (colliding model + effort cards to pin reusable `Neon · Low` / `Codex · High` profiles), reusing the shared floating-card fusion primitive without re-introducing static toolbar chrome.

---

### `TD-012` — Project Hygiene, Test Consolidation & Legacy Chrome Retirement Wave
Four disjoint tracks keeping the codebase lean, deterministic, and synchronized with ADR 0014 after the Wave 3 Sky Islands unification sprint (PR #31–#36):

#### `TD-012a` — Eradicate Wall-Clock `Future.delayed` Flakes Across Domain Tests
- **Status:** `in_progress`
- **Write-Set:** 11 domain test files in `test/` (zero `lib/` or `docs/` edits).
- **Target:** Replace real wall-clock `Future.delayed(...)` sleeps with deterministic `Completer` / fake-clock / event-barrier synchronization so CI and local test runs are fast and flake-free.

#### `TD-012b` — Retire 17 `wave*` / `p1_*` / `td*` Archaeology Test Files
- **Status:** `in_progress`
- **Write-Set:** Legacy `test/wave*`, `test/p1_*`, `test/td*`, consolidated domain invariant tests, and `test/architecture_boundary_test.dart`.
- **Target:** Consolidate overlapping milestone-archaeology tests into lean, high-signal domain invariant suites (per ADR 0004 & ADR 0012) and tighten static architecture boundary ratchets against regressions.

#### `TD-012c` — SoT Docs & ADR 0014 Sync + Read-Only Legacy Widget Audit
- **Status:** `in_progress`
- **Write-Set:** `polyglot-mobile/docs/TECH_DEBT.md` and `polyglot-client/docs/adr/0014-sky-islands-spatial-design-system.md` *(docs only — zero `lib/` or `test/` edits)*.
- **Target:** Bring `TECH_DEBT.md` and ADR 0014 fully up to date with PR #28–#36, remove stale `TD-006` alias wording, register `TD-012` & `TD-013`, and record the read-only `TD-012d` legacy widget audit below.

#### `TD-012d` — Legacy `FloatingIsland` / `AerospaceSheet` Remaining Surface Audit & Retirement
- **Status:** `backlog` (read-only audit completed in `TD-012c` against `origin/main` `7ac85fb`)
- **Definitions to retire / replace:**
  - `lib/ui/widgets/floating_island.dart:18` (`FloatingIsland`) & `:318` (`asFloatingIsland`)
  - `lib/ui/widgets/aerospace_sheet.dart:12` (`showAerospaceSheet`)
  - `lib/ui/widgets/aerospace_controls.dart:5` (`AerospaceSheetHandle`; file also houses `AerospacePillOption` `:27` and `AerospaceSegmentedControl` `:103`)
  - *(Note: `FreeFloatingIslandCard` in `lib/ui/workspace/sky_islands_capsule_card.dart:26` is an active Sky Islands 2D spatial card, not legacy `FloatingIsland`.)*
- **Exact Remaining `lib/` Consumer Table (Read-Only Audit):**

| Surface | File & Line(s) | Legacy Symbol(s) | Role & Migration Direction |
| :--- | :--- | :--- | :--- |
| **Chat Timeline Scroll Orb** | `lib/ui/chat_screen_timeline.dart:690` (`chat_screen.dart:33` import) | `FloatingIsland` | 44×44 circular `_buildScrollToBottomOrb` — migrate to `SkyIslandSurface` (circular capsule) |
| **Voice Message Slip** | `lib/ui/widgets/voice_message_bubble.dart:419` | `FloatingIsland` | Outer voice-message slip container — migrate to `SkyIslandSurface` |
| **Voice Pin Action Sheet** | `lib/ui/widgets/voice_message_bubble.dart:137` | `showAerospaceSheet` | Single-action pin/unpin sheet — replace with compact Sky Islands popover or shared modal helper |
| **Chat Status Detail Sheet** | `lib/ui/widgets/chat_picker_sheets.dart:17` | `showAerospaceSheet` | Status detail & copy modal — migrate off `Aerospace` helper |
| **Chat Session Actions & Advanced Config** | `lib/ui/widgets/chat_session_actions_sheet.dart:129, :322` (`:141, :335` handles) | `showAerospaceSheet`, `AerospaceSheetHandle` | `Session Actions & Info` & `Advanced Options` sheets — migrate or replace with Sky Islands surface |
| **Home Session Actions Sheet** | `lib/ui/widgets/session_action_dialogs.dart:160` (`:173` handle) | `showAerospaceSheet`, `AerospaceSheetHandle` | `showHomeSessionActionsSheet` (Rename & Delete row menu) — migrate off legacy sheet |
| **Branch Fanout Config Sheet** | `lib/ui/sheets/branch_fanout_sheet.dart:48` (`:284` handle) | `showAerospaceSheet`, `AerospaceSheetHandle` | Multi-provider branch fanout sheet — migrate onto unified modal form helper / Sky Islands sheet |
| **Switch Provider Sheet** | `lib/ui/sheets/switch_provider_sheet.dart:33` (`:160` handle) | `showAerospaceSheet`, `AerospaceSheetHandle` | In-thread ACP provider switch sheet — migrate onto unified modal form helper / Sky Islands sheet |
| **Local Providers Setup Sheet** | `lib/ui/sheets/local_providers_sheet.dart:22` (`:536` handle) | `showAerospaceSheet`, `AerospaceSheetHandle` | On-device provider management forms *(ADR 0014 §5 Non-Goal: form sheet)* — re-home onto neutral themed modal form helper |
| **Voice STT API Key / Endpoint Forms** | `lib/ui/settings/voice_settings_section.dart:33, :62` | `showAerospaceSheet` | Credential & custom endpoint inputs *(ADR 0014 §5 Non-Goal: form sheet)* — re-home onto neutral themed modal form helper |

- **Done Gate:** Replace the last 2 `FloatingIsland` sites with `SkyIslandSurface` and delete `floating_island.dart`; consolidate or retire `showAerospaceSheet` / `AerospaceSheetHandle` (respecting ADR 0014 §5 form-sheet boundaries) and keep `flutter analyze --fatal-infos` + `360×792` viewport gates green.

---

### `TD-013` — ColorOS 16 Fluid Cloud / Android 16 Live Updates (Deferred Add-On)
- **Status:** `deferred`
- **Constraint (ADR 0011):** `polyglot-mobile` intentionally pins `targetSdk = 28` for sideloaded on-device `acpd` / native binary execution (`W^X` / execve compatibility on Android). Android 16 (`API 36`) Live Updates (`Notification.Builder.setRequestPromotedOngoing` / `ProgressStyle`) require `targetSdk >= 36`, while ColorOS 16 Fluid Cloud exposes OEM-specific capsule extensions whose behavior under `targetSdk = 28` is unverified.
- **Two Candidate Paths (when prioritized):**
  1. **Direct ColorOS Probe:** Test whether ColorOS 16 Fluid Cloud accepts vendor-extra / ongoing-notification capsule metadata directly from the `targetSdk = 28` main APK without weakening ADR 0011 execution invariants.
  2. **`~1 MB` `targetSdk = 36` Companion Notification Bridge:** Ship a minimal, zero-native-binary companion APK targeting `API 36` that receives lightweight state broadcasts/intents from `polyglot-mobile` to render standard Android 16 Live Updates / Fluid Cloud capsules cleanly without raising the main app's `targetSdk`.
- **Non-Goal:** Never bump the main `polyglot-mobile` APK's `targetSdk` past `28` if doing so breaks local `acpd` binary execution.

---

## Resolved

- **Wave 3 — Sky Islands 120Hz Polish, Portal Hardening, Solo Composer, Unified Home & Liquid Frosted Glass (`PR #31`–`#36`):**
  - **PR #31 (Sky Islands 120Hz QA Polish):** Isolated timeline in `RepaintBoundary`, moved overlay/recede flags to `ValueNotifier` / `ListenableBuilder`, added adaptive crown width (`236dp` on `360dp`, capped `300dp`), transient `STUDIO / ROOM` badge reveal (`1.8s` cancelable window), progressive `2×2` model fission (`MORE (+N)` / `LESS`), and stronger light-mode scrim.
  - **PR #32 (Session Portal End-to-End Hardening & `acpd_ffi` Bump):** Guarded duplicate empty `PolyglotToolSummaryCard` on expansion, echoed canonical `nodeId`/`nodeName` for uncached remote portals, wired bounded `rawInput` end-to-end (`polyglot-client` `fedccfd`), and bumped pinned `libacpd_ffi.so` to `47f115a`.
  - **PR #33 (120Hz Effort/FlipTile & Centered Crown):** Eliminated per-frame `setState` on `SkyIslandEffortLever` (commit-on-release + overlay `ValueNotifier` `CustomPainter`), `SkyIslandFlipTile`, and Settings co-field recoil `RepaintBoundary`; decoupled optimistic config switches from timeline rebuilds; clean-break deleted the floating Back orb from `ChatFloatingHeader` for a lone dead-center crown.
  - **PR #34 (Solo Translucent Sky Island Composer):** Clean-break deleted `MorphingBubbleDock`, `VoiceRecorderOverlay`, and `showAttachmentSourceSheet`; shipped `SkyIslandSoloComposer` with zero resting controls, ephemeral `isRunning` Stop Pebble, 4-way 120Hz compass (`→` Send / 2-stage Queue→Steer with `1.85×` wall, `←` 3-shard open-sky attach constellation, `↑` continuous draft lift), and border long-press multimodal voice staging.
  - **PR #35 (Sky Islands Home Unification):** Unified `NodesSessionsScreen` under shared `SkyIslandTopCrown` and `SkyIslandSettingsConstellationShell`, shipped `HomeOmnibar` (`→` instant create+send, `←` inline search, `↑` scrollable `HomeTargetConstellation`), `HomeProjectsOverlay` (local + remote project management), and Cross-Page Black Hole session peeling (`@session:<id>`); clean-break deleted legacy Archipelago home files and `create_session_sheet.dart`.
  - **PR #36 (Liquid Frosted Glass, Smooth Draft Lift & Exterior Acoustic Voice):** Added clipped `BackdropFilter` (`frostedBlurSigmaChrome = 15.0`) strictly on the 2 static chrome islands with exterior `evenOdd` shadow cutout, neutral hairline + top specular highlight, capsule/squircle radii, and `0 .. topInset + 14dp` status-bar scrim; replaced draft-lift pose snap with smooth spring-back preserving keyboard focus; replaced fluid waveform/open-sky caption with `SkyIslandAcousticHalo` exterior ripple + interior frosted `SkyIslandVoiceTranscript`.
- **`TD-002b` — Mobile Non-Blocking Composer & `⚡ N running` Fleet Drawer (`PR #29`):** Decoupled foreground chatting from active background tasks and added the Sky Islands Fleet Drawer.
- **Wave 1 Bundle — `TD-005`, `TD-006`, `TD-007`, `TD-008a` (`PR #28`):**
  - Replaced legacy header/composer chrome with Sky Islands primitives and wired 2D floating card → Composer Dock magnetic attachment + 1D queue atomic swap (`TD-005`).
  - Made `ROOM ↔ STUDIO` (`polyglot_set_ui_mode`) the sole authoritative cognitive mode switch (`ROOM` hides CoT completely; `STUDIO` streams CoT and auto-collapses settled thoughts to a 1-line pill on `360dp`), cleanly deleting both the standalone UI CoT toggle and `polyglot_set_cot_visibility` across MCP tool definitions, dispatch, settings store, whitelist, and tests per the Clean-Break rule (`TD-006`).
  - Deleted `RoomQuoteStrip` and single-paragraph tap-to-quote in favor of `SingularityWorkspaceController` (`TD-007`).
  - Wired the omnidirectional Effort Lever, parametric N-shard Model Fission, 4-way 180° 3D Flip Tiles, Hydraulic Press `COMPACT`, and small-control-only Tear-Off `DELETE` inside borderless `SETTINGS` (`TD-008a`).
- **Wave 0 & Independent Wave 1 Foundations (`PR #21`–`#26`, `acpd #30`, `server #20`, `client #35`):**
  - `TD-003` (`PR #21`), `TD-010` (`PR #23`), `TD-004b` (`PR #24`), `TD-011` (`PR #25`), `TD-009` (`PR #26`), `TD-002a` (`polyglot-acpd #30`, `polyglot-server #20`), and `TD-004a` (`polyglot-client #35`).
