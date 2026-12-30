# `lib/ui/widgets` — Shared Mobile Transcript, Markdown & Overlay Widgets

Reusable Aerospace and Archipelago UI components for transcript cards, rich Markdown/tables/media, approval prompts, composer helpers, Room/Studio styling, and floating status overlays.

## Boundaries (Must NOT Enter)
- **Presentation and interaction only:** Session state, Relay transport, local FFI orchestration, and persistence belong in `lib/state/` or `lib/knowledge/`; closed ADR 0014 spatial base primitives belong in `lib/ui/sky_islands/`.
- **File-size ratchet:** Keep every Dart file at or below `1,000` LOC (`test/architecture_boundary_test.dart`).

## File Responsibility Index
- **Transcript & portals:** `transcript_entry_card.dart` (+ parts `activity_step_group_card.dart`, `transcript_entry_card_blocks.dart`) — Entry card renderer, collapsible thought/tool group bar, and shell/system blocks; `inline_anchor_branch_strip.dart`, `branch_tail_preview_body.dart` — Inline ADR 0007 side-branch strip and bounded tail preview; `child_completion_portal_chip.dart`, `polyglot_session_portal.dart` — Child-completion chip and cross-session portal target resolver; `voice_message_bubble.dart` — Compact waveform voice-note bubble.
- **Markdown, rich inline & tables:** `assistant_markdown_blocks.dart` — Top-level Markdown block parser/body with peel wrappers; `rich_inline_markdown.dart` (+ parts `rich_inline_chisel_mark.dart`, `rich_inline_style_shimmer.dart`) — Room/Studio Markdown theme, chisel-tip highlighter mark, and sanitized inline CSS/shimmer spans; `responsive_markdown_table.dart` (+ part `responsive_table_lightbox.dart`) — Wide-table card pivot and fullscreen sticky-header 2D table lightbox.
- **Media & composer helpers:** `inline_image_lightbox.dart`, `remote_media_image.dart` — Local/remote inline image cards, path resolution, and fullscreen lightbox; `composer_attachments.dart`, `composer_intellisense.dart`, `quoted_context_pill.dart` — Staged attachment tray, `!`/`!!`/`/`/`@` triggers, and collapsible pending-quote pill.
- **Approvals, sheets & overlays:** `approval_sheet_card.dart`, `approval_question_body.dart` — Altitude-2 permission and structured `ask_question`/elicitation card; `chat_floating_header.dart`, `chat_settings_constellation_overlay.dart`, `chat_session_actions_sheet.dart`, `chat_picker_sheets.dart`, `session_action_dialogs.dart` — Chat header, settings constellation, transcript export/actions/status sheets, and rename/delete dialogs; `sky_fleet_drawer.dart`, `sky_fleet_buoy.dart`, `sky_queue_rail_island.dart` — Detached background-task buoy/drawer and 1D FIFO prompt queue rail.
- **Foundations, physics & Room/Studio theming:** `aerospace_controls.dart`, `aerospace_sheet.dart`, `floating_island.dart`, `liquid_spring_physics.dart` — Shared sheet controls, live-themed modal sheet helper, floating-island container, and spring-physics primitives; `polyglot_surface_theme.dart`, `room_style.dart`, `room_action_whitelist.dart` — Room<->Studio `ThemeExtension`, Room footer mark/palette, and high-impact Room action status filter.

## Upstream / Downstream Map
- **Upstream callers:** `lib/ui/`, `lib/ui/home/`, `lib/ui/knowledge/`, `lib/ui/settings/`, `lib/ui/sheets/`, `lib/ui/sky_islands/`, `lib/ui/workspace/`.
- **Downstream callees:** `lib/state/`, `lib/ui/` (`chat_timeline_stability.dart`), `lib/ui/sky_islands/`, `lib/ui/sheets/`, `lib/ui/knowledge/`, `package:polyglot_core`, `package:polyglot_ui_kit`, `package:acp`, `package:gpt_markdown`.
