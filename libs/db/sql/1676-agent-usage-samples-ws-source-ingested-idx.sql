-- 1676: index agent_usage_samples by (workspace_id, source, ingested_at) for the
-- interactive-usage freshness read (EI-30453764199366627).
--
-- readInteractiveUsageFreshness() (packages/operator-core/lib/interactive-usage/
-- freshness.ts) asks for the newest ingested_at among a workspace's
-- source='interactive' rows, and for the largest ingest lag among rows received
-- in the last 30 minutes. No index covered ingested_at, so every call ran a
-- parallel sequential scan of the whole table (about 12 GB): mean 10 s per call
-- and the largest disk reader in pg_stat_statements. With this index the newest
-- stamp is a one-row read from the end of the index, and the lag reads only the
-- rows inside the window. INCLUDE (ts) lets the lag read come from the index.
--
-- The migration runner applies each file inside one transaction, so CREATE
-- INDEX CONCURRENTLY is not available here. This plain build blocks inserts
-- into agent_usage_samples while it runs (one pass over the table). On a large
-- live table, pre-build this exact definition with CREATE INDEX CONCURRENTLY
-- first; IF NOT EXISTS then makes this file a no-op.
CREATE INDEX IF NOT EXISTS agent_usage_samples_ws_source_ingested_idx
  ON harness_shared.agent_usage_samples USING btree (workspace_id, source, ingested_at)
  INCLUDE (ts);

COMMENT ON INDEX harness_shared.agent_usage_samples_ws_source_ingested_idx IS
  'Serves readInteractiveUsageFreshness: newest ingested_at per workspace and source, and the recent-window ingest lag (EI-30453764199366627).';
