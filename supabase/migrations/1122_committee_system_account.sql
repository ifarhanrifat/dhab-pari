-- migration 1120's own comment flagged this choice: a scheduled reminder
-- has no real admin action behind it, so it borrowed the tenant's
-- longest-serving super_admin as a stand-in sender. User asked for a
-- dedicated system account instead.
--
-- A ghost admin_users row -- no auth_user_id, so nobody can ever log in
-- as it -- works within the existing chat_messages sender constraint
-- (sender_admin_user_id XOR sender_portal_user_id, never neither)
-- without a schema change to that constraint. One per tenant, since
-- chat_messages/admin_users are tenant-scoped throughout this app.

CREATE OR REPLACE FUNCTION ensure_committee_system_account(p_tenant_id uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_id uuid;
BEGIN
  SELECT id INTO v_id FROM admin_users WHERE tenant_id = p_tenant_id AND email = 'committee-system+' || p_tenant_id || '@dhabpari.internal';
  IF v_id IS NOT NULL THEN RETURN v_id; END IF;

  INSERT INTO admin_users (tenant_id, email, full_name, role, is_active)
  VALUES (p_tenant_id, 'committee-system+' || p_tenant_id || '@dhabpari.internal', 'Committee Reminders', 'viewer', true)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION ensure_committee_system_account(uuid) FROM PUBLIC, anon, authenticated;

-- Backfill for every tenant that exists today.
DO $$
DECLARE t record;
BEGIN
  FOR t IN SELECT id FROM tenants LOOP
    PERFORM ensure_committee_system_account(t.id);
  END LOOP;
END;
$$;

-- Every future tenant gets one too, regardless of which signup path
-- creates the row -- founding-admin self-serve signup (632/636) has been
-- replaced more than once; a trigger on the tenants table itself doesn't
-- depend on which version is current.
CREATE OR REPLACE FUNCTION trg_new_tenant_committee_system_account() RETURNS trigger AS $$
BEGIN
  PERFORM ensure_committee_system_account(NEW.id);
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trg_new_tenant_committee_system_account ON tenants;
CREATE TRIGGER trg_new_tenant_committee_system_account
  AFTER INSERT ON tenants
  FOR EACH ROW EXECUTE FUNCTION trg_new_tenant_committee_system_account();

-- Switch the reminder over from the super_admin stand-in to the system
-- account, true-replace copied from 1120's live body with only the
-- sender lookup and the notify-loop's exclusion changed (nothing to
-- exclude now -- the sender isn't a real admin who'd otherwise get
-- double-notified).
CREATE OR REPLACE FUNCTION remind_committee_of_unpaid_water_bills() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  t RECORD; v_group_id uuid; v_sender_id uuid; v_count int; v_total numeric; v_body text; v_link text; v_recipient record;
BEGIN
  FOR t IN SELECT DISTINCT tenant_id FROM bills WHERE status IN ('unpaid', 'partial') AND due_date IS NOT NULL AND due_date < current_date LOOP
    SELECT count(*), COALESCE(sum(amount_pkr - paid_amount - discount_amount), 0)
      INTO v_count, v_total
      FROM bills WHERE tenant_id = t.tenant_id AND status IN ('unpaid', 'partial') AND due_date IS NOT NULL AND due_date < current_date;
    IF v_count = 0 OR v_total <= 0 THEN CONTINUE; END IF;

    SELECT id INTO v_group_id FROM chat_groups WHERE tenant_id = t.tenant_id AND kind = 'committee' LIMIT 1;
    IF v_group_id IS NULL THEN CONTINUE; END IF;

    v_sender_id := ensure_committee_system_account(t.tenant_id);

    v_body := left('💧 Water dues reminder: ' || v_count || ' bill' || (CASE WHEN v_count = 1 THEN ' is' ELSE 's are' END) ||
      ' overdue, totalling Rs ' || to_char(round(v_total), 'FM999,999,999') || '.', 2000);
    v_link := '/admin/bills';

    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, kind)
    VALUES (v_group_id, t.tenant_id, v_sender_id, v_body, 'text');

    FOR v_recipient IN
      SELECT NULL::uuid AS portal_user_id, id AS admin_user_id FROM admin_users
      WHERE tenant_id = t.tenant_id AND is_active = true AND id IS DISTINCT FROM v_sender_id
    LOOP
      IF NOT chat_thread_muted_by(v_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
        PERFORM notify_gupshup_push(t.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id,
          'Committee Reminders', v_body, v_link);
      END IF;
    END LOOP;
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION remind_committee_of_unpaid_water_bills() FROM PUBLIC, anon, authenticated;
