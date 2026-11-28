-- The trigger binding executor owns outcome and can replace it after a plan
-- starts. Keep the reply on the same local occurrence under separate columns.
ALTER TABLE harness_shared.trigger_runs
  ADD COLUMN IF NOT EXISTS chat_reply_intent jsonb,
  ADD COLUMN IF NOT EXISTS chat_reply_state text
    CHECK (chat_reply_state IN ('pending', 'sending', 'delivery-unknown', 'confirmed')),
  ADD COLUMN IF NOT EXISTS chat_reply_due_at timestamptz,
  ADD COLUMN IF NOT EXISTS chat_reply_attempt uuid,
  ADD COLUMN IF NOT EXISTS chat_reply_receipt jsonb;

CREATE INDEX IF NOT EXISTS trigger_runs_chat_reply_due_idx
  ON harness_shared.trigger_runs (chat_reply_due_at, workspace_id, id)
  WHERE chat_reply_due_at IS NOT NULL;
