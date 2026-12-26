# Technical Debt & Parallel Execution DAG (`polyglot-mobile`)

Living tracker for intentional shortcuts, verified operational limits, and architectural follow-ups—structured explicitly around **disjoint write-sets** and **dependency waves** so multiple agents can execute in parallel without hot-file merge conflicts.

## Multi-Agent Dispatch Rules

1. **One Lock Domain = One Active Agent:** Never run two parallel PRs whose **Write-Set** overlaps the same hot file (especially `lib/ui/chat_screen*.dart`, `pubspec.yaml`, or `lib/state/pda_mcp_*`).
2. **Split Cross-Repo & Foundation Work First:** Land shared tokens (`TD-009`), shared packages (`TD-004a`), and protocol foundations (`TD-002a`) in Wave 0 before wiring `ChatScreen` consumers in Wave 1/2.
3. **Stable IDs:** Reference `TD-XXX` in branch names, PR titles, and commits; move completed items to **Resolved** without renumbering active IDs.
4. **Universal Done Gate:** Every PR must satisfy ADR 0012 (`< 1,000` LOC/file, pure LF), `flutter analyze --fatal-infos`, high-signal backbone/boundary tests (no speculative mock bloat), and `360×792` narrow-viewport checks for UI changes.

## Parallel Execution Matrix (Active Waves)

| Wave | ID | Title | Repo(s) | Exclusive Write-Set (Lock Domain) | Depends On | Status |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Upstream** | `TD-001` | Background Keep-Alive OEM & Upstream Timer Limits | `polyglot-mobile` / Upstream | OS / Provider ACP boundaries | — | `boundary` |
| **Wave 0** | `TD-009` | Closed Design & Motion Tokens + Spatial Primitives (ADR 0014) | `polyglot-mobile` | `lib/ui/sky_islands/*` *(new files only)* | ADR 0014 | `done (PR #26)` |
| **Wave 0** | `TD-003` | Per-Session `polyglot_set_reasoning_effort` MCP | `polyglot-mobile` | `lib/state/pda_mcp_*`, `pda_controller_session_actions.dart` | — | `done (PR #21)` |
| **Wave 0** | `TD-004a` | Shared `PolyglotToolPresenter` & Desktop Portals | `polyglot-client` | `packages/polyglot_ui_kit/*`, desktop tool cards | — | `done (PR #35)` |
| **Wave 0** | `TD-002a` | Non-Blocking Child Async Push (`orchestration.child_completed`) | `polyglot-acpd`, `polyglot-server` | Rust/Go orchestration & hub wire events | — | `done (acpd #30, server #20)` |
| **Wave 1** | `TD-005` + `TD-006` + `TD-007` + `TD-008a` | **ChatScreen Main-Flow Bundle (ADR 0014):** Spatial Header/Composer, `ROOM↔STUDIO` CoT Absorption, Retire Legacy Quote, Mechanical Effort Lever | `polyglot-mobile` | `lib/ui/chat_screen*.dart`, `chat_floating_header.dart`, `morphing_bubble_dock.dart`, `code_quick_bar.dart`, `room_quote_strip.dart`, `pda_settings_store.dart` | `TD-009` | `done (PR #28)` |
| **Wave 1** | `TD-004b` | Mobile Semantic MCP Chips & Clickable Session Portals | `polyglot-mobile` | `pubspec.yaml` (`polyglot_ui_kit` ref), `room_action_whitelist.dart`, `activity_step_group_card.dart`, `transcript_entry_card.dart` | `TD-004a` | `done (PR #24)` |
| **Wave 1** | `TD-010` | Structured `ask_question` Elicitation & Fast `Approval` Altitude-2 Island | `polyglot-mobile` | `lib/ui/widgets/approval_sheet_card.dart` | `TD-009` *(or hotfix anytime)* | `done (PR #23)` |
| **Wave 1** | `TD-011` | Responsive Wide Markdown Table Auto-Pivot & Sticky-Col Lightbox | `polyglot-mobile` | `lib/ui/widgets/rich_inline_markdown.dart`, `assistant_markdown_blocks.dart` | — | `done (PR #25)` |
| **Wave 2** | `TD-002b` | Mobile Non-Blocking Composer & `⚡ N running` Fleet Drawer | `polyglot-mobile` | `pda_controller_prompts.dart`, `pda_session_mirror_reducer.dart`, composer fleet drawer | `TD-002a`, Wave 1 Bundle | `done (PR #29)` |
| **Wave 2** | `TD-008b` | Card-Collision `EngineProfile` Preset Forging (`Neon · Low`, etc.) | `polyglot-mobile` | `lib/ui/sky_islands/*`, profile store | Wave 1 Bundle | `backlog` |

---

## Active Debt Specs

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

### `TD-002` — Subagent / Background Task Fleet Management & Non-Blocking Async Completion
- **Symptom:** When an agent runs a background timer (`schedule`) or child subagent, the mobile UI lacks a dedicated fleet management surface and treats the session as foreground-busy; sending the next user turn force-cancels active background tasks (`[Notice] All your subagents and background tasks have been stopped due to user force cancellation`).
- **`TD-002a` (Wave 0 · `polyglot-acpd` + `polyglot-server`):**
  - **Write-Set:** Rust `acpd` runtime/event emitter + Go `polyglot-server` hub protocol/routing.
  - **Target:** Decouple detached background tasks / child sessions from ACP's serialized foreground turn lock, and add an async push event (`orchestration.child_completed` carrying `sourceNodeId` and `sourceSessionId`) strictly separate from synchronous `ADR 0008` `host.hook.invoke` gates.
  - **Done Gate:** Bidirectional golden wire round-trip + `-race` hub routing tests pass.
- **`TD-002b` (Wave 2 · `polyglot-mobile`, depends on `TD-002a` + Wave 1 Bundle):**
  - **Write-Set:** `lib/state/pda_controller_prompts.dart`, `lib/state/pda_session_mirror_reducer.dart`, composer fleet drawer widget.
  - **Target:** Allow seamless foreground chatting while background tasks remain alive, and add a live `⚡ N running` Fleet Drawer supporting peek, direct session jump, and per-task cancel.
  - **Done Gate:** Dual-track lifecycle backbone test + `360×792` drawer layout gate pass.

---

### `TD-003` — Agent-Adjustable Per-Session Reasoning Effort MCP
- **Wave:** Wave 0 (independent)
- **Repo & Write-Set:** `polyglot-mobile` (`lib/state/pda_mcp_tool_definitions.dart`, `lib/state/pda_mcp_app_dispatch.dart`, `lib/state/pda_controller_session_actions.dart`, `test/pda_mcp_server_test.dart`)
- **Gap:** `polyglot_app` has no allowlisted per-session `reasoning_effort` switcher, keeping casual chat locked at high effort and preventing agents from dialing effort up/down across task phases.
- **Target:** Add session-scoped `polyglot_set_reasoning_effort` wrapping `setSessionConfigOption`, enforcing a safe lower bound (`low`, never `none/off`), using simple **Last-Write-Wins** semantics (no hidden manual-lock state; user UI controls and agent calls overwrite cleanly), and resetting per session.
- **Done Gate:** MCP schema/dispatch contract tests + Last-Write-Wins local/relay parity tests pass.

---

### `TD-004` — Native Polyglot MCP Semantic Tool Presenters & Clickable Session Portals
- **Gap:** `RoomActionWhitelist` already filters noisy housekeeping tools in Room Mode, but Polyglot's own MCP calls (`polyglot_create_session`, `polyglot_send_to_session`, `polyglot_read_session`, `polyglot_set_ui_mode`, `polyglot_set_cot_visibility`, `pu_*`) still render as generic tool text without domain semantics or direct navigation.
- **`TD-004a` (Wave 0 · `polyglot-client`):**
  - **Write-Set:** `packages/polyglot_ui_kit/*` + desktop tool-call presentation wiring.
  - **Target:** Implement shared `PolyglotToolPresenter` extracting structured session title, target node, portal route, and subtle UI/device semantic cues.
  - **Done Gate:** Unit/widget tests in `polyglot_ui_kit` + desktop CI pass.
- **`TD-004b` (Wave 1 · `polyglot-mobile`, depends on `TD-004a`):**
  - **Write-Set:** `pubspec.yaml` (`polyglot_ui_kit` git ref), `lib/ui/widgets/room_action_whitelist.dart`, `lib/ui/widgets/activity_step_group_card.dart`, `lib/ui/widgets/transcript_entry_card.dart`.
  - **Target:** Render clickable cross-session portal chips (tap jumps straight to target session/node) and refined semantic styling in both Room and Studio streams.
  - **Done Gate:** Widget portal-navigation test + `360×792` overflow gate pass.

---

### `TD-009` — Closed Visual & Motion Design Token System + Spatial Primitives Extraction
- **Wave:** Wave 0 (foundation prerequisite for Wave 1 Bundle)
- **Repo & Write-Set:** `polyglot-mobile` (`lib/ui/sky_islands/*` — **new files only**, zero edits to `chat_screen*.dart`)
- **Gap:** Rapid prototype iteration introduces ad-hoc magic literals (font sizes, border alphas, corner radii, per-widget spring stiffness/damping), creating visual drift across spatial controls.
- **Target:**
  1. Define a minimal, closed Design & Motion Token contract (`sky_island_tokens.dart`): surface elevations, hairline alphas, nested corner radius formula (`R_outer = R_inner + padding`), typography scale steps, spacing rhythm, and 2–3 canonical spring presets.
  2. Promote finalized spatial primitives into clean production modules built strictly from those tokens (top adaptive arc dial, borderless settings constellation, parametric N-shard model fission, omnidirectional thumb-arc effort lever without static bottom slider track, 4-way 180° 3D flip tile, `560ms` hydraulic press).
- **Done Gate:** Zero raw magic visual/spring literals in `lib/ui/sky_islands/*`, all files `< 1,000` LOC, zero idle tickers, `360×792` geometry tests pass.

---

### Wave 1 Bundled Lock Domain (`chat_screen*.dart` — Single Authoritative PR)
> `TD-005`, `TD-006`, `TD-007`, and `TD-008a` share the `ChatScreen` chrome lock domain and execute together in one clean PR immediately after `TD-009` merges.

#### `TD-005` — Sky Islands Main-Flow Overhaul: Header & Bottom Composer De-Cluttering
- **Write-Set:** `lib/ui/chat_screen.dart`, `lib/ui/chat_screen_composer.dart`, `lib/ui/widgets/chat_floating_header.dart`, `lib/ui/widgets/morphing_bubble_dock.dart`, `lib/ui/widgets/code_quick_bar.dart`
- **Target:** Replace legacy header/composer chrome and permanent stacks of small composer pills (`Queue`, provider/model chips, shortcut strips) with the `TD-009` top spatial island + borderless `SETTINGS` cluster, restore a spacious single-capsule darkroom composer on `360dp`, and wire direct **2D floating card / note → Composer Dock magnetic lip** attachment (plus 1D queue drag-to-composer atomic edit swap per ADR 0014).

#### `TD-006` — Widen `ROOM` vs. `STUDIO` Separation & Absorb Standalone CoT Toggle
- **Write-Set:** `lib/ui/chat_screen.dart`, `lib/state/pda_settings_store.dart`, `lib/state/pda_mcp_app_dispatch.dart`
- **Target:** Make `ROOM ↔ STUDIO` the single authoritative cognitive mode switch:
  - **`ROOM`:** CoT completely hidden, minimal composer chrome, quiet `RoomActionWhitelist` stream.
  - **`STUDIO`:** Full engineering cockpit — CoT visible (auto-collapsed to a compact 1-line pill once settled on `360dp` to prevent scroll flood), full tool traces/portals, diffs, engineering affordances.
  - Retire the standalone UI CoT button (keep `polyglot_set_cot_visibility` only as a backward-compatible MCP alias delegating cleanly alongside `polyglot_set_ui_mode`).

#### `TD-007` — Retire Legacy Tap-a-Paragraph Quote Flow
- **Write-Set:** `lib/ui/widgets/room_quote_strip.dart`, `lib/ui/widgets/assistant_markdown_blocks.dart`, `lib/ui/chat_screen_composer.dart`
- **Target:** Remove legacy single-paragraph "Quote & ask" tap triggers and duplicate `RoomQuoteStrip` state so all block quoting routes exclusively through `SingularityWorkspaceController` (`◉ N` orb + collapsible `QuotedContextPill`). Any future partial-substring quote action feeds into the same Singularity pool from the text-selection menu.

#### `TD-008` — Two-Layer `EngineProfile` Model (`(provider, model, reasoningEffort?)`)
- **Architecture:** Keep runtime axes orthogonal & ACP-driven (`provider` = harness/handoff, `model` = weights, `reasoningEffort?` = optional hot-swappable `configOption`), while exposing a cohesive user-facing `EngineProfile` concept.
- **`TD-008a` (Wave 1 Bundle):** Wire the `TD-009` omnidirectional mechanical effort lever + parametric N-shard model fission inside borderless `SETTINGS` for fast single-swipe switching (`lib/ui/chat_screen.dart`, `lib/state/pda_controller_session_actions.dart`).
- **`TD-008b` (Wave 2 Backlog):** Add low-frequency card-collision preset forging (colliding model + effort cards to pin reusable `Neon · Low` / `Codex · High` profiles), reusing the shared floating-card fusion primitive.

---

### `TD-010` — Structured `ask_question` Elicitation & Fast `Approval` Altitude-2 Island (ADR 0014)
- **Wave:** Wave 1 (independent write-set; can also hotfix ahead of Wave 1)
- **Repo & Write-Set:** `polyglot-mobile` (`lib/ui/widgets/approval_sheet_card.dart`, `test/`)
- **Observed device bug:** `_buildQuestionBody` in `approval_sheet_card.dart` only reads `q['message']` (e.g. `"The agent has 4 questions."`) and renders a single plain `TextField`, dropping all structured multiple-choice questions/options even though `packages/polyglot_core/lib/src/models/user_question.dart` already defines the canonical schema. In addition, permission approvals lack an inline `Enable Bypass` shortcut when the user realizes `Bypass Permissions` was left off.
- **Target:**
  1. Parse and render structured multi-question / multiple-choice elicitation cards cleanly on `360×792dp` (reusing `polyglot_core`'s `user_question.dart` contract), falling back to free-text only when no schema is provided.
  2. Upgrade `ApprovalSheetCard` into an Altitude-2 `SkyIslandSurface` interruption island (per ADR 0014) where **`Allow Always`** is the primary dual-action hero (**tap** = allow always; **light flick** = escalate to **`Enable Bypass`** and approve in one motion), while **`Allow Once`** and **`Deny`** stay lower-weight secondary actions (complementing the 4-way 3D Flip Tile for `BYPASS PERMISSIONS` in `SETTINGS`).
- **Done Gate:** Multi-question submit/decline/cancel contract tests + `360×792` layout gate pass.

---

### `TD-011` — Responsive Wide Markdown Table Auto-Pivot & Sticky-Column Fullscreen Lightbox
- **Wave:** Wave 1 (independent write-set; zero overlap with `chat_screen*.dart`)
- **Repo & Write-Set:** `polyglot-mobile` (`lib/ui/widgets/rich_inline_markdown.dart`, `lib/ui/widgets/assistant_markdown_blocks.dart`, `test/`)
- **Observed device UX gap:** `rich_inline_markdown.dart` currently renders all Markdown tables with bare `TableOverflow.scroll`. On `360dp` narrow phones, wide `4+`-column tables force tedious horizontal panning where Column 1 row titles scroll off-screen.
- **Target:**
  1. Keep `2–3` column tables compact inline; automatically pivot **`4+` column wide tables** on narrow viewports (`< 420dp`) into clean stacked vertical row cards (Column 1 as card title, non-empty columns as `Header: Value` pairs, omitting `—` empty cells).
  2. Attach a lightweight top-right `Table View` buoy that opens a pinch-zoomable fullscreen 2D grid with a **frozen sticky first column** (reusing the image lightbox interaction pattern).
- **Done Gate:** `360×792` narrow-viewport zero-overflow widget tests for both narrow (`<=3` cols) and wide (`>=4` cols) tables pass.

---

## Resolved

- **Per-Session Chain-of-Thought (CoT) Visibility Isolation (`lib/state/pda_settings_store.dart`, `lib/state/pda_mcp_app_dispatch.dart`, `lib/ui/chat_screen.dart`):**
  - App-wide `showChainOfThought` in Settings remains the default; per-session overrides (`sessionChainOfThoughtOverrides`) are persisted per `sessionId` and cleaned up on session deletion.
  - `ChatScreen` top-bar CoT toggle reads/writes only the active session; `polyglot_set_cot_visibility` defaults to `args['sessionId'] ?? callerSessionId` (with optional `scope: 'global'`).
  - *Superseded direction:* UI standalone CoT button scheduled for consolidation into `ROOM ↔ STUDIO` under `TD-006`.
