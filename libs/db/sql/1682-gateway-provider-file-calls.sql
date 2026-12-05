-- P-002, WI-6554700010049280. Historical rows carry no operation witness.
ALTER TABLE harness_shared.gateway_request_outcomes
  ADD COLUMN IF NOT EXISTS provider_file_calls jsonb
  CHECK (jsonb_typeof(provider_file_calls) = 'object');

COMMENT ON COLUMN harness_shared.gateway_request_outcomes.provider_file_calls IS
  'Positive file-call witnesses from the final provider response. Keys and values are SHA-256 digests. A null value denotes a conflicting call id. Missing witnesses do not establish origin or absence.';
