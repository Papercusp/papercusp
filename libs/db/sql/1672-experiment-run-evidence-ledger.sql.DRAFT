-- 1672 — append-only evidence ledger for code-revision experiment runs
-- (plan isolated-revision-evaluation-and-plan-admission-2026-11-28, P-003 / R-3).
--
-- Every official experiment result must resolve to its exact build, runtime, method,
-- cases, repeats and immutable result rows. An incomplete run must list what it is
-- missing. These tables hold that evidence, one row per case slot:
--
--   experiment_reference_objects  the build/runtime/method objects a run pins, by digest
--   experiment_run_manifests      one row per run: subject, pinned refs, manifest hash
--   experiment_manifest_cases     one row per (arm, case, repeat) slot, with a stable ordinal
--   experiment_case_attempts      one row per attempt; an attempt belongs to exactly one slot
--   experiment_case_results       one immutable row per attempt (result_id is the result ID)
--   experiment_run_finalizations  one row per finalization generation, with the omissions
--
-- Why not extend an existing table: harness_shared.test_runs is the shared ledger for
-- every test and check, so it cannot be made append-only. harness_shared.experiment_runs
-- (287) holds one summary row per run and has no per-case rows. The comparison contract
-- (1669) stays where it is; a manifest names its battery_id.
--
-- Row-level security follows the sibling tables (test_runs, experiment_comparison_contracts):
-- none. Access is scoped by workspace_id in the reader (check-results-ledger.ts).
--
-- Protection: the manifest, case, attempt, result and finalization rows are append-only.
-- Triggers refuse UPDATE and DELETE for every role, and harness_app holds no UPDATE,
-- DELETE or TRUNCATE privilege on them (TRUNCATE skips row triggers). Result inserts are
-- refused into a finalized generation, into a slot other than the attempt's own, and when
-- a pinned reference is missing or its content digest has changed since the run started.

CREATE OR REPLACE FUNCTION harness_shared.experiment_identity_limit()
RETURNS integer
LANGUAGE sql
IMMUTABLE
AS $$ SELECT 512 $$;

COMMENT ON FUNCTION harness_shared.experiment_identity_limit() IS
  'P-003/R-3: the largest allowed octet length of an experiment identity (run, arm, case, attempt, reference). Larger identities are rejected intact, never truncated.';

CREATE TABLE IF NOT EXISTS harness_shared.experiment_reference_objects (
  workspace_id    text NOT NULL,
  kind            text NOT NULL CHECK (kind IN ('build', 'runtime', 'method')),
  ref             text NOT NULL CHECK (octet_length(ref) <= harness_shared.experiment_identity_limit()),
  content_digest  text NOT NULL CHECK (content_digest ~ '^[0-9a-f]{64}$'),
  recorded_at     timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, kind, ref)
);

COMMENT ON TABLE harness_shared.experiment_reference_objects IS
  'P-003/R-3: the build, runtime and method objects experiment runs pin. A result is refused when a pinned ref is missing here or its content_digest differs from the digest pinned at run start.';

CREATE TABLE IF NOT EXISTS harness_shared.experiment_run_manifests (
  workspace_id      text NOT NULL,
  run_id            text NOT NULL CHECK (octet_length(run_id) <= harness_shared.experiment_identity_limit()),
  battery_id        text NOT NULL,
  subject_ref       text NOT NULL,
  manifest_hash     text NOT NULL CHECK (manifest_hash ~ '^[0-9a-f]{64}$'),
  refs              jsonb NOT NULL CHECK (jsonb_typeof(refs) = 'array'),
  declared_repeats  integer NOT NULL CHECK (declared_repeats >= 1),
  page_size         integer NOT NULL CHECK (page_size BETWEEN 1 AND 10000),
  started_at        timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, run_id)
);

CREATE INDEX IF NOT EXISTS experiment_run_manifests_subject_idx
  ON harness_shared.experiment_run_manifests (workspace_id, subject_ref, started_at DESC);

COMMENT ON TABLE harness_shared.experiment_run_manifests IS
  'P-003/R-3: one row per experiment run. refs = [{kind, ref, digest}] pinned at run start; manifest_hash covers refs and every case slot and is pinned at run start. Append-only.';

CREATE TABLE IF NOT EXISTS harness_shared.experiment_manifest_cases (
  workspace_id  text NOT NULL,
  run_id        text NOT NULL,
  arm_id        text NOT NULL CHECK (octet_length(arm_id) <= harness_shared.experiment_identity_limit()),
  case_id       text NOT NULL CHECK (octet_length(case_id) <= harness_shared.experiment_identity_limit()),
  repeat_index  integer NOT NULL CHECK (repeat_index >= 0),
  case_ordinal  integer NOT NULL CHECK (case_ordinal >= 0),
  PRIMARY KEY (workspace_id, run_id, arm_id, case_id, repeat_index),
  UNIQUE (workspace_id, run_id, case_ordinal),
  FOREIGN KEY (workspace_id, run_id)
    REFERENCES harness_shared.experiment_run_manifests (workspace_id, run_id)
);

COMMENT ON TABLE harness_shared.experiment_manifest_cases IS
  'P-003/R-3: one row per (arm, case, repeat) slot of a run manifest. case_ordinal is the stable paging order. Append-only.';

CREATE TABLE IF NOT EXISTS harness_shared.experiment_case_attempts (
  workspace_id  text NOT NULL,
  run_id        text NOT NULL,
  attempt_id    text NOT NULL CHECK (octet_length(attempt_id) <= harness_shared.experiment_identity_limit()),
  arm_id        text NOT NULL,
  case_id       text NOT NULL,
  repeat_index  integer NOT NULL,
  generation    integer NOT NULL,
  recorded_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, run_id, attempt_id),
  FOREIGN KEY (workspace_id, run_id, arm_id, case_id, repeat_index)
    REFERENCES harness_shared.experiment_manifest_cases (workspace_id, run_id, arm_id, case_id, repeat_index)
);

COMMENT ON TABLE harness_shared.experiment_case_attempts IS
  'P-003/R-3: one row per attempt. generation is the open (not yet finalized) generation when the attempt was recorded; it is set by trigger. Append-only.';

CREATE TABLE IF NOT EXISTS harness_shared.experiment_case_results (
  result_id          bigserial PRIMARY KEY,
  workspace_id       text NOT NULL,
  run_id             text NOT NULL,
  attempt_id         text NOT NULL,
  arm_id             text NOT NULL,
  case_id            text NOT NULL,
  repeat_index       integer NOT NULL,
  generation         integer NOT NULL,
  outcome            text NOT NULL CHECK (outcome IN ('pass', 'fail', 'error', 'skip')),
  input_fingerprint  text NOT NULL CHECK (input_fingerprint ~ '^[0-9a-f]{64}$'),
  output_ref         text,
  observed_refs      jsonb NOT NULL DEFAULT '[]'::jsonb,
  recorded_at        timestamptz NOT NULL DEFAULT now(),
  UNIQUE (workspace_id, run_id, attempt_id),
  UNIQUE (workspace_id, run_id, generation, arm_id, case_id, repeat_index),
  FOREIGN KEY (workspace_id, run_id, attempt_id)
    REFERENCES harness_shared.experiment_case_attempts (workspace_id, run_id, attempt_id)
);

COMMENT ON TABLE harness_shared.experiment_case_results IS
  'P-003/R-3: one immutable result per attempt; result_id is the immutable result ID. Inserts are refused into a finalized generation, into a slot other than the attempt''s, or when a pinned reference is missing or changed. No UPDATE, DELETE or TRUNCATE.';

CREATE TABLE IF NOT EXISTS harness_shared.experiment_run_finalizations (
  workspace_id            text NOT NULL,
  run_id                  text NOT NULL,
  generation              integer NOT NULL CHECK (generation >= 1),
  manifest_hash           text NOT NULL CHECK (manifest_hash ~ '^[0-9a-f]{64}$'),
  total_count             integer NOT NULL CHECK (total_count >= 0),
  recorded_count          integer NOT NULL CHECK (recorded_count >= 0),
  omitted_count           integer NOT NULL CHECK (omitted_count >= 0),
  omitted_cases           jsonb NOT NULL CHECK (jsonb_typeof(omitted_cases) = 'array'),
  omitted_repeats         integer NOT NULL CHECK (omitted_repeats >= 0),
  disclosed_new_attempts  jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(disclosed_new_attempts) = 'array'),
  receipt_hash            text NOT NULL CHECK (receipt_hash ~ '^[0-9a-f]{64}$'),
  finalized_at            timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, run_id, generation),
  CHECK (recorded_count + omitted_count = total_count),
  CHECK (omitted_count = jsonb_array_length(omitted_cases)),
  FOREIGN KEY (workspace_id, run_id)
    REFERENCES harness_shared.experiment_run_manifests (workspace_id, run_id)
);

COMMENT ON TABLE harness_shared.experiment_run_finalizations IS
  'P-003/R-3: one row per finalization generation. A re-finalization appends generation g+1. The trigger checks the counts against the result rows and refuses results from attempts that were neither recorded before the prior finalization nor disclosed. Append-only.';

-- ── append-only guard (UPDATE / DELETE) ────────────────────────────────────────

CREATE OR REPLACE FUNCTION harness_shared.experiment_ledger_append_only()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  RAISE EXCEPTION 'experiment ledger table harness_shared.% is append-only: % is refused', TG_TABLE_NAME, TG_OP
    USING ERRCODE = 'check_violation';
END;
$$;

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'experiment_run_manifests',
    'experiment_manifest_cases',
    'experiment_case_attempts',
    'experiment_case_results',
    'experiment_run_finalizations'
  ] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS experiment_ledger_append_only ON harness_shared.%I', t);
    EXECUTE format(
      'CREATE TRIGGER experiment_ledger_append_only BEFORE UPDATE OR DELETE ON harness_shared.%I '
      'FOR EACH ROW EXECUTE FUNCTION harness_shared.experiment_ledger_append_only()', t);
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'harness_app') THEN
      EXECUTE format('REVOKE UPDATE, DELETE, TRUNCATE ON harness_shared.%I FROM harness_app', t);
    END IF;
  END LOOP;
END;
$$;

-- ── the open generation of a run: one past its latest finalization ─────────────

CREATE OR REPLACE FUNCTION harness_shared.experiment_open_generation(p_workspace_id text, p_run_id text)
RETURNS integer
LANGUAGE sql
STABLE
AS $$
  SELECT COALESCE(MAX(generation), 0) + 1
    FROM harness_shared.experiment_run_finalizations
   WHERE workspace_id = p_workspace_id AND run_id = p_run_id
$$;

-- ── attempts: stamp the open generation ────────────────────────────────────────

CREATE OR REPLACE FUNCTION harness_shared.experiment_attempt_stamp()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.generation := harness_shared.experiment_open_generation(NEW.workspace_id, NEW.run_id);
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS experiment_attempt_stamp ON harness_shared.experiment_case_attempts;
CREATE TRIGGER experiment_attempt_stamp
  BEFORE INSERT ON harness_shared.experiment_case_attempts
  FOR EACH ROW EXECUTE FUNCTION harness_shared.experiment_attempt_stamp();

-- ── results: slot, generation and reference checks ─────────────────────────────

CREATE OR REPLACE FUNCTION harness_shared.experiment_result_guard()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  attempt record;
  open_gen integer;
  pinned jsonb;
  pin jsonb;
  current_digest text;
BEGIN
  -- Serialize with finalization of the same run. An advisory lock, not SELECT ... FOR SHARE:
  -- row locks need UPDATE privilege, which harness_app does not hold on these tables.
  PERFORM pg_advisory_xact_lock_shared(hashtextextended('experiment-run:' || NEW.workspace_id || ':' || NEW.run_id, 0));

  SELECT * INTO attempt FROM harness_shared.experiment_case_attempts
   WHERE workspace_id = NEW.workspace_id AND run_id = NEW.run_id AND attempt_id = NEW.attempt_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'experiment result refused: attempt % is not recorded for run %', NEW.attempt_id, NEW.run_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF attempt.arm_id IS DISTINCT FROM NEW.arm_id
     OR attempt.case_id IS DISTINCT FROM NEW.case_id
     OR attempt.repeat_index IS DISTINCT FROM NEW.repeat_index THEN
    RAISE EXCEPTION 'experiment result refused: attempt % belongs to slot (%, %, %), not (%, %, %)',
      NEW.attempt_id, attempt.arm_id, attempt.case_id, attempt.repeat_index,
      NEW.arm_id, NEW.case_id, NEW.repeat_index
      USING ERRCODE = 'check_violation';
  END IF;

  open_gen := harness_shared.experiment_open_generation(NEW.workspace_id, NEW.run_id);
  IF NEW.generation IS NULL THEN
    NEW.generation := open_gen;
  ELSIF NEW.generation < open_gen THEN
    RAISE EXCEPTION 'experiment result refused: generation % of run % is finalized', NEW.generation, NEW.run_id
      USING ERRCODE = 'check_violation';
  ELSIF NEW.generation > open_gen THEN
    RAISE EXCEPTION 'experiment result refused: generation % of run % is not open (open generation is %)',
      NEW.generation, NEW.run_id, open_gen
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT refs INTO pinned FROM harness_shared.experiment_run_manifests
   WHERE workspace_id = NEW.workspace_id AND run_id = NEW.run_id;
  FOR pin IN SELECT * FROM jsonb_array_elements(pinned) LOOP
    SELECT content_digest INTO current_digest FROM harness_shared.experiment_reference_objects
     WHERE workspace_id = NEW.workspace_id AND kind = pin->>'kind' AND ref = pin->>'ref';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'experiment result refused: % reference % is dangling', pin->>'kind', pin->>'ref'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF current_digest IS DISTINCT FROM pin->>'digest' THEN
      RAISE EXCEPTION 'experiment result refused: % reference % changed after the run started (pinned %, now %)',
        pin->>'kind', pin->>'ref', pin->>'digest', current_digest
        USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;
  NEW.observed_refs := pinned;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS experiment_result_guard ON harness_shared.experiment_case_results;
CREATE TRIGGER experiment_result_guard
  BEFORE INSERT ON harness_shared.experiment_case_results
  FOR EACH ROW EXECUTE FUNCTION harness_shared.experiment_result_guard();

-- ── finalizations: generation order, honest counts, attempt provenance ─────────

CREATE OR REPLACE FUNCTION harness_shared.experiment_finalization_guard()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  pinned_hash text;
  open_gen integer;
  total integer;
  covered integer;
  bad_attempt text;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('experiment-run:' || NEW.workspace_id || ':' || NEW.run_id, 0));
  SELECT manifest_hash INTO pinned_hash FROM harness_shared.experiment_run_manifests
   WHERE workspace_id = NEW.workspace_id AND run_id = NEW.run_id;
  IF NEW.manifest_hash IS DISTINCT FROM pinned_hash THEN
    RAISE EXCEPTION 'experiment finalization refused: manifest hash % differs from the hash % pinned at run start',
      NEW.manifest_hash, pinned_hash
      USING ERRCODE = 'check_violation';
  END IF;

  open_gen := harness_shared.experiment_open_generation(NEW.workspace_id, NEW.run_id);
  IF NEW.generation IS DISTINCT FROM open_gen THEN
    RAISE EXCEPTION 'experiment finalization refused: run % can finalize generation %, not %',
      NEW.run_id, open_gen, NEW.generation
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT count(*) INTO total FROM harness_shared.experiment_manifest_cases
   WHERE workspace_id = NEW.workspace_id AND run_id = NEW.run_id;
  SELECT count(*) INTO covered FROM (
    SELECT DISTINCT arm_id, case_id, repeat_index FROM harness_shared.experiment_case_results
     WHERE workspace_id = NEW.workspace_id AND run_id = NEW.run_id AND generation <= NEW.generation
  ) s;
  IF NEW.total_count <> total OR NEW.recorded_count <> covered THEN
    RAISE EXCEPTION 'experiment finalization refused: receipt says % of % recorded; the ledger has % of %',
      NEW.recorded_count, NEW.total_count, covered, total
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.generation > 1 THEN
    SELECT r.attempt_id INTO bad_attempt
      FROM harness_shared.experiment_case_results r
      JOIN harness_shared.experiment_case_attempts a
        ON a.workspace_id = r.workspace_id AND a.run_id = r.run_id AND a.attempt_id = r.attempt_id
     WHERE r.workspace_id = NEW.workspace_id AND r.run_id = NEW.run_id AND r.generation = NEW.generation
       AND a.generation >= NEW.generation
       AND NOT (NEW.disclosed_new_attempts ? r.attempt_id)
     LIMIT 1;
    IF bad_attempt IS NOT NULL THEN
      RAISE EXCEPTION 'experiment finalization refused: result for attempt % was recorded after the prior finalization and is not disclosed by the receipt',
        bad_attempt
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS experiment_finalization_guard ON harness_shared.experiment_run_finalizations;
CREATE TRIGGER experiment_finalization_guard
  BEFORE INSERT ON harness_shared.experiment_run_finalizations
  FOR EACH ROW EXECUTE FUNCTION harness_shared.experiment_finalization_guard();
