-- 1678-plan-work-head-admission-queue.sql
--
-- isolated-revision-evaluation-and-plan-admission-2026-11-28 P-007 (AUTO-BAR-R-7-P-007,
-- ADMIT-COMPARABLE-HEAD). The bridged integrator admits plan-work private heads into shared
-- staging through a fair queue. Code: packages/operator-core/lib/plan-isolation/head-admission-queue.ts.
--
-- Reuse: a submission names an acknowledged private head (plan_work_private_heads, migration 1667)
-- and its publication writes the existing per-commit admission receipt
-- (plan_work_admission_receipts). Receipts hold one live row per head and no queue state, so the
-- queue state lives here: one row per submission (the head's admission record), one row per
-- integrator page opportunity (the pass trace), and one row per staging target (configuration,
-- round-robin clock, staging-writer lease).

CREATE TABLE IF NOT EXISTS harness_shared.plan_work_head_queues (
  queue_key               text PRIMARY KEY,
  -- Integrator configuration. The application refuses out-of-range values at configuration time;
  -- these checks are the database backstop.
  page_size               integer NOT NULL CHECK (page_size >= 1),
  failed_page_alarm_bound integer NOT NULL CHECK (failed_page_alarm_bound BETWEEN 1 AND 10),
  deferral_pass_limit     integer NOT NULL CHECK (deferral_pass_limit >= 1),
  check_timeout_ms        integer NOT NULL CHECK (check_timeout_ms > 0),
  -- Round-robin clock: a submission considered by a successful page moves to the back.
  priority_clock          bigint  NOT NULL DEFAULT 0,
  -- Staging-writer lease. Released when its holder finishes, or at the declared check timeout.
  writer_holder           text,
  writer_until            timestamptz,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now()
);

COMMENT ON TABLE harness_shared.plan_work_head_queues IS
  'P-007 plan-head admission queue per staging target: integrator configuration, round-robin clock and staging-writer lease.';

CREATE TABLE IF NOT EXISTS harness_shared.plan_work_head_submissions (
  -- Arrival order. A pass freezes its watermark as the highest submission_id it may consider.
  submission_id           bigserial PRIMARY KEY,
  queue_key               text NOT NULL
                            REFERENCES harness_shared.plan_work_head_queues (queue_key) ON DELETE RESTRICT,
  allocation_id           uuid NOT NULL,
  commit_sha              text NOT NULL CHECK (commit_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  -- The private head this head builds on, when it is itself a plan head (child-before-parent).
  parent_commit_sha       text CHECK (parent_commit_sha IS NULL OR parent_commit_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  queue_priority          bigint NOT NULL,
  -- Declared input closure: input class -> { path -> digest }. All seven classes are required.
  input_closure           jsonb NOT NULL CHECK (jsonb_typeof(input_closure) = 'object'),
  -- Last measured arm: { declared: {path: digest|null}, read: {path: digest|null}, target: sha }.
  measured_inputs         jsonb,
  disposition             text NOT NULL DEFAULT 'eligible'
                            CHECK (disposition IN ('eligible', 'pending-checks', 'held', 'deferred',
                                                   'admitted', 'published', 'not-admitted')),
  disposition_reason      text,
  -- For a terminal disposition: the bound it reached (for example the deferral pass limit).
  disposition_bound       jsonb,
  -- Re-measurements triggered for this submission (an input-preserving advance must add none).
  regrade_count           integer NOT NULL DEFAULT 0 CHECK (regrade_count >= 0),
  -- Material invalidations of THIS submission. The second one defers it.
  material_invalidations  integer NOT NULL DEFAULT 0 CHECK (material_invalidations >= 0),
  deferred_at             timestamptz,
  deferred_passes         integer NOT NULL DEFAULT 0 CHECK (deferred_passes >= 0),
  -- Consecutive failed page opportunities that considered this submission, and the alarm.
  failed_page_streak      integer NOT NULL DEFAULT 0 CHECK (failed_page_streak >= 0),
  alarm_bound             integer CHECK (alarm_bound IS NULL OR alarm_bound BETWEEN 1 AND 10),
  alarm_raised_at         timestamptz,
  -- Affected checks routed outside the integrator tick: { pending: [..], startedAt, deadlineAt }.
  check_state             jsonb,
  -- The gate decision, written before the fenced publication so a crash can be recovered.
  approved_commit         text,
  approved_target_sha     text,
  approved_at             timestamptz,
  -- Exactly one publication per submission: the key is unique, and the receipt is written once.
  publication_key         text UNIQUE,
  published_target_sha    text,
  published_at            timestamptz,
  receipt_id              bigint REFERENCES harness_shared.plan_work_admission_receipts (receipt_id) ON DELETE RESTRICT,
  submitted_at            timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (allocation_id, commit_sha)
    REFERENCES harness_shared.plan_work_private_heads (allocation_id, commit_sha) ON DELETE RESTRICT,
  UNIQUE (queue_key, allocation_id, commit_sha),
  CHECK (disposition <> 'published' OR (published_at IS NOT NULL AND publication_key IS NOT NULL)),
  CHECK (approved_commit IS NULL OR approved_commit = commit_sha)
);

CREATE INDEX IF NOT EXISTS plan_work_head_submissions_queue_idx
  ON harness_shared.plan_work_head_submissions (queue_key, disposition, queue_priority, submission_id);

COMMENT ON TABLE harness_shared.plan_work_head_submissions IS
  'P-007 admission record per submitted plan head: declared input closure, disposition, invalidations, deferral, failed-page alarm and the single publication.';

CREATE TABLE IF NOT EXISTS harness_shared.plan_work_head_queue_passes (
  pass_id                 bigserial PRIMARY KEY,
  queue_key               text NOT NULL
                            REFERENCES harness_shared.plan_work_head_queues (queue_key) ON DELETE RESTRICT,
  -- Highest submission_id this pass could consider (frozen at its start).
  watermark               bigint NOT NULL,
  page_size               integer NOT NULL CHECK (page_size >= 1),
  ok                      boolean NOT NULL,
  considered              bigint[] NOT NULL DEFAULT '{}',
  failure                 text,
  started_at              timestamptz NOT NULL DEFAULT now(),
  finished_at             timestamptz
);

CREATE INDEX IF NOT EXISTS plan_work_head_queue_passes_queue_idx
  ON harness_shared.plan_work_head_queue_passes (queue_key, pass_id);

COMMENT ON TABLE harness_shared.plan_work_head_queue_passes IS
  'P-007 integrator page-opportunity trace: watermark, page size, success and the submissions each page considered.';
