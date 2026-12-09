-- Real gap, confirmed by reading the real code: vehicle registration
-- (491) and fleet creation (853, create_my_fleet) are both genuinely
-- self-service -- a shop is not. shops.portal_user_id (391) exists, but
-- nothing ever lets a portal user REQUEST a shop; every shop row today
-- was created by an admin by hand. This adds the same request-then-
-- approve shape vehicle registration already uses, not a new pattern.

CREATE TABLE IF NOT EXISTS shop_registration_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  portal_user_id uuid NOT NULL REFERENCES portal_users(id) ON DELETE CASCADE,
  shop_name varchar NOT NULL,
  shop_name_ur varchar,
  primary_type varchar NOT NULL DEFAULT 'general_store' CHECK (primary_type IN (
    'general_store', 'hotel_dhaba', 'fried_snacks', 'tea_stall', 'bakery_tandoor', 'meat_shop',
    'dairy_shop', 'fruit_veg', 'building_materials', 'gas_agency', 'barber', 'pharmacy', 'other'
  )),
  description text,
  location varchar,
  location_ur varchar,
  owner_mobile varchar,
  delivery_enabled boolean NOT NULL DEFAULT false,
  status varchar NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  rejection_reason text,
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  shop_id uuid REFERENCES shops(id),
  tenant_id uuid NOT NULL DEFAULT COALESCE(my_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid),
  created_at timestamptz DEFAULT now()
);
CREATE INDEX IF NOT EXISTS shop_registration_requests_portal_user_idx ON shop_registration_requests(portal_user_id);
CREATE INDEX IF NOT EXISTS shop_registration_requests_status_idx ON shop_registration_requests(status, created_at DESC);
-- One live (pending) request per portal user, same reasoning as vehicle
-- registration's own uniq index: resubmitting while already pending
-- would just create review-queue duplicates.
CREATE UNIQUE INDEX IF NOT EXISTS shop_registration_requests_one_pending_uniq
  ON shop_registration_requests(portal_user_id) WHERE status = 'pending';

ALTER TABLE shop_registration_requests ENABLE ROW LEVEL SECURITY;
CREATE POLICY "shop_registration_requests_own_read" ON shop_registration_requests FOR SELECT TO authenticated
  USING (tenant_id = my_tenant_id() AND (portal_user_id = current_portal_user_id() OR current_admin_permission('manage_parties')));
-- No client INSERT/UPDATE policy -- every write goes through the
-- SECURITY DEFINER functions below, same as vehicle_registration_requests.

CREATE OR REPLACE FUNCTION submit_shop_registration(
  p_shop_name varchar, p_shop_name_ur varchar, p_primary_type varchar, p_description text,
  p_location varchar, p_location_ur varchar, p_owner_mobile varchar, p_delivery_enabled boolean
) RETURNS uuid AS $$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_request_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in required.' USING ERRCODE = 'P0001'; END IF;
  IF trim(coalesce(p_shop_name, '')) = '' THEN RAISE EXCEPTION 'Enter your shop''s name.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM shops WHERE portal_user_id = v_portal_user_id) THEN
    RAISE EXCEPTION 'A shop is already linked to your account.' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM shop_registration_requests WHERE portal_user_id = v_portal_user_id AND status = 'pending') THEN
    RAISE EXCEPTION 'You already have a shop registration under review.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO shop_registration_requests (
    portal_user_id, shop_name, shop_name_ur, primary_type, description, location, location_ur, owner_mobile, delivery_enabled
  ) VALUES (
    v_portal_user_id, trim(p_shop_name), nullif(trim(p_shop_name_ur), ''), coalesce(nullif(trim(p_primary_type), ''), 'general_store'),
    nullif(trim(p_description), ''), nullif(trim(p_location), ''), nullif(trim(p_location_ur), ''), nullif(trim(p_owner_mobile), ''), p_delivery_enabled
  ) RETURNING id INTO v_request_id;

  RETURN v_request_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION submit_shop_registration(varchar, varchar, varchar, text, varchar, varchar, varchar, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION submit_shop_registration(varchar, varchar, varchar, text, varchar, varchar, varchar, boolean) TO authenticated;

-- The submitter's own status check, same shape as my_vehicle_registration_status().
CREATE OR REPLACE FUNCTION my_shop_registration_status() RETURNS jsonb AS $$
  SELECT jsonb_build_object('id', r.id, 'status', r.status, 'rejection_reason', r.rejection_reason, 'created_at', r.created_at)
  FROM shop_registration_requests r
  WHERE r.portal_user_id = current_portal_user_id()
  ORDER BY r.created_at DESC LIMIT 1;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION my_shop_registration_status() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION my_shop_registration_status() TO authenticated;

CREATE OR REPLACE FUNCTION admin_list_shop_registrations(p_status varchar DEFAULT 'pending') RETURNS jsonb AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id, 'shop_name', r.shop_name, 'shop_name_ur', r.shop_name_ur, 'primary_type', r.primary_type,
    'description', r.description, 'location', r.location, 'location_ur', r.location_ur,
    'owner_mobile', r.owner_mobile, 'delivery_enabled', r.delivery_enabled,
    'status', r.status, 'rejection_reason', r.rejection_reason, 'created_at', r.created_at, 'reviewed_at', r.reviewed_at,
    'submitter_name', pu.full_name, 'submitter_mobile', pu.mobile
  ) ORDER BY r.created_at DESC), '[]'::jsonb)
  FROM shop_registration_requests r JOIN portal_users pu ON pu.id = r.portal_user_id
  WHERE r.tenant_id = my_tenant_id() AND (p_status IS NULL OR r.status = p_status) AND current_admin_permission('manage_parties');
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION admin_list_shop_registrations(varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION admin_list_shop_registrations(varchar) TO authenticated;

CREATE OR REPLACE FUNCTION admin_approve_shop_registration(p_request_id uuid) RETURNS uuid AS $$
DECLARE r shop_registration_requests%ROWTYPE; v_shop_id uuid;
BEGIN
  IF NOT current_admin_permission('manage_parties') THEN RAISE EXCEPTION 'Not authorized.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM shop_registration_requests WHERE id = p_request_id AND tenant_id = my_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.' USING ERRCODE = 'P0001'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'This request has already been reviewed.' USING ERRCODE = 'P0001'; END IF;

  -- trg_shop_ensure_account (388) fires on this insert and creates the
  -- shop's clearing account automatically -- no manual step needed here.
  INSERT INTO shops (name, name_ur, description, location, location_ur, owner_mobile, delivery_enabled, primary_type, portal_user_id, status)
  VALUES (r.shop_name, r.shop_name_ur, r.description, r.location, r.location_ur, r.owner_mobile, r.delivery_enabled, r.primary_type, r.portal_user_id, 'active')
  RETURNING id INTO v_shop_id;

  UPDATE shop_registration_requests SET status = 'approved', shop_id = v_shop_id, reviewed_by = current_admin_user_id(), reviewed_at = now() WHERE id = p_request_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (r.portal_user_id, 'shop_registration_approved', 'Your shop was approved!', r.shop_name || ' is now live on the marketplace.', '/portal/my-shop');

  RETURN v_shop_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION admin_approve_shop_registration(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION admin_approve_shop_registration(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION admin_reject_shop_registration(p_request_id uuid, p_reason text) RETURNS void AS $$
DECLARE r shop_registration_requests%ROWTYPE;
BEGIN
  IF NOT current_admin_permission('manage_parties') THEN RAISE EXCEPTION 'Not authorized.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM shop_registration_requests WHERE id = p_request_id AND tenant_id = my_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.' USING ERRCODE = 'P0001'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'This request has already been reviewed.' USING ERRCODE = 'P0001'; END IF;

  UPDATE shop_registration_requests SET status = 'rejected', rejection_reason = p_reason, reviewed_by = current_admin_user_id(), reviewed_at = now() WHERE id = p_request_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (r.portal_user_id, 'shop_registration_rejected', 'Your shop registration needs changes',
    coalesce(p_reason, 'Please contact the committee for details.'), '/portal/partner');
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION admin_reject_shop_registration(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION admin_reject_shop_registration(uuid, text) TO authenticated;
