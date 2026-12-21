-- gateway_events: the one real gap in the existing JazzCash/EasyPaisa
-- webhook handling. Both routes already verify the signed hash and
-- already no-op on an already-paid invoice, but that idempotency check
-- is read-then-write, not atomic -- two near-simultaneous deliveries of
-- the same callback could both read status <> 'paid' before either one
-- writes. It also means there has never been a durable record of what a
-- webhook actually sent, independent of whatever happened to the
-- invoice -- no way to look back at a disputed payment or a callback
-- that arrived for an invoice that didn't exist.
--
-- The UNIQUE (provider, event_key) constraint is the real fix: the
-- webhook route inserts here FIRST, before touching platform_invoices
-- at all. A conflict means this exact callback was already handled --
-- return the stored outcome and stop, never re-run the payment logic.
-- event_key is the gateway's own transaction reference (pp_TxnRefNo /
-- orderRefNum) -- already the de facto idempotency key each route uses
-- today, now actually enforced as one.

CREATE TABLE gateway_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  provider varchar NOT NULL CHECK (provider IN ('jazzcash', 'easypaisa')),
  event_key varchar NOT NULL,
  raw_payload jsonb NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  outcome varchar CHECK (outcome IS NULL OR outcome IN ('paid', 'failed', 'invalid_signature', 'invoice_not_found', 'already_paid', 'error')),
  invoice_id uuid REFERENCES platform_invoices(id)
);

CREATE UNIQUE INDEX gateway_events_provider_key_uniq ON gateway_events (provider, event_key);

ALTER TABLE gateway_events ENABLE ROW LEVEL SECURITY;

-- Read-only audit trail for platform admins; the webhook routes write
-- through the service-role client (same as platform_invoices/
-- platform_audit_log in those same routes today), so no authenticated
-- write policy is needed or granted.
CREATE POLICY gateway_events_platform_read ON gateway_events FOR SELECT TO authenticated
  USING (is_platform_admin());

REVOKE ALL ON gateway_events FROM PUBLIC, anon;
GRANT SELECT ON gateway_events TO authenticated;
