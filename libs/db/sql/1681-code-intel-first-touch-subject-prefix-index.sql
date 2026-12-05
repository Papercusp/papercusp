-- The prior-work reader looks up literal file prefixes with ^@ ANY under the
-- workspace, owner and epoch filters. The unique delivery key uses the database
-- collation and cannot answer this prefix predicate in every supported locale.
CREATE INDEX IF NOT EXISTS code_intel_pushes_first_touch_prefix_idx
  ON harness_shared.code_intel_pushes USING spgist (subject)
  WHERE leg = 'first-touch';
