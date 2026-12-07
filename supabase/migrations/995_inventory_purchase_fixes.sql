-- Migration 995: Inventory purchase audit fixes.
--
-- Found during a design/backend audit of the Inventory & Services admin
-- screen (both the quick single-item purchase on /admin/inventory and the
-- bulk purchase-bill flow on /admin/finance/[system]):
--
-- 1. Weighted-average cost gap. trg_inventory_txn_apply (026) posted a
--    purchase's real paid price straight to the ledger (correct) but never
--    touched inventory_items.unit_cost — only quantity_on_hand. Buying the
--    same item again at a different price left the item's own cost basis
--    (used by the "Total Stock Value" tile and as the default cost shown on
--    the next purchase) frozen at whatever it was first set to, silently
--    diverging from the ledger's real running balance. record_shop_purchase
--    (451) already fixed exactly this for the separate Shop/Marketplace
--    module; applying the same blend here: new_cost = (old_qty*old_cost +
--    bought_qty*bought_cost) / (old_qty + bought_qty).
--
-- 2. Misleading success toast. Both callers always told the user the
--    purchase was "awaiting approval" even when submit_purchase_for_approval
--    posted it immediately (the bootstrap case: zero approvers configured
--    for that system). The function returned void, so the client had no way
--    to know which actually happened. Now returns whether it posted
--    immediately, so the UI can say the right thing.
--
-- 3. No transaction around recording a purchase. Both callers did this as
--    2-3 separate client round-trips (insert purchases header, insert one or
--    more purchase_line_items, call submit_purchase_for_approval). A network
--    failure between steps left a permanently "pending" purchases row with
--    no line items (or, in the bulk flow's case, a partial set of lines) —
--    invisible anywhere in the UI, since nothing lists purchase headers on
--    their own. record_inventory_purchase collapses all of this into one
--    atomic function call: either the whole purchase (header + every line +
--    the approval decision) commits, or none of it does.

-- ── 1. Weighted-average cost on purchase ────────────────────────────────
CREATE OR REPLACE FUNCTION trg_inventory_txn_apply() RETURNS trigger AS $$
DECLARE
  v_item inventory_items%ROWTYPE;
  v_stock_account_id uuid;
  v_cogs_account_id uuid;
  v_cash_account_id uuid;
  v_system varchar;
  v_particular text;
  v_new_qty decimal;
  v_new_unit_cost decimal;
BEGIN
  SELECT * INTO v_item FROM inventory_items WHERE id = NEW.item_id FOR UPDATE;
  IF NEW.txn_type = 'usage' AND v_item.quantity_on_hand + NEW.quantity < 0 THEN
    RAISE EXCEPTION 'Insufficient stock for %: % on hand, % requested', v_item.name, v_item.quantity_on_hand, -NEW.quantity;
  END IF;

  v_new_qty := v_item.quantity_on_hand + NEW.quantity;

  IF NEW.txn_type = 'purchase' AND v_new_qty > 0 THEN
    v_new_unit_cost := (v_item.quantity_on_hand * v_item.unit_cost + NEW.quantity * COALESCE(NEW.unit_cost_at_time, v_item.unit_cost)) / v_new_qty;
    UPDATE inventory_items SET quantity_on_hand = v_new_qty, unit_cost = v_new_unit_cost WHERE id = NEW.item_id;
  ELSE
    UPDATE inventory_items SET quantity_on_hand = v_new_qty WHERE id = NEW.item_id;
  END IF;

  v_system := v_item.system;
  SELECT id INTO v_stock_account_id FROM accounts WHERE system = v_system AND code = (CASE WHEN v_system = 'water_supply' THEN 'WS-4002' ELSE 'DP-4002' END);

  IF NEW.txn_type = 'purchase' THEN
    v_particular := 'Inventory purchase — ' || v_item.name || ' x' || NEW.quantity || ' ' || v_item.unit;
    INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id)
    VALUES (v_stock_account_id, NEW.txn_date, v_particular, NEW.quantity * COALESCE(NEW.unit_cost_at_time, v_item.unit_cost), 0, 'voucher', NEW.id);

    SELECT id INTO v_cash_account_id FROM accounts
    WHERE system = v_system AND code = (CASE WHEN v_system = 'water_supply' THEN
      (CASE WHEN NEW.method = 'bank' THEN 'WS-1002' ELSE 'WS-1001' END)
    ELSE
      (CASE WHEN NEW.method = 'bank' THEN 'DP-1002' ELSE 'DP-1001' END)
    END);
    IF v_cash_account_id IS NOT NULL THEN
      INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id)
      VALUES (v_cash_account_id, NEW.txn_date, v_particular, 0, NEW.quantity * COALESCE(NEW.unit_cost_at_time, v_item.unit_cost), 'voucher', NEW.id);
    END IF;

  ELSIF NEW.txn_type = 'usage' THEN
    v_particular := 'Inventory issued — ' || v_item.name || ' x' || (-NEW.quantity) || ' ' || v_item.unit;
    SELECT id INTO v_cogs_account_id FROM accounts WHERE system = v_system AND code = (CASE WHEN v_system = 'water_supply' THEN 'WS-3007' ELSE 'DP-3004' END);
    INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id)
    VALUES (v_cogs_account_id, NEW.txn_date, v_particular, (-NEW.quantity) * COALESCE(NEW.unit_cost_at_time, v_item.unit_cost), 0, NEW.reference_type, NEW.reference_id);
    INSERT INTO ledger_entries (account_id, entry_date, particular, debit, credit, reference_type, reference_id)
    VALUES (v_stock_account_id, NEW.txn_date, v_particular, 0, (-NEW.quantity) * COALESCE(NEW.unit_cost_at_time, v_item.unit_cost), NEW.reference_type, NEW.reference_id);
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ── 2. submit_purchase_for_approval now reports what actually happened ──
DROP FUNCTION IF EXISTS submit_purchase_for_approval(uuid);
CREATE OR REPLACE FUNCTION submit_purchase_for_approval(p_purchase_id uuid) RETURNS boolean AS $$
DECLARE
  v_purchase purchases%ROWTYPE;
  v_total decimal;
  v_has_approvers boolean;
  v_particular text;
BEGIN
  SELECT * INTO v_purchase FROM purchases WHERE id = p_purchase_id;
  SELECT COALESCE(SUM(quantity * unit_cost), 0) INTO v_total FROM purchase_line_items WHERE purchase_id = p_purchase_id;
  v_particular := 'Purchase' || CASE WHEN v_purchase.vendor IS NOT NULL THEN ' from ' || v_purchase.vendor ELSE '' END;

  SELECT EXISTS(SELECT 1 FROM approval_approvers WHERE system = v_purchase.system AND is_active = true) INTO v_has_approvers;
  IF NOT v_has_approvers THEN
    PERFORM post_purchase(p_purchase_id);
    RETURN true; -- posted immediately
  END IF;

  PERFORM create_approval_request(v_purchase.system, 'purchase', p_purchase_id, v_particular, v_total, current_admin_user_id());
  RETURN false; -- queued, awaiting approver confirmation
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ── 3. One atomic call for the whole purchase (header + every line) ─────
-- p_lines: jsonb array of {inventory_item_id, description, quantity, unit_cost}.
-- Used by both existing call sites — the inventory page's single-line quick
-- purchase passes a 1-element array, the finance bulk purchase-bill flow
-- passes however many lines the user entered. Either way this replaces their
-- own 2-3 separate inserts with one function call, so a failure on any line
-- rolls back the whole purchase instead of leaving a partial/orphaned one.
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
    SELECT * INTO v_item FROM inventory_items WHERE id = (v_line->>'inventory_item_id')::uuid AND system = p_system;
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
