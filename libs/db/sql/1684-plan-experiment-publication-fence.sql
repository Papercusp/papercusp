-- Coordinate publication with the existing approval-chain lock (migration 1673).
-- Writers can record experiments concurrently. The integrator takes the exclusive
-- lock only for its last receipt check and the staging ref compare-and-swap.
CREATE OR REPLACE FUNCTION harness_shared.plan_experiment_lock_key(ws text, approval uuid)
RETURNS bigint LANGUAGE sql STABLE STRICT AS $$
  SELECT hashtextextended('plan-approval:' || p.workspace_id || ':' || p.harness_slug || ':' || p.plan_slug, 0)
    FROM harness_shared.plan_approval_revisions p
   WHERE p.workspace_id = ws AND p.approval_id = approval
$$;

CREATE OR REPLACE FUNCTION harness_shared.plan_experiment_evidence_writer()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  approval uuid;
BEGIN
  IF TG_TABLE_NAME = 'experiment_run_manifests' THEN
    approval := NEW.approval_id;
  ELSE
    SELECT m.approval_id INTO approval FROM harness_shared.experiment_run_manifests m
     WHERE m.workspace_id = NEW.workspace_id AND m.run_id = NEW.run_id;
  END IF;
  IF approval IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock_shared(harness_shared.plan_experiment_lock_key(NEW.workspace_id, approval));
  END IF;
  RETURN NEW;
END;
$$;

DO $$
DECLARE
  relation text;
BEGIN
  FOREACH relation IN ARRAY ARRAY['experiment_run_manifests', 'experiment_run_measurements', 'experiment_run_finalizations']
  LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS plan_experiment_evidence_writer ON harness_shared.%I', relation);
    EXECUTE format('CREATE TRIGGER plan_experiment_evidence_writer BEFORE INSERT ON harness_shared.%I
      FOR EACH ROW EXECUTE FUNCTION harness_shared.plan_experiment_evidence_writer()', relation);
  END LOOP;
END;
$$;
