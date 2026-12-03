-- FORWARD-COMPAT: the receipt index and triggers are additive. Older reports
-- have no hunkFindings and produce no matches. Keep test writes off the PR
-- notification stream unless a review actually recorded the original pass.
CREATE INDEX IF NOT EXISTS pr_review_reports_hunk_receipts_idx
  ON harness_shared.pr_review_reports USING gin ((checks_observed -> 'hunkFindings') jsonb_path_ops)
  WHERE (checks_observed -> 'hunkFindings') IS NOT NULL;

CREATE OR REPLACE FUNCTION harness_shared.emit_pr_receipt_change_notify()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  changed record;
  run_group text;
  test_file text;
  commit_sha text;
  workspace text;
  harness text;
  receipt jsonb;
  previous_receipt jsonb;
  previous_workspace text;
  previous_harness text;
BEGIN
  -- Both sides of a moved key can change a viewer. Read only identity columns:
  -- test_runs can contain large logs and source rows can hold long path arrays.
  FOR side IN 1..2 LOOP
    IF side = 1 THEN
      IF TG_OP = 'INSERT' THEN CONTINUE; END IF;
      changed := OLD;
    ELSE
      IF TG_OP = 'DELETE' THEN CONTINUE; END IF;
      changed := NEW;
    END IF;

    IF TG_TABLE_NAME = 'test_runs' THEN
      run_group := changed.run_group_id;
      test_file := changed.file_path;
      commit_sha := changed.commit_sha;
      workspace := changed.workspace_id;
      harness := changed.harness_slug;
      IF workspace IS NULL OR harness IS NULL THEN CONTINUE; END IF;
    ELSE
      test_file := changed.test_file;
      commit_sha := changed.recorded_sha;
      IF TG_TABLE_NAME = 'test_pass_reuse_candidate_receipts' THEN
        run_group := changed.original_run_group_id;
      ELSE
        run_group := changed.run_group_id;
      END IF;
    END IF;
    IF NULLIF(run_group, '') IS NULL OR commit_sha IS NULL THEN CONTINUE; END IF;
    receipt := jsonb_build_object('runGroupId', run_group, 'testFile', test_file, 'commitSha', commit_sha);
    IF (receipt, workspace, harness) IS NOT DISTINCT FROM
       (previous_receipt, previous_workspace, previous_harness) THEN CONTINUE; END IF;

    -- An UPDATE of the original, or a duplicate native run with a different
    -- id, can retire a pass. Match the observation identity, not the run PK.
    -- Identical payloads coalesce at COMMIT across rows and operations.
    PERFORM pg_notify('sync_invalidate', jsonb_build_object(
      'name', 'harness_shared.' || TG_TABLE_NAME || '.changed',
      'args', jsonb_build_object('workspace_id', pr.workspace_id, 'harness_slug', pr.harness_slug,
                                'pr_number', pr.pr_number, 'op', 'COALESCED'))::text)
      FROM (
        SELECT DISTINCT r.workspace_id, r.harness_slug, r.pr_number
          FROM harness_shared.pr_review_reports r
         WHERE (r.checks_observed -> 'hunkFindings') IS NOT NULL
           AND (r.checks_observed -> 'hunkFindings') @> jsonb_build_array(
             jsonb_build_object('testReceipts', jsonb_build_array(receipt)))
           AND (TG_TABLE_NAME <> 'test_runs' OR (r.workspace_id = workspace AND r.harness_slug = harness))
      ) pr;
    previous_receipt := receipt;
    previous_workspace := workspace;
    previous_harness := harness;
  END LOOP;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE TRIGGER emit_pr_receipt_change_notify_trg
  AFTER INSERT OR UPDATE OR DELETE ON harness_shared.test_runs
  FOR EACH ROW EXECUTE FUNCTION harness_shared.emit_pr_receipt_change_notify();
CREATE OR REPLACE TRIGGER emit_pr_receipt_change_notify_trg
  AFTER INSERT OR UPDATE OR DELETE ON harness_shared.test_executed_sources
  FOR EACH ROW EXECUTE FUNCTION harness_shared.emit_pr_receipt_change_notify();
CREATE OR REPLACE TRIGGER emit_pr_receipt_change_notify_trg
  AFTER INSERT OR UPDATE OR DELETE ON harness_shared.test_pass_reuse_candidate_receipts
  FOR EACH ROW EXECUTE FUNCTION harness_shared.emit_pr_receipt_change_notify();
