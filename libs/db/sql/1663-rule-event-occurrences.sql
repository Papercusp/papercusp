-- Rule-event occurrence history (rule-event-occurrence-replay-2026-11-30 P-001, R-1/R-2).
-- Additive. The per-key latch (event_key_fires) keeps only the latest payload; a
-- COVERED event type additionally records every committed occurrence here, in the
-- same statement/transaction as its latch, whether or not anyone listens.

-- Scope-level coverage: when recording began, the schema version, and what
-- retention has already removed, so a reader can tell a gap from an empty range.
CREATE TABLE IF NOT EXISTS harness_shared.rule_event_coverage (
  workspace_id text NOT NULL,
  pot_slug text NOT NULL DEFAULT '',
  event_type text NOT NULL,
  schema_version integer NOT NULL CHECK (schema_version > 0),
  covered_since timestamptz NOT NULL DEFAULT clock_timestamp(),
  retention_days integer NOT NULL CHECK (retention_days > 0),
  pruned_through_seq bigint NOT NULL DEFAULT 0 CHECK (pruned_through_seq >= 0),
  pruned_through_at timestamptz,
  PRIMARY KEY (workspace_id, pot_slug, event_type)
);

-- Commit order, not insert order. `source_key` is preallocated when the row is
-- inserted, so a slow writer can hold a LOWER key than a writer that commits
-- first. `commit_seq` is assigned by the deferred constraint trigger below, at
-- commit time, under a per-scope transaction advisory lock: the lock is released
-- only after the transaction is visible, so a reader that sees seq N also sees
-- every committed seq below N in that scope. Paging by commit_seq cannot skip a
-- late commit; paging by source_key could.
--
-- Shared rows are written AT COMMIT, by that same trigger, never while a
-- producer's transaction is open: the scope's coverage row and — for an origin
-- writer recording inside its own transaction (`latch_workspace` set) — the
-- event-key latch. An open origin transaction therefore holds only its own
-- occurrence row, and a slow producer cannot stall every other emitter of the
-- key on the latch row. Lock order is fixed (latch row, coverage row, scope
-- advisory lock) and matches the emitter path, whose single statement takes the
-- latch row before its commit runs this trigger.
CREATE SEQUENCE IF NOT EXISTS harness_shared.rule_event_commit_seq;

CREATE TABLE IF NOT EXISTS harness_shared.rule_event_occurrences (
  source_key bigserial PRIMARY KEY,
  occurrence_id uuid NOT NULL DEFAULT gen_random_uuid(),
  workspace_id text NOT NULL,
  pot_slug text NOT NULL DEFAULT '',
  event_type text NOT NULL,
  event_key text NOT NULL,
  schema_version integer NOT NULL CHECK (schema_version > 0),
  origin text NOT NULL,
  producer_id text NOT NULL,
  occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  inputs jsonb NOT NULL,
  -- The retention policy in force when produced; seeds the scope's coverage row.
  retention_days integer NOT NULL CHECK (retention_days > 0),
  -- Set by an origin writer: the latch workspace the commit trigger upserts.
  -- NULL for the emitter path, whose own statement already wrote the latch.
  latch_workspace text,
  commit_seq bigint,
  CONSTRAINT rule_event_occurrences_occurrence_id_key UNIQUE (occurrence_id),
  CONSTRAINT rule_event_occurrences_commit_seq_key UNIQUE (commit_seq),
  -- The idempotent receiver: one stored occurrence per producer identity.
  CONSTRAINT rule_event_occurrences_producer_key UNIQUE (workspace_id, pot_slug, event_type, producer_id),
  CHECK (jsonb_typeof(inputs) = 'object'),
  CHECK (length(producer_id) BETWEEN 1 AND 200)
);
CREATE INDEX IF NOT EXISTS rule_event_occurrences_scope_seq_idx
  ON harness_shared.rule_event_occurrences (workspace_id, pot_slug, event_type, commit_seq)
  WHERE commit_seq IS NOT NULL;

CREATE OR REPLACE FUNCTION harness_shared.rule_event_assign_commit_seq() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, harness_shared AS $fn$
BEGIN
  IF NEW.latch_workspace IS NOT NULL THEN
    INSERT INTO harness_shared.event_key_fires
      (workspace_id, event_key, first_fired_at, last_fired_at, last_fired_by, last_payload, fire_count)
    VALUES (NEW.latch_workspace, NEW.event_key, now(), now(), NEW.origin, NEW.inputs, 1)
    ON CONFLICT (workspace_id, event_key) DO UPDATE
       SET last_fired_at = now(), last_fired_by = EXCLUDED.last_fired_by,
           last_payload = EXCLUDED.last_payload,
           fire_count = harness_shared.event_key_fires.fire_count + 1;
  END IF;
  INSERT INTO harness_shared.rule_event_coverage
    (workspace_id, pot_slug, event_type, schema_version, retention_days)
  VALUES (NEW.workspace_id, NEW.pot_slug, NEW.event_type, NEW.schema_version, NEW.retention_days)
  ON CONFLICT (workspace_id, pot_slug, event_type) DO NOTHING;
  PERFORM pg_advisory_xact_lock(
    hashtext('harness_shared.rule_event_occurrences'),
    hashtext(NEW.workspace_id || '/' || NEW.pot_slug || '/' || NEW.event_type));
  UPDATE harness_shared.rule_event_occurrences
     SET commit_seq = nextval('harness_shared.rule_event_commit_seq')
   WHERE source_key = NEW.source_key AND commit_seq IS NULL;
  RETURN NULL;
END
$fn$;

DO $trg$ BEGIN
  CREATE CONSTRAINT TRIGGER rule_event_occurrences_commit_seq
    AFTER INSERT ON harness_shared.rule_event_occurrences
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION harness_shared.rule_event_assign_commit_seq();
EXCEPTION WHEN duplicate_object THEN NULL;
END $trg$;

-- One applied decision per (occurrence, rule, revision): the evaluated inputs,
-- the definition that was live, and the action receipt it produced. A retried
-- delivery keeps the original row (ON CONFLICT DO NOTHING at the writer), so a
-- later edit can be compared against what actually ran.
CREATE TABLE IF NOT EXISTS harness_shared.rule_event_decisions (
  occurrence_id uuid NOT NULL,
  workspace_id text NOT NULL,
  pot_slug text NOT NULL DEFAULT '',
  rule_id text NOT NULL,
  rule_source text NOT NULL,
  rule_revision integer NOT NULL CHECK (rule_revision > 0),
  rule_definition jsonb NOT NULL,
  inputs jsonb NOT NULL,
  action jsonb NOT NULL,
  receipt_id text NOT NULL,
  decided_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (occurrence_id, rule_source, rule_revision),
  CHECK (jsonb_typeof(rule_definition) = 'object')
);
CREATE INDEX IF NOT EXISTS rule_event_decisions_receipt_idx
  ON harness_shared.rule_event_decisions (receipt_id);

GRANT SELECT, INSERT, UPDATE, DELETE ON harness_shared.rule_event_coverage TO harness_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON harness_shared.rule_event_occurrences TO harness_app;
GRANT SELECT, INSERT ON harness_shared.rule_event_decisions TO harness_app;
GRANT USAGE, SELECT ON SEQUENCE harness_shared.rule_event_occurrences_source_key_seq TO harness_app;
GRANT USAGE, SELECT ON SEQUENCE harness_shared.rule_event_commit_seq TO harness_app;

ALTER TABLE harness_shared.rule_event_coverage ENABLE ROW LEVEL SECURITY;
ALTER TABLE harness_shared.rule_event_occurrences ENABLE ROW LEVEL SECURITY;
ALTER TABLE harness_shared.rule_event_decisions ENABLE ROW LEVEL SECURITY;
DO $policy$ BEGIN
  CREATE POLICY rule_event_coverage_workspace_isolation ON harness_shared.rule_event_coverage FOR ALL
    USING (workspace_id = current_setting('app.workspace_id', true))
    WITH CHECK (workspace_id = current_setting('app.workspace_id', true));
EXCEPTION WHEN duplicate_object THEN NULL;
END $policy$;
DO $policy$ BEGIN
  CREATE POLICY rule_event_occurrences_workspace_isolation ON harness_shared.rule_event_occurrences FOR ALL
    USING (workspace_id = current_setting('app.workspace_id', true))
    WITH CHECK (workspace_id = current_setting('app.workspace_id', true));
EXCEPTION WHEN duplicate_object THEN NULL;
END $policy$;
DO $policy$ BEGIN
  CREATE POLICY rule_event_decisions_workspace_isolation ON harness_shared.rule_event_decisions FOR ALL
    USING (workspace_id = current_setting('app.workspace_id', true))
    WITH CHECK (workspace_id = current_setting('app.workspace_id', true));
EXCEPTION WHEN duplicate_object THEN NULL;
END $policy$;
