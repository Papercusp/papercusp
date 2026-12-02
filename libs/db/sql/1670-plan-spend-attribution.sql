-- 1670-plan-spend-attribution.sql
--
-- Plan isolated-revision-evaluation-and-plan-admission-2026-11-28, P-008 / R-8
-- (WI-6554700010074047): spend has a verifiable owner and price basis.
--
-- A provider usage event is ingested exactly once (provider, provider_event_id),
-- priced by the pricing version effective at its event time, and then lands as
-- EITHER exactly one charge on exactly one payer OR exactly one remainder row whose
-- reason comes from a closed set. A provider period report is reconciled per
-- currency and pricing version in integer minor units; a restated report is a new
-- revision and is reconciled again. All money is bigint minor units, and exact
-- fractional prices are bigint nano-minor units (1 minor unit = 1e9 nano).
--
-- Expand-only: new tables, no change to existing relations.
-- FORWARD-COMPAT: the partial unique indexes are on tables this migration creates, and no deployed release reads or writes these tables yet.

-- Versioned prices. An event is priced by the version with the greatest
-- effective_from <= occurred_at for its provider and currency, whatever its
-- published_at. A version published late re-prices the events in its window.
CREATE TABLE IF NOT EXISTS harness_shared.spend_pricing_versions (
  provider text NOT NULL CHECK (length(btrim(provider)) > 0),
  pricing_version text NOT NULL CHECK (length(btrim(pricing_version)) > 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  effective_from timestamptz NOT NULL,
  published_at timestamptz NOT NULL DEFAULT now(),
  -- { "<dimension>": "<integer nano-minor units per unit>" }
  rates jsonb NOT NULL CHECK (jsonb_typeof(rates) = 'object'),
  PRIMARY KEY (provider, pricing_version),
  UNIQUE (provider, currency, effective_from)
);

-- An attempt is bound to its plan, work, run, attempt, phase and payer BEFORE it
-- executes. The binding is keyed by the metering key the usage carries, so usage
-- delivered after the session switched plans still charges the original attempt.
CREATE TABLE IF NOT EXISTS harness_shared.spend_attempt_bindings (
  metering_key text PRIMARY KEY CHECK (length(btrim(metering_key)) > 0),
  workspace_id text NOT NULL CHECK (length(btrim(workspace_id)) > 0),
  purpose text NOT NULL CHECK (purpose IN ('work', 'judge', 'grader', 'comparison', 'grade')),
  plan_slug text,
  work_item_id text,
  run_id text,
  attempt_id text NOT NULL CHECK (length(btrim(attempt_id)) > 0),
  phase text,
  payer_kind text NOT NULL CHECK (payer_kind IN ('plan', 'workspace')),
  payer_ref text NOT NULL CHECK (length(btrim(payer_ref)) > 0),
  requested_by text,
  outcome text CHECK (outcome IN ('succeeded', 'failed')),
  bound_at timestamptz NOT NULL DEFAULT now()
);

-- Only the outcome of a binding may change after it is written; the payer and
-- identity are fixed before execution.
CREATE OR REPLACE FUNCTION harness_shared.spend_attempt_bindings_immutable()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF (NEW.metering_key, NEW.workspace_id, NEW.purpose, NEW.plan_slug, NEW.work_item_id,
      NEW.run_id, NEW.attempt_id, NEW.phase, NEW.payer_kind, NEW.payer_ref,
      NEW.requested_by, NEW.bound_at)
     IS DISTINCT FROM
     (OLD.metering_key, OLD.workspace_id, OLD.purpose, OLD.plan_slug, OLD.work_item_id,
      OLD.run_id, OLD.attempt_id, OLD.phase, OLD.payer_kind, OLD.payer_ref,
      OLD.requested_by, OLD.bound_at) THEN
    RAISE EXCEPTION 'spend attempt binding % is immutable except for its outcome', OLD.metering_key
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS spend_attempt_bindings_immutable ON harness_shared.spend_attempt_bindings;
CREATE TRIGGER spend_attempt_bindings_immutable
  BEFORE UPDATE ON harness_shared.spend_attempt_bindings
  FOR EACH ROW EXECUTE FUNCTION harness_shared.spend_attempt_bindings_immutable();

-- A run's payer, used to charge an unbound attempt whose owner is derivable from
-- its run binding.
CREATE TABLE IF NOT EXISTS harness_shared.spend_run_bindings (
  run_id text PRIMARY KEY CHECK (length(btrim(run_id)) > 0),
  workspace_id text NOT NULL CHECK (length(btrim(workspace_id)) > 0),
  plan_slug text,
  payer_kind text NOT NULL CHECK (payer_kind IN ('plan', 'workspace')),
  payer_ref text NOT NULL CHECK (length(btrim(payer_ref)) > 0),
  bound_at timestamptz NOT NULL DEFAULT now()
);

-- A reused measurement keeps its original payer: the reuse is recorded against
-- the original metering key and never creates a second charge.
CREATE TABLE IF NOT EXISTS harness_shared.spend_measurement_reuses (
  reused_metering_key text NOT NULL REFERENCES harness_shared.spend_attempt_bindings (metering_key),
  reusing_plan_slug text NOT NULL CHECK (length(btrim(reusing_plan_slug)) > 0),
  reusing_attempt_id text NOT NULL CHECK (length(btrim(reusing_attempt_id)) > 0),
  recorded_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (reused_metering_key, reusing_plan_slug, reusing_attempt_id)
);

-- One row per provider event. A redelivery increments delivery_count and is never
-- charged again; a genuinely billed retry carries a new provider_event_id.
CREATE TABLE IF NOT EXISTS harness_shared.provider_usage_events (
  provider text NOT NULL CHECK (length(btrim(provider)) > 0),
  provider_event_id text NOT NULL CHECK (length(btrim(provider_event_id)) > 0),
  workspace_id text NOT NULL CHECK (length(btrim(workspace_id)) > 0),
  kind text NOT NULL CHECK (kind IN ('usage', 'adjustment', 'estimate', 'reservation')),
  occurred_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  dims jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(dims) = 'object'),
  -- Provider-reported amount, when the provider reports cost (adjustments always do).
  provider_amount_minor bigint,
  metering_key text,
  run_id text,
  delivery_count integer NOT NULL DEFAULT 1 CHECK (delivery_count >= 1),
  PRIMARY KEY (provider, provider_event_id),
  CHECK (kind <> 'adjustment' OR provider_amount_minor IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS provider_usage_events_ws_occurred_idx
  ON harness_shared.provider_usage_events (workspace_id, provider, occurred_at);

-- Exactly one charge per actual provider event, on exactly one payer.
CREATE TABLE IF NOT EXISTS harness_shared.spend_charges (
  provider text NOT NULL,
  provider_event_id text NOT NULL,
  workspace_id text NOT NULL,
  payer_kind text NOT NULL CHECK (payer_kind IN ('plan', 'workspace')),
  payer_ref text NOT NULL CHECK (length(btrim(payer_ref)) > 0),
  attribution text NOT NULL CHECK (attribution IN ('bound', 'run-derived')),
  plan_slug text,
  attempt_id text,
  phase text,
  metering_key text,
  run_id text,
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  pricing_version text NOT NULL,
  amount_nano bigint NOT NULL,
  amount_minor bigint NOT NULL,
  priced_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (provider, provider_event_id),
  FOREIGN KEY (provider, provider_event_id)
    REFERENCES harness_shared.provider_usage_events (provider, provider_event_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS spend_charges_payer_idx
  ON harness_shared.spend_charges (workspace_id, payer_kind, payer_ref);

CREATE TABLE IF NOT EXISTS harness_shared.provider_period_reports (
  id bigserial PRIMARY KEY,
  workspace_id text NOT NULL CHECK (length(btrim(workspace_id)) > 0),
  provider text NOT NULL CHECK (length(btrim(provider)) > 0),
  period_start timestamptz NOT NULL,
  period_end timestamptz NOT NULL,
  revision integer NOT NULL CHECK (revision >= 1),
  received_at timestamptz NOT NULL DEFAULT now(),
  CHECK (period_end > period_start),
  UNIQUE (workspace_id, provider, period_start, revision)
);

CREATE TABLE IF NOT EXISTS harness_shared.provider_period_report_lines (
  report_id bigint NOT NULL REFERENCES harness_shared.provider_period_reports (id) ON DELETE CASCADE,
  provider_event_id text NOT NULL CHECK (length(btrim(provider_event_id)) > 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  pricing_version text,
  -- Provider-reported amount in minor units, when the provider reports cost.
  amount_minor bigint,
  -- Provider-reported quantities, when the provider reports token dimensions.
  dims jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(dims) = 'object'),
  PRIMARY KEY (report_id, provider_event_id)
);

-- Counted remainders. Every row carries a reason from the closed set. An event
-- remainder has a provider_event_id; a per-period rounding remainder has none and
-- belongs to the report revision it reconciles.
CREATE TABLE IF NOT EXISTS harness_shared.spend_remainders (
  id bigserial PRIMARY KEY,
  workspace_id text NOT NULL CHECK (length(btrim(workspace_id)) > 0),
  provider text NOT NULL,
  provider_event_id text,
  report_id bigint REFERENCES harness_shared.provider_period_reports (id) ON DELETE CASCADE,
  reason text NOT NULL CHECK (reason IN ('missing-pricing', 'no-derivable-owner', 'provider-adjustment', 'rounding')),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  pricing_version text,
  amount_nano bigint,
  amount_minor bigint,
  dims jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(dims) = 'object'),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((reason = 'rounding') = (provider_event_id IS NULL)),
  CHECK (reason <> 'rounding' OR report_id IS NOT NULL),
  CHECK ((reason = 'missing-pricing') = (amount_minor IS NULL)),
  FOREIGN KEY (provider, provider_event_id)
    REFERENCES harness_shared.provider_usage_events (provider, provider_event_id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX IF NOT EXISTS spend_remainders_event_uidx
  ON harness_shared.spend_remainders (provider, provider_event_id)
  WHERE provider_event_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS spend_remainders_rounding_uidx
  ON harness_shared.spend_remainders (report_id, currency, COALESCE(pricing_version, ''))
  WHERE reason = 'rounding';

CREATE TABLE IF NOT EXISTS harness_shared.spend_reconciliations (
  id bigserial PRIMARY KEY,
  report_id bigint NOT NULL REFERENCES harness_shared.provider_period_reports (id) ON DELETE CASCADE,
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  pricing_version text NOT NULL DEFAULT '',
  -- The provider's reported unit: 'currency' when it reports cost, otherwise
  -- 'dimensions' (each priced token dimension is compared in dimension_totals).
  unit text NOT NULL CHECK (unit IN ('currency', 'dimensions')),
  status text NOT NULL CHECK (status IN ('pass', 'fail')),
  provider_total_minor bigint,
  CHECK ((unit = 'currency') = (provider_total_minor IS NOT NULL)),
  charged_minor bigint NOT NULL,
  remainder_minor bigint NOT NULL,
  rounding_minor bigint NOT NULL,
  missing_events jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(missing_events) = 'array'),
  unmatched_charges jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(unmatched_charges) = 'array'),
  failures jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(failures) = 'array'),
  dimension_totals jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(dimension_totals) = 'object'),
  reconciled_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (report_id, currency, pricing_version)
);

COMMENT ON TABLE harness_shared.spend_charges IS
  'P-008/R-8: exactly one charge per actual provider event on exactly one payer, priced by the version effective at event time (bigint minor units).';
COMMENT ON TABLE harness_shared.spend_remainders IS
  'P-008/R-8: counted remainders with a reason from the closed set missing-pricing | no-derivable-owner | provider-adjustment | rounding.';
