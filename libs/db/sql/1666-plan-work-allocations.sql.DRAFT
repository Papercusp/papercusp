-- isolated-revision-evaluation-and-plan-admission-2026-11-28 P-001 (plan-work isolation).
--
-- A plan's work runs against private resources: a private branch with its own bare origin
-- (plus one per submodule), its own database, cache namespace, queue and test origin, a
-- private working copy and a private state directory. A standalone run gets the same set.
-- Three tables record what was allocated and who is bound to it.
--
-- 1. plan_work_allocations: at most one live allocation per identity. An interrupted
--    allocation retries with INSERT ... ON CONFLICT against the live-identity index and gets
--    the SAME row back, so a worker restart never provisions a second set of resources for
--    the same plan. Every resource name is unique across all allocations, live or released,
--    so two plans can never share a branch, database, cache, queue, working copy or state
--    directory, and a released name is never handed to a later plan. Once a row is ready its
--    binding columns are immutable; the only later change is release.
-- 2. plan_work_bindings: maps a work item, launch, delegation, resume or background job to
--    its allocation. Rows are insert-only and may only point at a ready allocation, copying
--    its binding digest. A worker resolves its binding before any write; a missing row
--    means no write.
-- 3. plan_allocation_processes: the process sentinel. A service is addressed by allocation
--    and service identity, plus the task-ledger id and generation of its current run,
--    never by a bare pid. A restart moves the row to a new task id and generation.

CREATE TABLE IF NOT EXISTS harness_shared.plan_work_allocations (
  allocation_id     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id      text NOT NULL CHECK (workspace_id <> ''),
  harness_slug      text NOT NULL CHECK (harness_slug <> ''),
  subject_kind      text NOT NULL CHECK (subject_kind IN ('plan', 'standalone')),
  plan_slug         text,
  identity_key      text NOT NULL CHECK (identity_key <> ''),
  state             text NOT NULL DEFAULT 'allocating'
                      CHECK (state IN ('allocating', 'ready', 'released')),
  private_branch    text UNIQUE,
  private_origin    text UNIQUE,
  submodule_origins jsonb NOT NULL DEFAULT '{}'::jsonb
                      CHECK (jsonb_typeof(submodule_origins) = 'object'),
  database_name     text UNIQUE,
  cache_namespace   text UNIQUE,
  queue_name        text UNIQUE,
  test_origin       text UNIQUE,
  workspace_dir     text UNIQUE,
  private_state_dir text UNIQUE,
  binding_digest    text CHECK (binding_digest ~ '^[0-9a-f]{64}$'),
  created_at        timestamptz NOT NULL DEFAULT now(),
  ready_at          timestamptz,
  released_at       timestamptz,
  CONSTRAINT plan_work_allocations_plan_slug_ck
    CHECK ((subject_kind = 'plan') = (plan_slug IS NOT NULL AND plan_slug <> '')),
  CONSTRAINT plan_work_allocations_digest_ck
    CHECK ((ready_at IS NULL) = (binding_digest IS NULL)),
  CONSTRAINT plan_work_allocations_ready_ck
    CHECK (state <> 'ready' OR (
      ready_at IS NOT NULL AND private_branch IS NOT NULL AND private_origin IS NOT NULL
      AND database_name IS NOT NULL AND cache_namespace IS NOT NULL AND queue_name IS NOT NULL
      AND test_origin IS NOT NULL AND workspace_dir IS NOT NULL AND private_state_dir IS NOT NULL)),
  CONSTRAINT plan_work_allocations_released_ck
    CHECK ((state = 'released') = (released_at IS NOT NULL))
);

COMMENT ON TABLE harness_shared.plan_work_allocations IS
  'Private resources provisioned for one plan or standalone run (P-001 of isolated-revision-evaluation-and-plan-admission-2026-11-28). One live row per (workspace_id, identity_key); binding columns are immutable once ready; rows are released, never deleted.';

-- FORWARD-COMPAT: plan_work_allocations is created by this migration, so neither the deployed :3070 release nor the current staging build reads or writes it and this partial unique index cannot reject any live writer.
CREATE UNIQUE INDEX IF NOT EXISTS plan_work_allocations_live_identity_uq
  ON harness_shared.plan_work_allocations (workspace_id, identity_key)
  WHERE released_at IS NULL;

CREATE INDEX IF NOT EXISTS plan_work_allocations_plan_idx
  ON harness_shared.plan_work_allocations (workspace_id, harness_slug, plan_slug);

CREATE OR REPLACE FUNCTION harness_shared.plan_work_allocation_guard() RETURNS trigger
LANGUAGE plpgsql AS $fn$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'plan_work_allocations row % is never deleted; release it instead', OLD.allocation_id
      USING ERRCODE = 'restrict_violation';
  END IF;

  IF NEW.allocation_id IS DISTINCT FROM OLD.allocation_id
     OR NEW.workspace_id IS DISTINCT FROM OLD.workspace_id
     OR NEW.harness_slug IS DISTINCT FROM OLD.harness_slug
     OR NEW.subject_kind IS DISTINCT FROM OLD.subject_kind
     OR NEW.plan_slug IS DISTINCT FROM OLD.plan_slug
     OR NEW.identity_key IS DISTINCT FROM OLD.identity_key
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'plan_work_allocations row % identity columns are immutable', OLD.allocation_id
      USING ERRCODE = 'restrict_violation';
  END IF;

  IF OLD.state = 'released' THEN
    IF NEW IS DISTINCT FROM OLD THEN
      RAISE EXCEPTION 'plan_work_allocations row % is released and final', OLD.allocation_id
        USING ERRCODE = 'restrict_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.state = 'ready' THEN
    IF NEW.state = 'allocating' THEN
      RAISE EXCEPTION 'plan_work_allocations row % cannot return from ready to allocating', OLD.allocation_id
        USING ERRCODE = 'restrict_violation';
    END IF;
    IF NEW.private_branch IS DISTINCT FROM OLD.private_branch
       OR NEW.private_origin IS DISTINCT FROM OLD.private_origin
       OR NEW.submodule_origins IS DISTINCT FROM OLD.submodule_origins
       OR NEW.database_name IS DISTINCT FROM OLD.database_name
       OR NEW.cache_namespace IS DISTINCT FROM OLD.cache_namespace
       OR NEW.queue_name IS DISTINCT FROM OLD.queue_name
       OR NEW.test_origin IS DISTINCT FROM OLD.test_origin
       OR NEW.workspace_dir IS DISTINCT FROM OLD.workspace_dir
       OR NEW.private_state_dir IS DISTINCT FROM OLD.private_state_dir
       OR NEW.binding_digest IS DISTINCT FROM OLD.binding_digest
       OR NEW.ready_at IS DISTINCT FROM OLD.ready_at THEN
      RAISE EXCEPTION 'plan_work_allocations row % binding is immutable once ready', OLD.allocation_id
        USING ERRCODE = 'restrict_violation';
    END IF;
  END IF;

  RETURN NEW;
END
$fn$;

DROP TRIGGER IF EXISTS plan_work_allocation_guard_trg ON harness_shared.plan_work_allocations;
CREATE TRIGGER plan_work_allocation_guard_trg
  BEFORE UPDATE OR DELETE ON harness_shared.plan_work_allocations
  FOR EACH ROW EXECUTE FUNCTION harness_shared.plan_work_allocation_guard();

CREATE TABLE IF NOT EXISTS harness_shared.plan_work_bindings (
  workspace_id   text NOT NULL CHECK (workspace_id <> ''),
  subject_kind   text NOT NULL
                   CHECK (subject_kind IN ('work_item', 'launch', 'delegation', 'resume', 'background_job')),
  subject_ref    text NOT NULL CHECK (subject_ref <> ''),
  allocation_id  uuid NOT NULL
                   REFERENCES harness_shared.plan_work_allocations (allocation_id) ON DELETE RESTRICT,
  binding_digest text NOT NULL CHECK (binding_digest ~ '^[0-9a-f]{64}$'),
  bound_by       text NOT NULL CHECK (bound_by <> ''),
  bound_at       timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, subject_kind, subject_ref)
);

COMMENT ON TABLE harness_shared.plan_work_bindings IS
  'Immutable map from a work item, launch, delegation, resume or background job to its plan-work allocation. Insert-only; a subject with no row has no binding and must not write.';

CREATE INDEX IF NOT EXISTS plan_work_bindings_allocation_idx
  ON harness_shared.plan_work_bindings (allocation_id);

CREATE OR REPLACE FUNCTION harness_shared.plan_work_binding_guard() RETURNS trigger
LANGUAGE plpgsql AS $fn$
DECLARE
  alloc harness_shared.plan_work_allocations%ROWTYPE;
BEGIN
  IF TG_OP <> 'INSERT' THEN
    RAISE EXCEPTION 'plan_work_bindings rows are immutable (% refused)', TG_OP
      USING ERRCODE = 'restrict_violation';
  END IF;

  SELECT * INTO alloc FROM harness_shared.plan_work_allocations
   WHERE allocation_id = NEW.allocation_id;
  IF NOT FOUND OR alloc.state <> 'ready' THEN
    RAISE EXCEPTION 'plan_work_bindings: allocation % is not ready', NEW.allocation_id
      USING ERRCODE = 'check_violation';
  END IF;
  IF alloc.workspace_id <> NEW.workspace_id THEN
    RAISE EXCEPTION 'plan_work_bindings: allocation % belongs to workspace %, not %',
      NEW.allocation_id, alloc.workspace_id, NEW.workspace_id
      USING ERRCODE = 'check_violation';
  END IF;
  IF alloc.binding_digest <> NEW.binding_digest THEN
    RAISE EXCEPTION 'plan_work_bindings: digest does not match allocation %', NEW.allocation_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$fn$;

DROP TRIGGER IF EXISTS plan_work_binding_guard_trg ON harness_shared.plan_work_bindings;
CREATE TRIGGER plan_work_binding_guard_trg
  BEFORE INSERT OR UPDATE OR DELETE ON harness_shared.plan_work_bindings
  FOR EACH ROW EXECUTE FUNCTION harness_shared.plan_work_binding_guard();

CREATE TABLE IF NOT EXISTS harness_shared.plan_allocation_processes (
  allocation_id    uuid NOT NULL
                     REFERENCES harness_shared.plan_work_allocations (allocation_id) ON DELETE RESTRICT,
  service_identity text NOT NULL CHECK (service_identity <> ''),
  task_id          text NOT NULL UNIQUE CHECK (task_id <> ''),
  generation       integer NOT NULL DEFAULT 1 CHECK (generation >= 1),
  started_at       timestamptz NOT NULL DEFAULT now(),
  stopped_at       timestamptz,
  PRIMARY KEY (allocation_id, service_identity)
);

COMMENT ON TABLE harness_shared.plan_allocation_processes IS
  'Process sentinel for plan-work services: a service is addressed by (allocation_id, service_identity) plus its current task-ledger id and generation, never by a bare pid.';
