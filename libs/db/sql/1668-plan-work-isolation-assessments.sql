-- isolated-revision-evaluation-and-plan-admission-2026-11-28 P-001 (R-1, rubric rev 8):
-- the standalone isolation assessment records its verdict and the allocations it inspected.
--
-- A standalone isolation assessment is a standalone run (D-001: the Grade workflow owns
-- standalone assessment). It works in its own plan_work_allocations row (subject_kind
-- 'standalone', created by 1666) and inspects other allocations from outside them: one live
-- allocation per identity, and no writable resource name shared between any two of them or
-- with the assessor's own set. Each finished assessment writes exactly one row here with the
-- verdict, every allocation it inspected and the findings behind the verdict. An assessment
-- that wrote no row has no result.
--
-- Reuse: the record hangs off plan_work_allocations instead of introducing a new run table.
-- A Grade scorecard (P-006) cites a row by assessment_id.
--
-- Rows are insert-only. The insert trigger refuses an assessor that is not a ready standalone
-- allocation, an inspected id that does not exist in the same workspace, a duplicate inspected
-- id, and the assessor inspecting itself. Update and delete are refused outright.

CREATE TABLE IF NOT EXISTS harness_shared.plan_work_isolation_assessments (
  assessment_id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  assessor_allocation_id   uuid NOT NULL
                             REFERENCES harness_shared.plan_work_allocations (allocation_id),
  workspace_id             text NOT NULL CHECK (workspace_id <> ''),
  verdict                  text NOT NULL CHECK (verdict IN ('isolated', 'not-isolated')),
  inspected_allocation_ids uuid[] NOT NULL CHECK (cardinality(inspected_allocation_ids) > 0),
  findings                 jsonb NOT NULL DEFAULT '[]'::jsonb
                             CHECK (jsonb_typeof(findings) = 'array'),
  assessed_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT plan_work_isolation_assessments_verdict_ck
    CHECK ((verdict = 'isolated') = (jsonb_array_length(findings) = 0))
);

COMMENT ON TABLE harness_shared.plan_work_isolation_assessments IS
  'Insert-only result of a standalone isolation assessment (P-001 of isolated-revision-evaluation-and-plan-admission-2026-11-28): its verdict, the plan-work allocations it inspected and the findings behind the verdict.';

CREATE INDEX IF NOT EXISTS plan_work_isolation_assessments_assessor_idx
  ON harness_shared.plan_work_isolation_assessments (assessor_allocation_id, assessed_at);

CREATE OR REPLACE FUNCTION harness_shared.plan_work_isolation_assessment_guard() RETURNS trigger
LANGUAGE plpgsql AS $fn$
DECLARE
  assessor record;
  missing  uuid[];
BEGIN
  IF TG_OP <> 'INSERT' THEN
    RAISE EXCEPTION 'plan_work_isolation_assessments row % is insert-only', OLD.assessment_id
      USING ERRCODE = 'restrict_violation';
  END IF;

  SELECT subject_kind, state, workspace_id INTO assessor
    FROM harness_shared.plan_work_allocations
   WHERE allocation_id = NEW.assessor_allocation_id;
  IF NOT FOUND OR assessor.subject_kind <> 'standalone' OR assessor.state <> 'ready' THEN
    RAISE EXCEPTION 'assessor allocation % is not a ready standalone allocation', NEW.assessor_allocation_id
      USING ERRCODE = 'check_violation';
  END IF;
  IF assessor.workspace_id <> NEW.workspace_id THEN
    RAISE EXCEPTION 'assessor allocation % belongs to another workspace', NEW.assessor_allocation_id
      USING ERRCODE = 'check_violation';
  END IF;

  IF (SELECT count(DISTINCT x) FROM unnest(NEW.inspected_allocation_ids) AS x)
       <> cardinality(NEW.inspected_allocation_ids) THEN
    RAISE EXCEPTION 'inspected allocation ids repeat an id'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.assessor_allocation_id = ANY (NEW.inspected_allocation_ids) THEN
    RAISE EXCEPTION 'assessor allocation % cannot inspect itself', NEW.assessor_allocation_id
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT array_agg(x) INTO missing
    FROM unnest(NEW.inspected_allocation_ids) AS x
   WHERE NOT EXISTS (
     SELECT 1 FROM harness_shared.plan_work_allocations a
      WHERE a.allocation_id = x AND a.workspace_id = NEW.workspace_id);
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'inspected allocations % do not exist in workspace %', missing, NEW.workspace_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  RETURN NEW;
END
$fn$;

DROP TRIGGER IF EXISTS plan_work_isolation_assessments_guard
  ON harness_shared.plan_work_isolation_assessments;
CREATE TRIGGER plan_work_isolation_assessments_guard
  BEFORE INSERT OR UPDATE OR DELETE ON harness_shared.plan_work_isolation_assessments
  FOR EACH ROW EXECUTE FUNCTION harness_shared.plan_work_isolation_assessment_guard();
