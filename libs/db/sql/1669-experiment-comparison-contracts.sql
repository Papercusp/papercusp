-- 1669 — immutable comparison contracts for code-revision experiments
-- (plan isolated-revision-evaluation-and-plan-admission-2026-11-28, P-002 / R-2).
--
-- A code-revision experiment fixes its comparison contract BEFORE any arm runs:
-- the scorer's tie rule (uncertainty tolerance + minimum detectable effect), each
-- arm's pinned identity (resolved commit, submodule pins, build digest, entry point
-- and its digest, runtime digest) and the arm order policy + seed. The run's verdict
-- stays in experiment_runs; this row is the contract it was judged under.
--
-- The trigger makes the contract immutable once the first result is written
-- (first_result_at set): the tie rule, the contract body and its digest cannot be
-- changed afterwards by the tool, by a direct UPDATE, or by clearing
-- first_result_at. Arm identities may still be filled while first_result_at is null.

CREATE TABLE IF NOT EXISTS harness_shared.experiment_comparison_contracts (
  workspace_id     text NOT NULL,
  battery_id       text NOT NULL,
  test_id          text NOT NULL DEFAULT 'code-revision',
  contract         jsonb NOT NULL,
  contract_digest  text NOT NULL CHECK (contract_digest ~ '^[0-9a-f]{64}$'),
  tie_rule         jsonb NOT NULL,
  arm_identities   jsonb NOT NULL DEFAULT '[]'::jsonb,
  fixed_at         timestamptz NOT NULL DEFAULT now(),
  first_result_at  timestamptz,
  PRIMARY KEY (workspace_id, battery_id)
);

COMMENT ON TABLE harness_shared.experiment_comparison_contracts IS
  'P-002/R-2: the comparison contract (tie rule, arm identities, order policy) a code-revision experiment is judged under; immutable once first_result_at is set.';

CREATE OR REPLACE FUNCTION harness_shared.experiment_comparison_contract_immutable()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF OLD.first_result_at IS NOT NULL THEN
    IF NEW.first_result_at IS DISTINCT FROM OLD.first_result_at
       OR NEW.tie_rule IS DISTINCT FROM OLD.tie_rule
       OR NEW.contract IS DISTINCT FROM OLD.contract
       OR NEW.contract_digest IS DISTINCT FROM OLD.contract_digest
       OR NEW.arm_identities IS DISTINCT FROM OLD.arm_identities THEN
      RAISE EXCEPTION 'experiment comparison contract %/% is immutable after its first result',
        OLD.workspace_id, OLD.battery_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS experiment_comparison_contract_immutable
  ON harness_shared.experiment_comparison_contracts;
CREATE TRIGGER experiment_comparison_contract_immutable
  BEFORE UPDATE ON harness_shared.experiment_comparison_contracts
  FOR EACH ROW EXECUTE FUNCTION harness_shared.experiment_comparison_contract_immutable();

CREATE OR REPLACE FUNCTION harness_shared.experiment_comparison_contract_no_delete()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF OLD.first_result_at IS NOT NULL THEN
    RAISE EXCEPTION 'experiment comparison contract %/% has a result and cannot be deleted',
      OLD.workspace_id, OLD.battery_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS experiment_comparison_contract_no_delete
  ON harness_shared.experiment_comparison_contracts;
CREATE TRIGGER experiment_comparison_contract_no_delete
  BEFORE DELETE ON harness_shared.experiment_comparison_contracts
  FOR EACH ROW EXECUTE FUNCTION harness_shared.experiment_comparison_contract_no_delete();
