-- Migration 996: Corrects a regression from migration 995.
--
-- 995 rewrote trg_inventory_txn_apply() and submit_purchase_for_approval()
-- based on their ORIGINAL bodies (migrations 026/060) without checking for
-- later changes. Both had already moved on:
--
--   * trg_inventory_txn_apply already got weighted-average costing in
--     migration 054 (long before 995), then full tenant scoping in 569
--     (tenant_id-filtered account lookups, tenant_id on every ledger_entries
--     insert, a bill_number lookup, and a THIRD branch for
--     txn_type='adjustment' with positive quantity — restoring stock when a
--     bill line item is deleted, migration 028). 995's version dropped the
--     tenant_id filters/columns entirely (a real cross-tenant-safety
--     regression the moment this runs with more than one tenant), used
--     reference_type='voucher' instead of the correct 'inventory', and had
--     no adjustment branch at all — a deleted bill line item would still
--     correctly restore quantity_on_hand but silently post NO reversing
--     ledger entries, breaking the GL/stock balance going forward.
--
--   * submit_purchase_for_approval already got a per-transaction-type
--     approval toggle in migration 061 (approval_type_enabled check) on top
--     of 060's has-any-active-approver check. 995's version dropped that
--     toggle check entirely — a system with purchase-approval switched off
--     in Settings would have started requiring approval again.
--
-- This restores both functions to their exact pre-995 bodies, keeping only
-- the one genuinely new piece from 995 that doesn't regress anything:
-- submit_purchase_for_approval now returns whether it posted immediately
-- vs. queued for approval, instead of void, so the client can show an
-- accurate message. record_inventory_purchase (995, new) is corrected
-- separately below to scope its own inventory_items lookup by tenant,
-- matching post_purchase's own tenant_id = my_tenant_id() pattern — the one
-- genuinely new piece of code in 995, so there is no earlier version to
-- restore; it just needed that one missing scope check.

-- ── Restore trg_inventory_txn_apply to its pre-995 (569) body ───────────
CREATE OR REPLACE FUNCTION trg_inventory_txn_apply() RETURNS trigger AS $$
DECLARE
  v_item inventory_items%ROWTYPE;
  v_stock_account_id uuid;
  v_cogs_account_id uuid;
  v_cash_account_id uuid;
  v_system varchar;
  v_particular text;
  v_bill_number varchar;
  v_txn_cost decimal;
  v_new_avg_cost decimal;
BEGIN
  SELECT * INTO v_item FROM inventory_items WHERE id = NEW.item_id FOR UPDATE;
  IF NEW.txn_type = 'usage' AND v_item.quantity_on_hand + NEW.quantity < 0 THEN
    RAISE EXCEPTION 'Insufficient stock for %: % on hand, % requested', v_item.name, v_item.quantity_on_hand, -NEW.quantity;
  END IF;

  IF NEW.txn_type = 'purchase' THEN
    v_txn_cost := COALESCE(NEW.unit_cost_at_time, v_item.unit_cost);
    IF (v_item.quantity_on_hand + NEW.quantity) > 0 THEN
      v_new_avg_cost := (v_item.quantity_on_hand * v_item.unit_cost + NEW.quantity * v_txn_cost) / (v_item.quantity_on_hand + NEW.quantity);
    ELSE
      v_new_avg_cost := v_txn_cost;
    END IF;
    UPDATE inventory_items SET quantity_on_hand = quantity_on_hand + NEW.quantity, unit_cost = v_new_avg_cost WHERE id = NEW.item_id;
  ELSE
    v_txn_cost := COALESCE(NEW.unit_cost_at_time, v_item.unit_cost);
    UPDATE inventory_items SET quantity_on_hand = quantity_on_hand + NEW.quantity WHERE id = NEW.item_id;
  END IF;

  v_system := v_item.system;
  SELECT id INTO v_stock_account_id FROM accounts WHERE tenant_id = NEW.tenant_id AND system = v_system AND code = (CASE WHEN v_system = 'water_supply' THEN 'WS-4002' ELSE 'DP-4002' END);

  IF NEW.reference_type = 'bill' AND NEW.reference_id IS NOT NULL THEN
    SELECT bill_number INTO v_bill_number FROM bills WHERE id = NEW.reference_id;
  END IF;

  IF NEW.txn_type = 'purchase' THEN
    v_particular := 'Inventory purchase — ' || v_item.name || ' x' || NEW.quantity || ' ' || v_item.unit;
    INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id, bill_number, tenant_id)
    VALUES (v_stock_account_id, NEW.txn_date, v_particular, NEW.quantity * v_txn_cost, 0, 'inventory', NEW.id, v_bill_number, NEW.tenant_id);

    SELECT id INTO v_cash_account_id FROM accounts
    WHERE tenant_id = NEW.tenant_id AND system = v_system AND code = (CASE WHEN v_system = 'water_supply' THEN
      (CASE WHEN NEW.method = 'bank' THEN 'WS-1002' ELSE 'WS-1001' END)
    ELSE
      (CASE WHEN NEW.method = 'bank' THEN 'DP-1002' ELSE 'DP-1001' END)
    END);
    IF v_cash_account_id IS NOT NULL THEN
      INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id, bill_number, tenant_id)
      VALUES (v_cash_account_id, NEW.txn_date, v_particular, 0, NEW.quantity * v_txn_cost, 'inventory', NEW.id, v_bill_number, NEW.tenant_id);
    END IF;

  ELSIF NEW.txn_type IN ('usage', 'adjustment') AND NEW.quantity < 0 THEN
    v_particular := 'Inventory issued — ' || v_item.name || ' x' || (-NEW.quantity) || ' ' || v_item.unit;
    SELECT id INTO v_cogs_account_id FROM accounts WHERE tenant_id = NEW.tenant_id AND system = v_system AND code = (CASE WHEN v_system = 'water_supply' THEN 'WS-3007' ELSE 'DP-3004' END);
    INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id, bill_number, tenant_id)
    VALUES (v_cogs_account_id, NEW.txn_date, v_particular, (-NEW.quantity) * v_txn_cost, 0, 'inventory', NEW.id, v_bill_number, NEW.tenant_id);
    INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id, bill_number, tenant_id)
    VALUES (v_stock_account_id, NEW.txn_date, v_particular, 0, (-NEW.quantity) * v_txn_cost, 'inventory', NEW.id, v_bill_number, NEW.tenant_id);

  ELSIF NEW.txn_type = 'adjustment' AND NEW.quantity > 0 THEN
    v_particular := 'Inventory restored — ' || v_item.name || ' x' || NEW.quantity || ' ' || v_item.unit;
    SELECT id INTO v_cogs_account_id FROM accounts WHERE tenant_id = NEW.tenant_id AND system = v_system AND code = (CASE WHEN v_system = 'water_supply' THEN 'WS-3007' ELSE 'DP-3004' END);
    INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id, bill_number, tenant_id)
    VALUES (v_stock_account_id, NEW.txn_date, v_particular, NEW.quantity * v_txn_cost, 0, 'inventory', NEW.id, v_bill_number, NEW.tenant_id);
    INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id, bill_number, tenant_id)
    VALUES (v_cogs_account_id, NEW.txn_date, v_particular, 0, NEW.quantity * v_txn_cost, 'inventory', NEW.id, v_bill_number, NEW.tenant_id);
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ── Restore submit_purchase_for_approval to its pre-995 (061) body ──────
-- Only genuinely new bit kept: returns boolean (posted immediately vs.
-- queued) instead of void, so callers can show an accurate message.
DROP FUNCTION IF EXISTS submit_purchase_for_approval(uuid);
CREATE OR REPLACE FUNCTION submit_purchase_for_approval(p_purchase_id uuid) RETURNS boolean AS $$
DECLARE
  v_purchase purchases%ROWTYPE;
  v_total decimal;
  v_has_approvers boolean;
  v_particular text;
BEGIN
  SELECT * INTO v_purchase FROM purchases WHERE id = p_purchase_id;

  IF NOT approval_type_enabled(v_purchase.system, 'purchase') THEN
    PERFORM post_purchase(p_purchase_id);
    RETURN true;
  END IF;

  SELECT EXISTS(SELECT 1 FROM approval_approvers WHERE system = v_purchase.system AND is_active = true) INTO v_has_approvers;
  IF NOT v_has_approvers THEN
    PERFORM post_purchase(p_purchase_id);
    RETURN true;
  END IF;

  SELECT COALESCE(SUM(quantity * unit_cost), 0) INTO v_total FROM purchase_line_items WHERE purchase_id = p_purchase_id;
  v_particular := 'Purchase' || CASE WHEN v_purchase.vendor IS NOT NULL THEN ' from ' || v_purchase.vendor ELSE '' END;
  PERFORM create_approval_request(v_purchase.system, 'purchase', p_purchase_id, v_particular, v_total, current_admin_user_id());
  RETURN false;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ── Tenant-scope record_inventory_purchase's own item lookup ────────────
-- (995, new function, no earlier version to restore). It takes an
-- inventory_item_id straight from the client rather than an id the client
-- already proved it owns via its own RLS-checked insert (how every other
-- caller here works) — the one place in 995 that genuinely needed a
-- tenant_id check and didn't have one, matching the same
-- `tenant_id = my_tenant_id()` scope post_purchase already uses.
CREATE OR REPLACE FUNCTION record_inventory_purchase(
  p_system varchar, p_vendor varchar, p_purchase_date date, p_method varchar,
  p_note text, p_attachment_url text, p_lines jsonb
) RETURNS boolean AS $$
DECLARE
  v_purchase_id uuid;
  v_line jsonb;
  v_item inventory_items%ROWTYPE;
  v_quantity decimal;
  v_unit_cost decimal;
  v_description varchar;
BEGIN
  IF NOT can_access_system(p_system) THEN
    RAISE EXCEPTION 'You do not have permission to do this.';
  END IF;
  IF current_admin_permission('post_transactions') IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'You do not have permission to do this.';
  END IF;
  IF p_lines IS NULL OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one item to the purchase.';
  END IF;

  INSERT INTO purchases (system, vendor, purchase_date, method, note, attachment_url)
  VALUES (p_system, NULLIF(trim(COALESCE(p_vendor, '')), ''), COALESCE(p_purchase_date, current_date), p_method, NULLIF(trim(COALESCE(p_note, '')), ''), p_attachment_url)
  RETURNING id INTO v_purchase_id;

  FOR v_line IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    SELECT * INTO v_item FROM inventory_items WHERE id = (v_line->>'inventory_item_id')::uuid AND system = p_system AND tenant_id = my_tenant_id();
    IF v_item.id IS NULL THEN
      RAISE EXCEPTION 'That item was not found in this system.';
    END IF;

    v_quantity := (v_line->>'quantity')::decimal;
    v_unit_cost := (v_line->>'unit_cost')::decimal;
    IF v_quantity IS NULL OR v_quantity <= 0 THEN
      RAISE EXCEPTION 'Enter a valid quantity for %.', v_item.name;
    END IF;
    IF v_unit_cost IS NULL OR v_unit_cost <= 0 THEN
      RAISE EXCEPTION 'Enter a valid unit cost for %.', v_item.name;
    END IF;
    v_description := COALESCE(NULLIF(trim(v_line->>'description'), ''), v_item.name);

    INSERT INTO purchase_line_items (purchase_id, inventory_item_id, description, quantity, unit_cost)
    VALUES (v_purchase_id, v_item.id, v_description, v_quantity, v_unit_cost);
  END LOOP;

  RETURN submit_purchase_for_approval(v_purchase_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
