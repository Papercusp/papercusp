-- 1675-pipeline-events-continuation-kind.sql
-- P-041 of main-greening-durable-continuation-2026-10-22 (WI-6554700010053944): admit the kind
-- 'green_checkpoint_continuation' into harness_shared.pipeline_events.
--
-- A green-checkpoint qualification can resume across timeouts in bounded segments
-- (continueStoredQualificationWork in packages/operator-core/lib/release/
-- checkpoint-qualification-transaction.ts). Today the only record of that work is the mutable
-- routines row, and a unit is recorded as executed only AFTER its callback returns, so a callback
-- that starts and then crashes leaves no trace. P-041 writes an immutable evidence row for each
-- segment step (phase before | enrollment | start | after, with a stable segment id) through
-- appendPipelineEvent inside the same transaction as the routines-row update
-- (main-greening-durable-continuation-2026-10-22#D-030 point 3).
--
-- WHY A SEPARATE KIND, for the reason 1054, 1167, 1425 and 1491 recorded: live consumers treat
-- "a green_checkpoint row exists" as "an outcome happened" (green-stall-watchdog's
-- last_verdict_ms subquery, readLastGateRunEvidence, lost-wake-detect, the /admin pipeline
-- window), and reconstructGateFireDays counts green_checkpoint_fire rows as fires. Continuation
-- rows under either kind would corrupt those readings. Every existing consumer filters kind
-- exactly, so a distinct kind is invisible to all of them.
--
-- FORWARD-COMPAT: the DROP is immediately followed by re-adding the same constraint over a strict
-- SUPERSET of the kinds (every previously allowed kind plus 'green_checkpoint_continuation'),
-- inside the same migration transaction. The deployed release only writes kinds that remain
-- allowed, so no release still live can observe a missing or narrower check.
ALTER TABLE harness_shared.pipeline_events
  DROP CONSTRAINT pipeline_events_kind_check;
ALTER TABLE harness_shared.pipeline_events
  ADD CONSTRAINT pipeline_events_kind_check
  CHECK (kind = ANY (ARRAY[
    'git_sync'::text,
    'merge_resolver'::text,
    'content_fixer'::text,
    'green_checkpoint'::text,
    'green_checkpoint_fire'::text,
    'gate_fire_drill'::text,
    'deploy'::text,
    'release_fixer'::text,
    'green_checkpoint_repair_latency'::text,
    'gate_invariants'::text,
    'green_checkpoint_post_verdict'::text,
    'green_checkpoint_continuation'::text
  ]));
