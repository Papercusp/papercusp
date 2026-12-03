-- 1677-work-item-deps-proposed-state.sql
-- fleet-acceptance-scheduling-2026-11-26#D-008 (WI-6554700010071635)
--
-- A blocks edge to a newly created repair is SHOWN at once, but it stays
-- inactive ('proposed') until ordinary admission accepts the repair. Only then
-- does it become an active dependency of the original.
--
-- Why: the repair is created with admission='pending' and, in the same
-- transaction, the original gets a success edge on it. The admission promoter
-- refuses any endpoint that takes part in an ACTIVE edge ('active-dependency'),
-- so the repair waited on admission, admission waited on the edge, and the edge
-- waited on the repair. Measured: technical-blocker-repair.integration.test.ts
-- run dab3323f, guardRefusals reason 'active-dependency' on the new repair.
--
-- Expand-only: a new column with a default, a check, an index and triggers.
-- Readers that do not know the column keep treating every edge as present, so
-- the original still reads as blocked and the outcome guard still applies.

ALTER TABLE harness_shared.work_item_deps
  ADD COLUMN IF NOT EXISTS state text NOT NULL DEFAULT 'active';

DO $constraint$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'harness_shared.work_item_deps'::regclass
       AND conname = 'work_item_deps_state_check'
  ) THEN
    ALTER TABLE harness_shared.work_item_deps
      ADD CONSTRAINT work_item_deps_state_check
      CHECK (state IN ('proposed', 'active'));
  END IF;
END
$constraint$;

COMMENT ON COLUMN harness_shared.work_item_deps.state IS
  'active (default) or proposed. A proposed edge is visible but does not count as an active dependency for admission until its blocker leaves admission=pending (fleet-acceptance-scheduling-2026-11-26#D-008).';

-- Few edges are ever proposed; this keeps the activation trigger cheap.
CREATE INDEX IF NOT EXISTS work_item_deps_proposed_blocker_idx
  ON harness_shared.work_item_deps (blocker_ref)
  WHERE state = 'proposed';

-- A proposed edge only makes sense while its blocker awaits admission. Any
-- other proposed write (an already-admitted blocker, a race with admission)
-- is stored as active, so no path can leave a stale proposed edge behind.
CREATE OR REPLACE FUNCTION harness_shared.work_item_deps_normalize_state()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
  -- Nested IF: plpgsql does not promise left-to-right AND evaluation, and the
  -- lookup must run only for proposed writes. Issue refs are a bare feature_id;
  -- feature refs are '<harness>#<feature_id>'. Split the ref so feature_id is
  -- compared to a constant (index-friendly) instead of concatenating per row.
  -- Do NOT scope this lookup by workspace_id: edges are stored under the coord
  -- workspace ('default', DEFAULT_COORD_WORKSPACE) while the items live in
  -- their own workspace, so NEW.workspace_id never equals w.workspace_id.
  IF NEW.state = 'proposed' THEN
    IF NOT EXISTS (
      SELECT 1
        FROM harness_shared.work_items w
       WHERE w.admission = 'pending'
         AND w.feature_id = CASE WHEN strpos(NEW.blocker_ref, '#') > 0
                                 THEN split_part(NEW.blocker_ref, '#', 2)
                                 ELSE NEW.blocker_ref END
         AND (strpos(NEW.blocker_ref, '#') = 0
              OR w.harness_slug = split_part(NEW.blocker_ref, '#', 1))
    ) THEN
      NEW.state := 'active';
    END IF;
  END IF;
  RETURN NEW;
END
$function$;

-- CREATE OR REPLACE TRIGGER (not DROP + CREATE): DROP TRIGGER takes an ACCESS
-- EXCLUSIVE lock, which would also wait behind every open reader, including a
-- long backup transaction. CREATE OR REPLACE only needs SHARE ROW EXCLUSIVE.
CREATE OR REPLACE TRIGGER work_item_deps_normalize_state_trg
  BEFORE INSERT OR UPDATE OF state, blocker_ref ON harness_shared.work_item_deps
  FOR EACH ROW EXECUTE FUNCTION harness_shared.work_item_deps_normalize_state();

-- When admission accepts (or otherwise moves) a pending blocker, its proposed
-- edges become active in the SAME transaction. This covers every admit path.
CREATE OR REPLACE FUNCTION harness_shared.work_item_deps_activate_on_admission()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
  UPDATE harness_shared.work_item_deps
     SET state = 'active'
   WHERE state = 'proposed'
     AND blocker_ref IN (NEW.feature_id, NEW.harness_slug || '#' || NEW.feature_id);
  RETURN NULL;
END
$function$;

-- work_items is written constantly; SHARE ROW EXCLUSIVE (CREATE OR REPLACE)
-- lets readers continue while this applies, unlike DROP TRIGGER.
CREATE OR REPLACE TRIGGER work_items_activate_proposed_deps_trg
  AFTER UPDATE OF admission ON harness_shared.work_items
  FOR EACH ROW
  WHEN (OLD.admission = 'pending' AND NEW.admission IS DISTINCT FROM 'pending')
  EXECUTE FUNCTION harness_shared.work_item_deps_activate_on_admission();
