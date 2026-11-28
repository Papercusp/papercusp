-- WI-6554700010073979. The paid-call guard can see completed provider usage
-- before the native transcript collector catches up. Old receipts stay unknown.
ALTER TABLE harness_shared.gateway_request_outcomes
  ADD COLUMN IF NOT EXISTS autonomous_usage jsonb;

COMMENT ON COLUMN harness_shared.gateway_request_outcomes.autonomous_usage IS
  'Provider response id, driving origin, inclusive input, output and optional cached subset observed on an autonomous request. NULL means unmeasured.';

-- Both the gateway and the productivity watchdog aggregate a single agent's
-- native observations after its latest scoped milestone.
CREATE INDEX IF NOT EXISTS agent_usage_samples_owner_progress_idx
  ON harness_shared.agent_usage_samples (workspace_id, (usage_provenance->>'sessionOwnerId'), ts)
  WHERE source = 'interactive' AND usage_provenance->>'grain' = 'request';
