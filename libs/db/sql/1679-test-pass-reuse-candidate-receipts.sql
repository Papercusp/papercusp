-- A test excluded at a later candidate still has exactly one original execution.
-- FORWARD-COMPAT: additive relation. Existing recorders can continue to write
-- and retire source rows without knowing about their candidate confirmations.
CREATE TABLE IF NOT EXISTS harness_shared.test_pass_reuse_candidate_receipts (
  workspace_name          text NOT NULL,
  test_file               text NOT NULL,
  recorded_sha            text NOT NULL,
  run_context             text NOT NULL,
  recorded_git_dir        text NOT NULL,
  runner_identity         text NOT NULL,
  original_run_group_id   text NOT NULL CHECK (original_run_group_id <> ''),
  original_recorded_at    timestamptz NOT NULL,
  candidate_sha           text NOT NULL CHECK (candidate_sha ~ '^([0-9a-f]{40}|[0-9a-f]{64})$'),
  candidate_run_group_id  text NOT NULL CHECK (candidate_run_group_id <> ''),
  candidate_worker_identity text NOT NULL CHECK (candidate_worker_identity <> ''),
  confirmed_at            timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (candidate_sha, workspace_name, test_file, run_context,
               recorded_git_dir, runner_identity, candidate_run_group_id),
  FOREIGN KEY (workspace_name, test_file, recorded_sha, run_context, recorded_git_dir, runner_identity)
    REFERENCES harness_shared.test_executed_sources
      (workspace_name, test_file, recorded_sha, run_context, recorded_git_dir, runner_identity)
    ON DELETE CASCADE
);

-- Source proof replacement or retirement must also retire its confirmations.
CREATE INDEX IF NOT EXISTS test_pass_reuse_candidate_receipts_origin_idx
  ON harness_shared.test_pass_reuse_candidate_receipts
    (workspace_name, test_file, recorded_sha, run_context, recorded_git_dir, runner_identity);

COMMENT ON TABLE harness_shared.test_pass_reuse_candidate_receipts IS
  'A runtime-confirmed reuse at a clean candidate. The group and time of the original pass remain distinct from those of the confirmation.';
