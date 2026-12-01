-- 1667-plan-work-staging-admission.sql
--
-- isolated-revision-evaluation-and-plan-admission-2026-11-28 P-001 (AUTO-BAR-R-1-P-001):
-- the admission ledger that keeps a plan's private commits out of shared staging until they
-- are admitted.
--
-- A plan works in a private working copy whose commits land on its private origin (migration
-- 1666). When the plan acknowledges a private commit, the commit is recorded here as a PRIVATE
-- HEAD of that allocation. A private head may enter staging only while it carries a current
-- (unrevoked) ADMISSION RECEIPT for that exact commit. Every staging writer and the
-- staging-ref guard consult this ledger (packages/operator-core/lib/plan-isolation/
-- staging-admission.ts).
--
-- Invariants enforced here rather than trusted to callers:
--   * acknowledging a private head is idempotent: an interrupted acknowledgement that is
--     retried hits the same (allocation_id, commit_sha) row and creates nothing new;
--   * a commit is a private head of at most ONE allocation (two plans can never both claim it);
--   * private heads are insert-only;
--   * a receipt can only name a recorded private head of the same allocation, for that exact
--     commit; at most one live receipt per head;
--   * receipts are never deleted; the only permitted change is revocation, which is final.

CREATE TABLE IF NOT EXISTS harness_shared.plan_work_private_heads (
  allocation_id    uuid NOT NULL
                     REFERENCES harness_shared.plan_work_allocations (allocation_id) ON DELETE RESTRICT,
  commit_sha       text NOT NULL CHECK (commit_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  acknowledged_by  text NOT NULL CHECK (acknowledged_by <> ''),
  acknowledged_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (allocation_id, commit_sha)
);

COMMENT ON TABLE harness_shared.plan_work_private_heads IS
  'Private commits acknowledged by a plan-work allocation (P-001 of isolated-revision-evaluation-and-plan-admission-2026-11-28). A row here keeps the commit out of staging until plan_work_admission_receipts holds a live receipt for that exact commit. Insert-only.';

CREATE UNIQUE INDEX IF NOT EXISTS plan_work_private_heads_commit_uniq
  ON harness_shared.plan_work_private_heads (commit_sha);

CREATE OR REPLACE FUNCTION harness_shared.plan_work_private_heads_guard()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'plan_work_private_heads row (%, %) is never deleted', OLD.allocation_id, OLD.commit_sha
      USING ERRCODE = 'check_violation';
  END IF;
  RAISE EXCEPTION 'plan_work_private_heads row (%, %) is insert-only', OLD.allocation_id, OLD.commit_sha
    USING ERRCODE = 'check_violation';
END;
$$;

DROP TRIGGER IF EXISTS plan_work_private_heads_guard_trg ON harness_shared.plan_work_private_heads;
CREATE TRIGGER plan_work_private_heads_guard_trg
  BEFORE UPDATE OR DELETE ON harness_shared.plan_work_private_heads
  FOR EACH ROW EXECUTE FUNCTION harness_shared.plan_work_private_heads_guard();

CREATE TABLE IF NOT EXISTS harness_shared.plan_work_admission_receipts (
  receipt_id      bigserial PRIMARY KEY,
  allocation_id   uuid NOT NULL,
  commit_sha      text NOT NULL,
  admitted_by     text NOT NULL CHECK (admitted_by <> ''),
  evidence_ref    text NOT NULL CHECK (evidence_ref <> ''),
  admitted_at     timestamptz NOT NULL DEFAULT now(),
  revoked_at      timestamptz,
  revoked_reason  text,
  FOREIGN KEY (allocation_id, commit_sha)
    REFERENCES harness_shared.plan_work_private_heads (allocation_id, commit_sha) ON DELETE RESTRICT,
  CONSTRAINT plan_work_admission_receipts_revocation_ck
    CHECK ((revoked_at IS NULL) = (revoked_reason IS NULL))
);

COMMENT ON TABLE harness_shared.plan_work_admission_receipts IS
  'Admission receipts for plan-work private heads (P-001 of isolated-revision-evaluation-and-plan-admission-2026-11-28). A live (unrevoked) receipt for the exact commit is the only thing that lets a private head enter staging. Never deleted; revocation is final.';

-- FORWARD-COMPAT: this partial unique index is created on a brand-new table that no deployed release reads or writes, so the currently-deployed operator cannot violate it.
CREATE UNIQUE INDEX IF NOT EXISTS plan_work_admission_receipts_live_uniq
  ON harness_shared.plan_work_admission_receipts (allocation_id, commit_sha)
  WHERE revoked_at IS NULL;

CREATE OR REPLACE FUNCTION harness_shared.plan_work_admission_receipts_guard()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'plan_work_admission_receipts row % is never deleted; revoke it instead', OLD.receipt_id
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.receipt_id IS DISTINCT FROM OLD.receipt_id
     OR NEW.allocation_id IS DISTINCT FROM OLD.allocation_id
     OR NEW.commit_sha IS DISTINCT FROM OLD.commit_sha
     OR NEW.admitted_by IS DISTINCT FROM OLD.admitted_by
     OR NEW.evidence_ref IS DISTINCT FROM OLD.evidence_ref
     OR NEW.admitted_at IS DISTINCT FROM OLD.admitted_at THEN
    RAISE EXCEPTION 'plan_work_admission_receipts row % identity columns are immutable', OLD.receipt_id
      USING ERRCODE = 'check_violation';
  END IF;
  IF OLD.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'plan_work_admission_receipts row % is revoked and final', OLD.receipt_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS plan_work_admission_receipts_guard_trg ON harness_shared.plan_work_admission_receipts;
CREATE TRIGGER plan_work_admission_receipts_guard_trg
  BEFORE UPDATE OR DELETE ON harness_shared.plan_work_admission_receipts
  FOR EACH ROW EXECUTE FUNCTION harness_shared.plan_work_admission_receipts_guard();
