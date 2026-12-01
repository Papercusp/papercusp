-- rule-event-occurrence-replay-2026-11-30 P-009 (RULE-DECISION-RETENTION,
-- RULE-OCCURRENCE-PRUNE-FAIRNESS, RULE-OCCURRENCE-PRUNED-EXPLAIN).
--
-- 1. A decision carries what it needs to find its retention WITHOUT its occurrence:
--    the occurrence's event type, the occurrence's pot and the retention window that
--    applied to the occurrence. Pruning an occurrence therefore leaves its in-window
--    decisions readable, and pot-visible, until their own decided_at expires.
-- 2. rule_event_coverage.prune_attempted_at is the durable round-robin position of the
--    scheduled prune pass. A pass claims the least-recently-attempted scopes first, so
--    every covered scope is reached within ceil(scopes / N) passes, across restarts, and
--    a scope whose prune fails moves to the back instead of starving later scopes.

ALTER TABLE harness_shared.rule_event_decisions
  ADD COLUMN IF NOT EXISTS event_type text,
  ADD COLUMN IF NOT EXISTS occurrence_pot_slug text,
  ADD COLUMN IF NOT EXISTS retention_days integer;

UPDATE harness_shared.rule_event_decisions d
   SET event_type = COALESCE(d.event_type, o.event_type),
       occurrence_pot_slug = COALESCE(d.occurrence_pot_slug, o.pot_slug),
       retention_days = COALESCE(d.retention_days, o.retention_days)
  FROM harness_shared.rule_event_occurrences o
 WHERE o.workspace_id = d.workspace_id AND o.occurrence_id = d.occurrence_id
   AND (d.event_type IS NULL OR d.occurrence_pot_slug IS NULL OR d.retention_days IS NULL);

-- A decision whose occurrence is already gone keeps its row. order.updated is the only
-- covered event type from 1663 through this migration and its policy is 30 days; the
-- decision's own rule pot is the best surviving evidence of the occurrence's scope.
UPDATE harness_shared.rule_event_decisions
   SET event_type = COALESCE(event_type, 'order.updated'),
       occurrence_pot_slug = COALESCE(occurrence_pot_slug, pot_slug),
       retention_days = COALESCE(retention_days, 30)
 WHERE event_type IS NULL OR occurrence_pot_slug IS NULL OR retention_days IS NULL;

-- Copy the scope columns from the decided occurrence, which is the authority for the
-- retention that applies to it. A writer that predates this migration (the staging
-- build until it advances) omits them and still inserts a complete row; a value the
-- writer supplies is used only when no stored occurrence can answer.
CREATE OR REPLACE FUNCTION harness_shared.rule_event_decision_fill_scope() RETURNS trigger
LANGUAGE plpgsql AS $fn$
DECLARE
  v_type text;
  v_pot text;
  v_retention integer;
BEGIN
  SELECT o.event_type, o.pot_slug, o.retention_days INTO v_type, v_pot, v_retention
    FROM harness_shared.rule_event_occurrences o
   WHERE o.workspace_id = NEW.workspace_id AND o.occurrence_id = NEW.occurrence_id;
  NEW.event_type := COALESCE(v_type, NEW.event_type);
  NEW.occurrence_pot_slug := COALESCE(v_pot, NEW.occurrence_pot_slug);
  NEW.retention_days := COALESCE(v_retention, NEW.retention_days);
  RETURN NEW;
END $fn$;

DROP TRIGGER IF EXISTS rule_event_decision_fill_scope ON harness_shared.rule_event_decisions;
CREATE TRIGGER rule_event_decision_fill_scope
  BEFORE INSERT ON harness_shared.rule_event_decisions
  FOR EACH ROW EXECUTE FUNCTION harness_shared.rule_event_decision_fill_scope();

-- FORWARD-COMPAT: the deployed :3070 release predates migration 1663 and never reads or writes rule_event_decisions, and the staging build's older writer omits these columns, which the BEFORE INSERT trigger above fills from the decided occurrence, so no live writer can violate NOT NULL.
ALTER TABLE harness_shared.rule_event_decisions
  ALTER COLUMN event_type SET NOT NULL,
  ALTER COLUMN occurrence_pot_slug SET NOT NULL,
  ALTER COLUMN retention_days SET NOT NULL;

DO $constraint$ BEGIN
  ALTER TABLE harness_shared.rule_event_decisions
    ADD CONSTRAINT rule_event_decisions_retention_days_check CHECK (retention_days > 0);
EXCEPTION WHEN duplicate_object THEN NULL;
END $constraint$;

CREATE INDEX IF NOT EXISTS rule_event_decisions_scope_decided_idx
  ON harness_shared.rule_event_decisions (workspace_id, occurrence_pot_slug, event_type, decided_at);

ALTER TABLE harness_shared.rule_event_coverage
  ADD COLUMN IF NOT EXISTS prune_attempted_at timestamptz;

CREATE INDEX IF NOT EXISTS rule_event_coverage_prune_order_idx
  ON harness_shared.rule_event_coverage (prune_attempted_at NULLS FIRST, workspace_id, pot_slug, event_type);
