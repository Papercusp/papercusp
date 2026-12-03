-- 1674 — durable resume cursor for grading an experiment run
-- (plan isolated-revision-evaluation-and-plan-admission-2026-11-28, P-006 / R-6).
--
-- Grading a finalized run pages through every case slot (gradeExperimentRun in
-- packages/operator-core/lib/check-results-ledger.ts). A grader can stop part-way:
-- the operator restarts, the session is respawned, or the run is very large. This
-- table saves, after each page, the cursor for the next page and the partial grade
-- so far. A restarted grader continues from the saved cursor, so it neither skips
-- nor repeats a page.
--
-- One row per (workspace, run, generation, consumer). The row is overwritten as the
-- grader advances; it is working state, not evidence. The evidence stays in the
-- append-only 1672 tables, and the finished grade is stored on the scorecard.
-- A cursor of NULL with a partial grade means the last page was already processed.
--
-- Why not extend an existing table: the 1672 tables are append-only by design and
-- must stay so, and a cursor must be updated in place. No other table stores
-- per-consumer progress through an experiment run.
--
-- Row-level security follows the sibling tables (1669, 1672): none. Access is
-- scoped by workspace_id in the reader.

CREATE TABLE IF NOT EXISTS harness_shared.experiment_grade_cursors (
  workspace_id  text NOT NULL,
  run_id        text NOT NULL,
  generation    integer NOT NULL CHECK (generation >= 1),
  consumer      text NOT NULL CHECK (consumer <> '' AND octet_length(consumer) <= harness_shared.experiment_identity_limit()),
  cursor        text,
  partial       jsonb NOT NULL CHECK (jsonb_typeof(partial) = 'object'),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, run_id, generation, consumer),
  FOREIGN KEY (workspace_id, run_id)
    REFERENCES harness_shared.experiment_run_manifests (workspace_id, run_id)
);

COMMENT ON TABLE harness_shared.experiment_grade_cursors IS
  'P-006/R-6: where a grader stopped while paging an experiment run. cursor is the next page to read (NULL = done); partial is the grade so far. Overwritten as grading advances; the evidence itself lives in the append-only 1672 tables.';
COMMENT ON COLUMN harness_shared.experiment_grade_cursors.consumer IS
  'Who is grading, for example scorecards:emit plus the rubric ref. Two graders of the same run keep separate cursors.';
COMMENT ON COLUMN harness_shared.experiment_grade_cursors.cursor IS
  'Opaque page cursor from readExperimentRunPage. NULL means the final page was processed and partial is the complete grade.';
