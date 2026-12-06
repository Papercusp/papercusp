-- The logical subject and desired outcome identify the plan across all draft writers.
-- Each source retains its original rubric edition, subject revision and scorecard.
-- FORWARD-COMPAT: the partial unique index covers a new nullable column. Existing rows and prior writers leave it null.
ALTER TABLE harness_shared.harness_plans
    ADD COLUMN IF NOT EXISTS measured_outcome jsonb;

CREATE UNIQUE INDEX IF NOT EXISTS harness_plans_measured_outcome_identity
    ON harness_shared.harness_plans (workspace_id, harness_slug, (measured_outcome->>'identity'))
    WHERE measured_outcome IS NOT NULL;
