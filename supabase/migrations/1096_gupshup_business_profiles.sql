-- GupShup business_profiles. The catalogue itself is NOT duplicated
-- here -- shops.portal_user_id already records who owns a shop, and
-- shop_products already holds its real items/prices, so a business
-- profile is just a thin GupShup-facing wrapper (display name, away
-- message) keyed 1:1 to an existing shop. get_business_catalogue reads
-- shop_products directly; there is no separate GupShup catalog table to
-- drift out of sync with the real one.

CREATE TABLE business_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shop_id uuid NOT NULL UNIQUE REFERENCES shops(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  display_name varchar NOT NULL CHECK (char_length(trim(display_name)) BETWEEN 1 AND 80),
  away_message text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE business_profiles ENABLE ROW LEVEL SECURITY;

-- Readable tenant-wide (a business profile is a public listing, like a
-- shop itself already is) -- only the owner may write.
CREATE POLICY business_profiles_read ON business_profiles FOR SELECT TO authenticated
  USING (tenant_id = my_tenant_id());

CREATE POLICY business_profiles_owner_write ON business_profiles FOR ALL TO authenticated
  USING (EXISTS (SELECT 1 FROM shops s WHERE s.id = shop_id AND s.portal_user_id = current_portal_user_id()))
  WITH CHECK (EXISTS (SELECT 1 FROM shops s WHERE s.id = shop_id AND s.portal_user_id = current_portal_user_id()));

REVOKE ALL ON business_profiles FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON business_profiles TO authenticated;

CREATE FUNCTION create_business_profile(p_shop_id uuid, p_display_name varchar, p_away_message text DEFAULT NULL) RETURNS uuid AS $$
DECLARE
  v_shop shops%ROWTYPE;
  v_id uuid;
BEGIN
  IF NOT gupshup_business_plan_active() THEN
    RAISE EXCEPTION 'a GupShup Business subscription is required to create a business profile';
  END IF;
  SELECT * INTO v_shop FROM shops WHERE id = p_shop_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'shop not found'; END IF;
  IF v_shop.portal_user_id IS DISTINCT FROM current_portal_user_id() THEN
    RAISE EXCEPTION 'you can only create a business profile for your own shop';
  END IF;
  IF v_shop.tenant_id IS DISTINCT FROM my_tenant_id() THEN
    RAISE EXCEPTION 'not authorized for this tenant';
  END IF;

  INSERT INTO business_profiles (shop_id, tenant_id, display_name, away_message)
  VALUES (p_shop_id, v_shop.tenant_id, trim(p_display_name), nullif(trim(coalesce(p_away_message, '')), ''))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION update_business_profile(p_id uuid, p_display_name varchar, p_away_message text) RETURNS void AS $$
BEGIN
  UPDATE business_profiles SET display_name = trim(p_display_name), away_message = nullif(trim(coalesce(p_away_message, '')), ''), updated_at = now()
  WHERE id = p_id AND EXISTS (SELECT 1 FROM shops s WHERE s.id = business_profiles.shop_id AND s.portal_user_id = current_portal_user_id());
  IF NOT FOUND THEN RAISE EXCEPTION 'business profile not found'; END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION list_my_business_profiles() RETURNS TABLE (id uuid, shop_id uuid, shop_name varchar, display_name varchar, away_message text) AS $$
  SELECT bp.id, bp.shop_id, s.name, bp.display_name, bp.away_message
  FROM business_profiles bp
  JOIN shops s ON s.id = bp.shop_id
  WHERE s.portal_user_id = current_portal_user_id();
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- Only active items, scoped to the caller's own tenant -- shop_products
-- carries tenant_id directly, so this can't leak another village's
-- catalogue even if called with an arbitrary shop_id.
CREATE FUNCTION get_business_catalogue(p_shop_id uuid) RETURNS TABLE (
  id uuid, name varchar, name_ur varchar, unit_price_pkr numeric, unit varchar, quantity_on_hand numeric
) AS $$
  SELECT p.id, p.name, p.name_ur, p.unit_price_pkr, p.unit, p.quantity_on_hand
  FROM shop_products p
  WHERE p.shop_id = p_shop_id AND p.tenant_id = my_tenant_id() AND p.is_active = true
  ORDER BY p.name;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION create_business_profile(uuid, varchar, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION update_business_profile(uuid, varchar, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION list_my_business_profiles() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION get_business_catalogue(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION create_business_profile(uuid, varchar, text) TO authenticated;
GRANT EXECUTE ON FUNCTION update_business_profile(uuid, varchar, text) TO authenticated;
GRANT EXECUTE ON FUNCTION list_my_business_profiles() TO authenticated;
GRANT EXECUTE ON FUNCTION get_business_catalogue(uuid) TO authenticated;
