-- Part D remainder (Dec 28 continuation order): seat layout as a real
-- structured field on the add-bus form, a tracker-certificate document
-- type, and a 15-day-before PUSH reminder layered on top of the
-- existing 30-day in-app alert (881/1306).
--
-- create_fleet_vehicle_direct true-latest body is 987 (confirmed via
-- `grep -rliE 'create (or replace )?function (public\.)?create_fleet_vehicle_direct\b' | xargs -n1 basename | sort -n`,
-- the corrected methodology from earlier tonight). Reproduced in full
-- below with one new trailing param -- CREATE OR REPLACE, same
-- signature plus one new DEFAULT-NULL param, so no DROP FUNCTION and no
-- grants regression (1286 rule doesn't trigger).

ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS seat_layout varchar CHECK (seat_layout IN ('2+2', '2+1', 'sleeper'));

CREATE OR REPLACE FUNCTION create_fleet_vehicle_direct(
  p_fleet_id uuid, p_category_id uuid, p_model varchar DEFAULT NULL, p_color varchar DEFAULT NULL,
  p_vehicle_number varchar DEFAULT NULL, p_total_seats int DEFAULT 0, p_has_ac boolean DEFAULT false,
  p_model_year int DEFAULT NULL, p_primary_driver_fleet_staff_id uuid DEFAULT NULL,
  p_offers_machinery boolean DEFAULT false, p_machinery_hourly_rate_pkr decimal DEFAULT NULL,
  p_machinery_min_hours int DEFAULT NULL, p_machinery_mobilization_fee_pkr decimal DEFAULT NULL,
  p_offers_tractor boolean DEFAULT false, p_offers_loader boolean DEFAULT false, p_loader_trip_rate_pkr decimal DEFAULT NULL,
  p_seat_layout varchar DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_portal_user_id uuid := current_portal_user_id(); v_driver_portal_user_id uuid; v_owner_name varchar;
  v_vehicle_type varchar; v_category_key varchar; v_is_machinery_kind boolean; v_id uuid; v_commission_mode varchar;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = v_portal_user_id) THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT name, key INTO v_vehicle_type, v_category_key FROM vehicle_categories WHERE id = p_category_id;
  IF v_vehicle_type IS NULL THEN RAISE EXCEPTION 'Unknown vehicle category.' USING ERRCODE = 'P0001'; END IF;
  v_is_machinery_kind := v_category_key IN ('machinery', 'tractor', 'loader');

  IF v_is_machinery_kind THEN
    p_total_seats := 1;
  ELSIF p_total_seats IS NULL OR p_total_seats <= 0 THEN
    RAISE EXCEPTION 'Enter a real seat count.' USING ERRCODE = 'P0001';
  END IF;
  IF p_model_year IS NOT NULL AND (p_model_year < 1980 OR p_model_year > extract(year FROM now())::int + 1) THEN
    RAISE EXCEPTION 'Enter a real model year.' USING ERRCODE = 'P0001';
  END IF;
  IF v_is_machinery_kind AND p_offers_machinery AND (p_machinery_hourly_rate_pkr IS NULL OR p_machinery_hourly_rate_pkr <= 0) THEN
    RAISE EXCEPTION 'Enter an hourly rate for this machine.' USING ERRCODE = 'P0001';
  END IF;
  IF v_is_machinery_kind AND p_offers_loader AND (p_loader_trip_rate_pkr IS NULL OR p_loader_trip_rate_pkr <= 0) THEN
    RAISE EXCEPTION 'Enter a per-trip rate for this loader.' USING ERRCODE = 'P0001';
  END IF;

  -- D (Dec 28 continuation): a bus/coaster's seating can't be told
  -- apart from total_seats alone (a 30-seat coach could be ordinary
  -- 2+1 business class or a 30-berth sleeper) -- same reasoning
  -- migration 861 already used for the is_sleeper flag, now a real
  -- required field at creation time instead of an optional later edit.
  IF v_vehicle_type IN ('Bus', 'Coaster') THEN
    IF p_seat_layout IS NULL OR p_seat_layout NOT IN ('2+2', '2+1', 'sleeper') THEN
      RAISE EXCEPTION 'Pick a seat layout for this bus.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  v_driver_portal_user_id := NULL;
  IF p_primary_driver_fleet_staff_id IS NOT NULL THEN
    SELECT fs.portal_user_id INTO v_driver_portal_user_id FROM fleet_staff fs WHERE fs.id = p_primary_driver_fleet_staff_id AND fs.fleet_id = p_fleet_id AND fs.role = 'driver';
    IF v_driver_portal_user_id IS NULL THEN RAISE EXCEPTION 'That driver is not part of this fleet.' USING ERRCODE = 'P0001'; END IF;
  END IF;

  SELECT full_name INTO v_owner_name FROM portal_users WHERE id = v_portal_user_id;

  v_commission_mode := CASE WHEN v_is_machinery_kind THEN 'per_order' ELSE 'monthly_lumpsum' END;

  INSERT INTO vehicles (
    owner_name, vehicle_type, vehicle_number, total_seats, portal_user_id, fleet_id, category_id, model, color, has_ac, model_year, commission_mode,
    offers_machinery, machinery_hourly_rate_pkr, machinery_min_hours, machinery_mobilization_fee_pkr, offers_tractor, offers_loader, loader_trip_rate_pkr,
    seat_layout, is_sleeper
  )
  VALUES (
    v_owner_name, v_vehicle_type, nullif(trim(coalesce(p_vehicle_number, '')), ''), p_total_seats, v_driver_portal_user_id, p_fleet_id, p_category_id,
    nullif(trim(coalesce(p_model, '')), ''), nullif(trim(coalesce(p_color, '')), ''), p_has_ac, p_model_year, v_commission_mode,
    v_is_machinery_kind AND p_offers_machinery, p_machinery_hourly_rate_pkr, p_machinery_min_hours, p_machinery_mobilization_fee_pkr,
    v_is_machinery_kind AND p_offers_tractor, v_is_machinery_kind AND p_offers_loader, p_loader_trip_rate_pkr,
    p_seat_layout, COALESCE(p_seat_layout = 'sleeper', false)
  )
  RETURNING id INTO v_id;

  PERFORM log_fleet_action(p_fleet_id, 'vehicle_added', jsonb_build_object('vehicle_id', v_id, 'vehicle_number', p_vehicle_number));
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION create_fleet_vehicle_direct(uuid, uuid, varchar, varchar, varchar, int, boolean, int, uuid, boolean, decimal, int, decimal, boolean, boolean, decimal, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION create_fleet_vehicle_direct(uuid, uuid, varchar, varchar, varchar, int, boolean, int, uuid, boolean, decimal, int, decimal, boolean, boolean, decimal, varchar) TO authenticated;

-- Also settable later via the existing catalog-prefs RPC (861's own
-- precedent), for a bus that was added before this field existed.
CREATE OR REPLACE FUNCTION set_vehicle_catalog_prefs(
  p_vehicle_id uuid, p_color text, p_model text, p_has_ac boolean, p_offers_hourly boolean, p_offers_shadi boolean,
  p_offers_rental boolean DEFAULT NULL::boolean, p_shadi_vehicle_class character varying DEFAULT NULL::character varying,
  p_rental_tier character varying DEFAULT NULL::character varying, p_model_year int DEFAULT NULL,
  p_is_sleeper boolean DEFAULT NULL, p_seat_layout character varying DEFAULT NULL
) RETURNS void AS $$
DECLARE v vehicles%ROWTYPE; v_is_admin boolean; v_tier varchar;
BEGIN
  SELECT * INTO v FROM vehicles WHERE id = p_vehicle_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'This vehicle is not available.' USING ERRCODE = 'P0001'; END IF;
  v_is_admin := COALESCE(current_admin_permission('manage_parties'), false);
  IF NOT (v_is_admin OR v.portal_user_id = current_portal_user_id()) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;

  v_tier := v.rental_tier;
  IF v_is_admin AND p_rental_tier IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM rental_tier_fare_guides g WHERE g.tenant_id = v.tenant_id AND g.tier_key = p_rental_tier) THEN
      RAISE EXCEPTION 'Unknown rental category.' USING ERRCODE = 'P0001';
    END IF;
    v_tier := p_rental_tier;
  END IF;

  IF (p_offers_hourly OR COALESCE(p_offers_rental, false))
     AND (v_tier IS NULL OR NOT EXISTS (SELECT 1 FROM rental_tier_fare_guides g WHERE g.tenant_id = v.tenant_id AND g.tier_key = v_tier)) THEN
    RAISE EXCEPTION 'Ask the committee to set your rental category before turning this on — hourly and rental bookings are matched and priced by that category.' USING ERRCODE = 'P0001';
  END IF;
  IF p_offers_shadi AND v.shadi_full_day_rate_pkr IS NULL THEN
    RAISE EXCEPTION 'Ask the committee to set your full-day wedding rate before turning this on.' USING ERRCODE = 'P0001';
  END IF;
  IF p_shadi_vehicle_class IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM shadi_vehicle_classes WHERE class_key = p_shadi_vehicle_class AND is_active) THEN
      RAISE EXCEPTION 'Unknown vehicle type.' USING ERRCODE = 'P0001';
    END IF;
    IF (p_shadi_vehicle_class = 'hiace' AND v.vehicle_type NOT ILIKE '%hiace%')
      OR (p_shadi_vehicle_class = 'bolan' AND v.vehicle_type NOT ILIKE '%bolan%')
      OR (p_shadi_vehicle_class = 'sedan' AND (v.vehicle_type ILIKE '%hiace%' OR v.vehicle_type ILIKE '%bolan%'))
    THEN
      RAISE EXCEPTION 'This wedding-vehicle category doesn''t match your registered vehicle (%). Ask the committee if you think this is wrong.', v.vehicle_type USING ERRCODE = 'P0001';
    END IF;
  END IF;
  IF p_seat_layout IS NOT NULL AND p_seat_layout NOT IN ('2+2', '2+1', 'sleeper') THEN
    RAISE EXCEPTION 'Unknown seat layout.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE vehicles SET
    color = NULLIF(trim(p_color), ''), model = NULLIF(trim(p_model), ''),
    has_ac = p_has_ac, offers_hourly = p_offers_hourly, offers_shadi = p_offers_shadi,
    offers_rental = COALESCE(p_offers_rental, offers_rental),
    shadi_vehicle_class = CASE WHEN p_shadi_vehicle_class IS NOT NULL THEN p_shadi_vehicle_class ELSE shadi_vehicle_class END,
    rental_tier = v_tier,
    model_year = COALESCE(p_model_year, model_year),
    is_sleeper = COALESCE(p_is_sleeper, is_sleeper),
    seat_layout = COALESCE(p_seat_layout, seat_layout)
  WHERE id = p_vehicle_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Tracker certificate: a real document type alongside route_permit/
-- fitness_certificate/insurance/driver_licence (895 is the true-latest
-- holder of both the table CHECK and the function's own inline list,
-- confirmed via the same grep-and-sort check).
DO $$
DECLARE v_conname text;
BEGIN
  SELECT con.conname INTO v_conname
  FROM pg_constraint con JOIN pg_class rel ON rel.oid = con.conrelid
  WHERE rel.relname = 'vehicle_documents' AND con.contype = 'c' AND pg_get_constraintdef(con.oid) LIKE '%document_type%';
  IF v_conname IS NOT NULL THEN
    EXECUTE format('ALTER TABLE vehicle_documents DROP CONSTRAINT %I', v_conname);
  END IF;
END $$;
ALTER TABLE vehicle_documents ADD CONSTRAINT vehicle_documents_document_type_check
  CHECK (document_type IN ('route_permit', 'fitness_certificate', 'insurance', 'driver_licence', 'tracker_certificate'));

ALTER TABLE vehicle_documents ADD COLUMN IF NOT EXISTS push_reminder_sent_at timestamptz;

CREATE OR REPLACE FUNCTION set_vehicle_document(p_vehicle_id uuid, p_document_type varchar, p_expiry_date date, p_file_url text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_portal_user_id uuid := current_portal_user_id();
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(p_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF p_document_type NOT IN ('route_permit', 'fitness_certificate', 'insurance', 'driver_licence', 'tracker_certificate') THEN
    RAISE EXCEPTION 'Unknown document type.' USING ERRCODE = 'P0001';
  END IF;
  IF p_expiry_date IS NULL THEN RAISE EXCEPTION 'Enter the expiry date.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO vehicle_documents (vehicle_id, document_type, expiry_date, file_url, updated_by_portal_user_id)
  VALUES (p_vehicle_id, p_document_type, p_expiry_date, nullif(trim(coalesce(p_file_url, '')), ''), v_portal_user_id)
  ON CONFLICT (vehicle_id, document_type) DO UPDATE SET
    expiry_date = EXCLUDED.expiry_date,
    file_url = COALESCE(EXCLUDED.file_url, vehicle_documents.file_url),
    updated_by_portal_user_id = EXCLUDED.updated_by_portal_user_id,
    updated_at = now(),
    -- A renewed expiry date needs its own fresh 15-day window --
    -- otherwise a document renewed today would never get a push for
    -- its NEW expiry, since the old one already fired once.
    push_reminder_sent_at = CASE WHEN EXCLUDED.expiry_date IS DISTINCT FROM vehicle_documents.expiry_date THEN NULL ELSE vehicle_documents.push_reminder_sent_at END;
END;
$$;
GRANT EXECUTE ON FUNCTION set_vehicle_document(uuid, varchar, date, text) TO authenticated;

-- New, standalone sweep -- the existing fleet_document_alerts (881/1306)
-- is a pull-based dashboard panel, not a push. A real push notification
-- is just a plain INSERT into portal_notifications: migration 348's
-- trg_dispatch_push_portal trigger fires on every such insert
-- automatically, no separate "send" step needed.
CREATE OR REPLACE FUNCTION public.run_document_expiry_push_reminder() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE r record; rec record;
BEGIN
  FOR r IN
    SELECT vd.id AS doc_id, vd.vehicle_id, vd.document_type, vd.expiry_date, v.owner_name, v.vehicle_number
    FROM vehicle_documents vd JOIN vehicles v ON v.id = vd.vehicle_id
    WHERE vd.expiry_date IS NOT NULL
      AND vd.expiry_date > (now() AT TIME ZONE 'Asia/Karachi')::date
      AND vd.expiry_date <= (now() AT TIME ZONE 'Asia/Karachi')::date + 15
      AND vd.push_reminder_sent_at IS NULL
  LOOP
    FOR rec IN SELECT portal_user_id FROM fleet_payment_recipients(r.vehicle_id) LOOP
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (rec.portal_user_id, 'vehicle_document_expiring_soon',
        'Document expiring soon', 'دستاویز کی میعاد ختم ہونے والی ہے',
        COALESCE(r.vehicle_number, r.owner_name) || '''s ' || r.document_type || ' expires ' || to_char(r.expiry_date, 'DD Mon YYYY') || '.',
        COALESCE(r.vehicle_number, r.owner_name) || ' کی دستاویز ' || to_char(r.expiry_date, 'DD Mon YYYY') || ' کو ختم ہو رہی ہے۔',
        '/portal/fleet/maintenance');
    END LOOP;
    UPDATE vehicle_documents SET push_reminder_sent_at = now() WHERE id = r.doc_id;
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION run_document_expiry_push_reminder() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION run_document_expiry_push_reminder() TO authenticated;

SELECT cron.schedule('document-expiry-push-reminder', '0 */6 * * *', $$SELECT run_document_expiry_push_reminder()$$);
