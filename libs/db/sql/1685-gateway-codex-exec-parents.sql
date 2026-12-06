-- Original Responses output for native MCP child correlation (P-002).
ALTER TABLE harness_shared.gateway_request_outcomes
  ADD COLUMN IF NOT EXISTS codex_exec_parents jsonb
  CHECK (jsonb_typeof(codex_exec_parents) = 'object');

COMMENT ON COLUMN harness_shared.gateway_request_outcomes.codex_exec_parents IS
  'Completed Responses exec items keyed by SHA-256 of item id. Values fingerprint the original item and input. A null value denotes a repeated item or call id. A parent alone does not identify a file operation or its purpose.';
