-- P-002. Keep admission and the observer's database clock independent of
-- settlement prose. Historical reservations have no such observation.
ALTER TABLE harness_shared.learning_spend_reservations
  ADD COLUMN IF NOT EXISTS native_gateway_attempt jsonb CHECK (jsonb_typeof(native_gateway_attempt) = 'object'),
  ADD COLUMN IF NOT EXISTS native_gateway_result jsonb CHECK (jsonb_typeof(native_gateway_result) = 'object'),
  ADD COLUMN IF NOT EXISTS native_gateway_result_at timestamptz CHECK (
    (native_gateway_result_at IS NULL) = (native_gateway_result IS NULL)
    AND (native_gateway_result IS NULL OR native_gateway_attempt IS NOT NULL)
  );

CREATE INDEX IF NOT EXISTS learning_spend_native_gateway_request_idx
  ON harness_shared.learning_spend_reservations (workspace_id, (native_gateway_attempt->>'requestId'))
  WHERE native_gateway_attempt IS NOT NULL;
