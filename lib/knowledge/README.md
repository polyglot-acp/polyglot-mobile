# `lib/knowledge` — Mobile Knowledge Domain, Sync & MCP Handlers

Widget-free knowledge layer owning tenant-scoped local persistence, Stage 2 card/edge graph indexing, Relay Hub synchronization, Context Radar prompt injection, and local MCP knowledge/taxonomy handlers (`ADR 0016`).

## Boundaries (Must NOT Enter)
- **No Flutter widget or UI-kit imports:** Only `package:flutter/foundation.dart` (`ChangeNotifier`) is imported here; knowledge UI views and sheets live under `lib/ui/knowledge/`.
- **No background polling:** `mobile_knowledge_service_sync.dart` synchronizes strictly on Relay Hub connect, node-inventory, and `knowledge.changed` events.
- **Structural decomposition:** Split by cohesive responsibilities and dependency direction rather than mechanical line count; org-wide `polyglot_guard` blocks new cross-file import cycles and new handwritten Dart `part`/`part of` directives (fan-out, mutable fields, and complexity are non-blocking PR advisories).

## File Responsibility Index
- `mobile_knowledge_service.dart` (+ parts `mobile_knowledge_service_kb.dart`, `mobile_knowledge_service_kb_graph.dart`, `mobile_knowledge_service_sync.dart`) — Reactive knowledge coordinator, Stage 2 card/graph queries and mutations, Stage A retrieval funnel, Stage B Auto-MOC consolidation, and event-driven Primary Authority sync.
- `mobile_knowledge_store.dart` (+ part `mobile_knowledge_store_index.dart`) — Tenant-partitioned (`hubServerUrl`, `userId`) atomic local persistence, optimistic outbox, and incremental Stage 2 card/edge secondary indexes.
- `hub_knowledge_sync_port.dart` — Stateless Hub C2C WebSocket implementation of `KnowledgeSyncPort` correlating `knowledge.*.req` / `knowledge.*.res` envelopes.
- `mobile_context_radar_hook.dart` — `ADR 0008` `before_prompt` hook injecting a policy-scoped, byte-bounded (`<= 1,536` UTF-8 bytes) Active Context Radar once per `(sessionId, rev)` or context reset.
- `pda_mcp_kb_handler.dart`, `pda_mcp_kb_tool_definitions.dart` — Local MCP handler and protocol-aligned schema constants for the five `polyglot_kb_*` extension tools.
- `pda_mcp_taxonomy_handler.dart` — Local MCP handler and tool definitions for `polyglot_taxonomy_*` folder and session-filing tools.

## Upstream / Downstream Map
- **Upstream callers:** `lib/state/` (`PdaController`, `PdaMcpServer`), `lib/ui/` (`chat_screen.dart`, `nodes_sessions_screen.dart`), `lib/ui/home/`, `lib/ui/knowledge/`, `lib/ui/workspace/`.
- **Downstream callees:** `package:polyglot_core`, `lib/state/` (leaf `pda_mcp_tool_result.dart`, async write queue, and secret/store helpers), `lib/state/hooks/`.
