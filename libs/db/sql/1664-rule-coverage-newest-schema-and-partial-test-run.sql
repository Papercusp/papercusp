-- rule-event-occurrence-replay-2026-11-30 P-007.
--
-- 1. RULE-COVERAGE-SCHEMA-VERSION: a scope's coverage row records the NEWEST schema
--    version among its recorded occurrences. Migration 1663 seeded the row once
--    (ON CONFLICT DO NOTHING), so a later version was never reflected. The commit
--    trigger now raises it monotonically: an older-version occurrence never lowers
--    it, and the same version leaves the row untouched.
-- 2. RULE-REPLAY-PARTIAL-NO-PROOF: a rules:test call that did not judge the whole
--    covered stream must not write, replace or clear the stored proof
--    (tested_revision + test_receipt), yet its receipt (with the incomplete-history
--    reason) must still be stored. last_test_run holds the latest run receipt of any
--    kind; it is evidence only and never authorizes enable.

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
  ON CONFLICT (workspace_id, pot_slug, event_type) DO UPDATE
     SET schema_version = EXCLUDED.schema_version
   WHERE harness_shared.rule_event_coverage.schema_version < EXCLUDED.schema_version;
  PERFORM pg_advisory_xact_lock(
    hashtext('harness_shared.rule_event_occurrences'),
    hashtext(NEW.workspace_id || '/' || NEW.pot_slug || '/' || NEW.event_type));
  UPDATE harness_shared.rule_event_occurrences
     SET commit_seq = nextval('harness_shared.rule_event_commit_seq')
   WHERE source_key = NEW.source_key AND commit_seq IS NULL;
  RETURN NULL;
END
$fn$;

-- Existing rows: raise each coverage row to the newest version already recorded.
UPDATE harness_shared.rule_event_coverage c
   SET schema_version = o.newest
  FROM (SELECT workspace_id, pot_slug, event_type, max(schema_version) AS newest
          FROM harness_shared.rule_event_occurrences
         GROUP BY workspace_id, pot_slug, event_type) o
 WHERE o.workspace_id = c.workspace_id AND o.pot_slug = c.pot_slug AND o.event_type = c.event_type
   AND c.schema_version < o.newest;

ALTER TABLE harness_shared.local_rules ADD COLUMN IF NOT EXISTS last_test_run jsonb;
COMMENT ON COLUMN harness_shared.local_rules.last_test_run IS
  'Latest rules:test receipt of any kind (complete or partial), with its revision. Evidence only: proof is tested_revision + test_receipt, which a partial or resumed run never writes, replaces or clears.';
