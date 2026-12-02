-- 1673 — immutable plan approval revisions and the run fields that bind to them
-- (plan isolated-revision-evaluation-and-plan-admission-2026-11-28, P-004 / R-4).
--
-- Approval records a plan's decision rule once, in a revision that is never edited.
-- A changed rule is a NEW revision that supersedes the old one; the old revision and
-- the Discovery result it cites stay readable. Every plan-bound candidate run carries
-- a NOT NULL reference to the approval revision it ran under.
--
--   plan_approval_revisions        one row per approval revision (insert-only)
--   experiment_run_measurements    one measured value per (run, metric) (insert-only)
--   experiment_run_manifests       + plan binding, approval ref, run role, A/A set and
--                                    the four measurement fingerprints
--   plan_work_private_heads        + the tree and parent of each commit the private ref held
--
-- Why extend instead of add: the run ledger (1672) already holds every run with its
-- pinned refs, and plan_work_private_heads (1667) already is the private ref history.
-- The new manifest and head columns are nullable so rows recorded before this
-- migration stay valid.
--
-- Two revision stages. An 'aa-preregistration' revision names the A/A variation
-- statistic and the number of A/A repeats BEFORE any A/A run exists; A/A runs then
-- reference it. An 'approval' revision cites those A/A sets, the measured variation
-- and an uncertainty bound at least that large. Candidate runs may only run under an
-- 'approval' revision (enforced by the writer, plan-isolation/approval-revisions.ts).
--
-- Ordering is structural, not by clock (R-4 rev 7): a candidate run row references its
-- approval revision through a foreign key, and the run-start writer first reads that
-- revision under READ COMMITTED. A revision whose transaction is still open is not
-- visible, so the run is refused instead of waiting on it.

CREATE TABLE IF NOT EXISTS harness_shared.plan_approval_revisions (
  approval_id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id           text NOT NULL CHECK (workspace_id <> ''),
  harness_slug           text NOT NULL CHECK (harness_slug <> ''),
  plan_slug              text NOT NULL CHECK (plan_slug <> ''),
  revision_no            integer NOT NULL CHECK (revision_no >= 1),
  supersedes             uuid REFERENCES harness_shared.plan_approval_revisions (approval_id),
  stage                  text NOT NULL CHECK (stage IN ('aa-preregistration', 'approval')),
  discovery_ref          text NOT NULL CHECK (discovery_ref <> ''),
  baseline_run_id        text NOT NULL CHECK (baseline_run_id <> ''),
  baseline_value         numeric NOT NULL,
  -- the decision rule: every field is required (R-4 case 22)
  outcome                text NOT NULL CHECK (outcome <> ''),
  outcome_target         numeric NOT NULL,
  direction              text NOT NULL CHECK (direction IN ('increase', 'decrease')),
  min_gain               numeric NOT NULL CHECK (min_gain >= 0),
  guardrails             jsonb NOT NULL CHECK (jsonb_typeof(guardrails) = 'array'),
  uncertainty_rule       jsonb NOT NULL CHECK (jsonb_typeof(uncertainty_rule) = 'object'),
  workload               text NOT NULL CHECK (workload <> ''),
  units                  text NOT NULL CHECK (units <> ''),
  repetitions            integer NOT NULL CHECK (repetitions >= 1),
  -- A/A variation: the statistic and repeat count are preregistered before the A/A runs
  aa_statistic           text NOT NULL CHECK (aa_statistic IN ('range', 'stddev')),
  aa_repeats             integer NOT NULL CHECK (aa_repeats >= 1),
  aa_set_ids             text[] NOT NULL DEFAULT '{}',
  aa_run_ids             text[] NOT NULL DEFAULT '{}',
  aa_variation           numeric,
  uncertainty_bound      numeric,
  -- the candidate head this revision was approved against, and what it was exposed to
  candidate_commit_sha   text NOT NULL CHECK (candidate_commit_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  candidate_tree         text NOT NULL CHECK (candidate_tree ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  candidate_subject_fp   text NOT NULL CHECK (candidate_subject_fp ~ '^[0-9a-f]{64}$'),
  prior_exposure_run_ids text[] NOT NULL DEFAULT '{}',
  author_id              text NOT NULL CHECK (author_id <> ''),
  approver_id            text NOT NULL CHECK (approver_id <> ''),
  content_digest         text NOT NULL CHECK (content_digest ~ '^[0-9a-f]{64}$'),
  recorded_at            timestamptz NOT NULL DEFAULT now(),
  UNIQUE (workspace_id, harness_slug, plan_slug, revision_no),
  CHECK ((revision_no = 1) = (supersedes IS NULL)),
  CHECK (approver_id <> author_id),
  CHECK (stage <> 'aa-preregistration' OR (
    cardinality(aa_set_ids) = 0 AND cardinality(aa_run_ids) = 0
    AND aa_variation IS NULL AND uncertainty_bound IS NULL)),
  CHECK (stage <> 'approval' OR (
    cardinality(aa_set_ids) >= 1 AND cardinality(aa_run_ids) >= 3
    AND aa_variation IS NOT NULL AND uncertainty_bound IS NOT NULL
    AND uncertainty_bound >= aa_variation)),
  FOREIGN KEY (workspace_id, baseline_run_id)
    REFERENCES harness_shared.experiment_run_manifests (workspace_id, run_id)
);

CREATE INDEX IF NOT EXISTS plan_approval_revisions_plan_idx
  ON harness_shared.plan_approval_revisions (workspace_id, harness_slug, plan_slug, revision_no DESC);

COMMENT ON TABLE harness_shared.plan_approval_revisions IS
  'P-004/R-4: one immutable row per plan approval revision. A changed decision rule is a new row with revision_no + 1 that supersedes the prior one; the prior row and its discovery_ref stay readable. Stage aa-preregistration names the A/A statistic before the A/A runs; stage approval cites the A/A sets and may be run under. UPDATE and DELETE are refused for every role.';

-- the approval table is insert-only, using the 1672 append-only guard function
DROP TRIGGER IF EXISTS plan_approval_revisions_append_only ON harness_shared.plan_approval_revisions;
CREATE TRIGGER plan_approval_revisions_append_only
  BEFORE UPDATE OR DELETE ON harness_shared.plan_approval_revisions
  FOR EACH ROW EXECUTE FUNCTION harness_shared.experiment_ledger_append_only();

-- a revision supersedes exactly the previous revision of the same plan
CREATE OR REPLACE FUNCTION harness_shared.plan_approval_revisions_chain()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  prior record;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(
    'plan-approval:' || NEW.workspace_id || ':' || NEW.harness_slug || ':' || NEW.plan_slug, 0));
  IF NEW.supersedes IS NULL THEN
    RETURN NEW;
  END IF;
  SELECT workspace_id, harness_slug, plan_slug, revision_no INTO prior
    FROM harness_shared.plan_approval_revisions WHERE approval_id = NEW.supersedes;
  IF prior.workspace_id IS DISTINCT FROM NEW.workspace_id
     OR prior.harness_slug IS DISTINCT FROM NEW.harness_slug
     OR prior.plan_slug IS DISTINCT FROM NEW.plan_slug
     OR prior.revision_no IS DISTINCT FROM NEW.revision_no - 1 THEN
    RAISE EXCEPTION 'plan approval revision % must supersede revision % of the same plan',
      NEW.revision_no, NEW.revision_no - 1
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS plan_approval_revisions_chain ON harness_shared.plan_approval_revisions;
CREATE TRIGGER plan_approval_revisions_chain
  BEFORE INSERT ON harness_shared.plan_approval_revisions
  FOR EACH ROW EXECUTE FUNCTION harness_shared.plan_approval_revisions_chain();

-- ── run manifests: plan binding, approval reference, role and fingerprints ──────

ALTER TABLE harness_shared.experiment_run_manifests
  ADD COLUMN IF NOT EXISTS plan_allocation_id uuid
    REFERENCES harness_shared.plan_work_allocations (allocation_id),
  ADD COLUMN IF NOT EXISTS approval_id uuid
    REFERENCES harness_shared.plan_approval_revisions (approval_id),
  ADD COLUMN IF NOT EXISTS run_role text
    CHECK (run_role IN ('baseline', 'candidate', 'aa', 'standalone', 'experiment')),
  ADD COLUMN IF NOT EXISTS aa_set_id text,
  ADD COLUMN IF NOT EXISTS subject_fp text CHECK (subject_fp ~ '^[0-9a-f]{64}$'),
  ADD COLUMN IF NOT EXISTS fixture_fp text CHECK (fixture_fp ~ '^[0-9a-f]{64}$'),
  ADD COLUMN IF NOT EXISTS method_fp text CHECK (method_fp ~ '^[0-9a-f]{64}$'),
  ADD COLUMN IF NOT EXISTS runtime_fp text CHECK (runtime_fp ~ '^[0-9a-f]{64}$'),
  ADD COLUMN IF NOT EXISTS subject_tree text CHECK (subject_tree ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  ADD COLUMN IF NOT EXISTS commit_sha text CHECK (commit_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  ADD COLUMN IF NOT EXISTS dirty boolean,
  ADD COLUMN IF NOT EXISTS isolated boolean;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'experiment_run_manifests_candidate_approval_ck') THEN
    -- a plan-bound candidate run cannot exist without a committed approval revision
    ALTER TABLE harness_shared.experiment_run_manifests
      ADD CONSTRAINT experiment_run_manifests_candidate_approval_ck
      CHECK (run_role IS DISTINCT FROM 'candidate' OR (approval_id IS NOT NULL AND plan_allocation_id IS NOT NULL));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'experiment_run_manifests_standalone_plan_free_ck') THEN
    -- R-6 standalone runs stay plan-free
    ALTER TABLE harness_shared.experiment_run_manifests
      ADD CONSTRAINT experiment_run_manifests_standalone_plan_free_ck
      CHECK (run_role IS DISTINCT FROM 'standalone' OR plan_allocation_id IS NULL);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'experiment_run_manifests_aa_set_ck') THEN
    -- an A/A run belongs to exactly one A/A set; no other run does
    ALTER TABLE harness_shared.experiment_run_manifests
      ADD CONSTRAINT experiment_run_manifests_aa_set_ck
      CHECK (run_role IS NULL OR ((run_role = 'aa') = (aa_set_id IS NOT NULL)));
  END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS experiment_run_manifests_subject_fp_idx
  ON harness_shared.experiment_run_manifests (workspace_id, subject_fp) WHERE subject_fp IS NOT NULL;
CREATE INDEX IF NOT EXISTS experiment_run_manifests_commit_idx
  ON harness_shared.experiment_run_manifests (workspace_id, commit_sha) WHERE commit_sha IS NOT NULL;
CREATE INDEX IF NOT EXISTS experiment_run_manifests_tree_idx
  ON harness_shared.experiment_run_manifests (workspace_id, subject_tree) WHERE subject_tree IS NOT NULL;
CREATE INDEX IF NOT EXISTS experiment_run_manifests_allocation_idx
  ON harness_shared.experiment_run_manifests (plan_allocation_id) WHERE plan_allocation_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS experiment_run_manifests_approval_idx
  ON harness_shared.experiment_run_manifests (approval_id) WHERE approval_id IS NOT NULL;

COMMENT ON COLUMN harness_shared.experiment_run_manifests.approval_id IS
  'P-004/R-4: the committed approval revision a plan-bound candidate run ran under (NOT NULL for run_role candidate, experiment_run_manifests_candidate_approval_ck); for an A/A run, the preregistration revision that named its statistic.';

-- ── measured values: one number per (run, metric) ───────────────────────────────

CREATE TABLE IF NOT EXISTS harness_shared.experiment_run_measurements (
  workspace_id  text NOT NULL,
  run_id        text NOT NULL,
  metric        text NOT NULL CHECK (metric <> ''),
  value         numeric NOT NULL,
  recorded_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, run_id, metric),
  FOREIGN KEY (workspace_id, run_id)
    REFERENCES harness_shared.experiment_run_manifests (workspace_id, run_id)
);

COMMENT ON TABLE harness_shared.experiment_run_measurements IS
  'P-004/R-4: the measured value of one metric for one run. Approval reads the baseline and A/A values here, and candidate qualification reads candidate values here. Append-only.';

DROP TRIGGER IF EXISTS experiment_ledger_append_only ON harness_shared.experiment_run_measurements;
CREATE TRIGGER experiment_ledger_append_only
  BEFORE UPDATE OR DELETE ON harness_shared.experiment_run_measurements
  FOR EACH ROW EXECUTE FUNCTION harness_shared.experiment_ledger_append_only();

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'harness_app') THEN
    REVOKE UPDATE, DELETE, TRUNCATE ON harness_shared.plan_approval_revisions FROM harness_app;
    REVOKE UPDATE, DELETE, TRUNCATE ON harness_shared.experiment_run_measurements FROM harness_app;
  END IF;
END;
$$;

-- ── private ref history: the tree and parent each acknowledged commit held ──────

-- Every commit the private ref has pointed at has a row here, so the ancestors of a
-- candidate head on the private branch and any commit later squashed or rebased away
-- are all read from this one history.
ALTER TABLE harness_shared.plan_work_private_heads
  ADD COLUMN IF NOT EXISTS tree_hash text CHECK (tree_hash ~ '^[0-9a-f]{40}([0-9a-f]{24})?$');

COMMENT ON COLUMN harness_shared.plan_work_private_heads.tree_hash IS
  'P-004/R-4: the git tree of this commit, recorded at acknowledgement, so a commit later squashed or rebased away still has a known tree for prior-exposure checks.';
