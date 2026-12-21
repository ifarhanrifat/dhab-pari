-- Batch 5: committee dues reminders, reusing the water billing data
-- that already exists (bills/payments/bill_payment_claims, behind
-- the portal's "water" page) rather than building any new money
-- table. Weekly, per tenant: counts overdue bills (status in
-- 'unpaid'/'partial', past due_date) and their total outstanding,
-- and posts ONE summary message into that tenant's committee chat
-- -- not a DM to each resident, which would need per-resident
-- follow-up logic and risks nagging people the committee may already
-- be handling individually.
--
-- chat_messages requires a real sender (sender_admin_user_id XOR
-- sender_portal_user_id, enforced by its own check constraint) --
-- there's no "system/no sender" message in this schema. With no
-- admin action behind a scheduled reminder, there's no natural actor
-- to attribute it to; picked the tenant's longest-serving active
-- super_admin as the closest stand-in for "the committee itself."
-- Flagging this choice rather than guessing silently: if the user
-- wants a different attribution (e.g. a dedicated "Committee"
-- system account), that's a real schema change and belongs in its
-- own pass.

CREATE OR REPLACE FUNCTION remind_committee_of_unpaid_water_bills() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  t RECORD; v_group_id uuid; v_admin_id uuid; v_count int; v_total numeric; v_body text; v_link text; v_recipient record;
BEGIN
  FOR t IN SELECT DISTINCT tenant_id FROM bills WHERE status IN ('unpaid', 'partial') AND due_date IS NOT NULL AND due_date < current_date LOOP
    SELECT count(*), COALESCE(sum(amount_pkr - paid_amount - discount_amount), 0)
      INTO v_count, v_total
      FROM bills WHERE tenant_id = t.tenant_id AND status IN ('unpaid', 'partial') AND due_date IS NOT NULL AND due_date < current_date;
    IF v_count = 0 OR v_total <= 0 THEN CONTINUE; END IF;

    SELECT id INTO v_group_id FROM chat_groups WHERE tenant_id = t.tenant_id AND kind = 'committee' LIMIT 1;
    IF v_group_id IS NULL THEN CONTINUE; END IF;

    SELECT id INTO v_admin_id FROM admin_users WHERE tenant_id = t.tenant_id AND role = 'super_admin' AND is_active = true ORDER BY created_at LIMIT 1;
    IF v_admin_id IS NULL THEN CONTINUE; END IF;

    v_body := left('💧 Water dues reminder: ' || v_count || ' bill' || (CASE WHEN v_count = 1 THEN ' is' ELSE 's are' END) ||
      ' overdue, totalling Rs ' || to_char(round(v_total), 'FM999,999,999') || '.', 2000);
    v_link := '/admin/bills';

    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, kind)
    VALUES (v_group_id, t.tenant_id, v_admin_id, v_body, 'text');

    FOR v_recipient IN
      SELECT NULL::uuid AS portal_user_id, id AS admin_user_id FROM admin_users
      WHERE tenant_id = t.tenant_id AND is_active = true AND id IS DISTINCT FROM v_admin_id
    LOOP
      IF NOT chat_thread_muted_by(v_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
        PERFORM notify_gupshup_push(t.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id,
          resolve_chat_sender_name(NULL, v_admin_id), v_body, v_link);
      END IF;
    END LOOP;
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION remind_committee_of_unpaid_water_bills() FROM PUBLIC, anon, authenticated;

SELECT cron.schedule('committee-water-dues-reminder', '0 9 * * 1', $$SELECT remind_committee_of_unpaid_water_bills()$$);
