-- 1671 — index the delegate-usage rows the spend-ledger bridge sweeps.
-- isolated-revision-evaluation-and-plan-admission-2026-11-28#P-008 (WI-6554700010074047).
--
-- Delegate (headless orchestrator) runs write one agent_usage_samples row per run with
-- source = 'jsonl' and no usage_event_key. The bridge in
-- packages/operator-core/lib/interactive-usage/bridge-delegate-usage.ts finds the rows
-- not yet in provider_usage_events with an anti-join, in id order. These rows are under
-- 1% of the table (48k of 6.5M when measured), so without this index each sweep reads
-- the whole table.
--
-- The migration runner wraps each file in a transaction, so this uses ordinary
-- CREATE INDEX. On a large live table, pre-build this exact definition with
-- CREATE INDEX CONCURRENTLY before applying; IF NOT EXISTS makes the migration
-- a no-op after that online build.

CREATE INDEX IF NOT EXISTS agent_usage_samples_ws_jsonl_id_idx
  ON harness_shared.agent_usage_samples (workspace_id, id)
  WHERE source = 'jsonl';

COMMENT ON INDEX harness_shared.agent_usage_samples_ws_jsonl_id_idx IS
  'delegate usage bridge: jsonl rows per workspace in id order (bridge-delegate-usage.ts)';
