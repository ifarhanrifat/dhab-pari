-- Plan 5, item 5.3: "Names that say who someone is" (S1, O1).
-- Review: "The staff account is named 'QA Driver Bus One', and the
-- owner is named 'QA Driver Coaster Three', the same as the driver.
-- Rename the QA accounts by role and add an Urdu display name for
-- each fleet."
--
-- Confirmed live: qafleetowner2026 (the real owner account) had
-- full_name 'QA Driver Coaster Three' — identical to the real driver
-- account qadrivercoaster3. qastaffpeshawar (a terminal-staff account)
-- had full_name 'QA Driver Bus One' — identical to the real driver
-- account qadriverbus1. Also found the same class of bug on
-- qalahoreaccountant, full_name 'Machinery Owner QA' (wrong role
-- entirely, not even a naming collision) — fixed alongside the two
-- the review named.

UPDATE portal_users SET full_name = 'QA Fleet Owner One' WHERE id = 'e48c45f4-6345-48df-afba-5b336e3600b2'; -- qafleetowner2026
UPDATE portal_users SET full_name = 'QA Staff Peshawar Counter' WHERE id = 'a3632805-a4f9-44e7-bd5a-fd9f58578ae2'; -- qastaffpeshawar
UPDATE portal_users SET full_name = 'QA Lahore Accountant' WHERE id = '3106f5b2-eab6-4b4c-bb7b-edf0686030f6'; -- qalahoreaccountant

-- Part 2: an Urdu display name per fleet. buses/page.tsx already
-- resolves a fleet's registered name over the driver's own name for
-- "who is running this bus" — extending that with an Urdu variant,
-- following the same nm(name, name_ur) fallback pattern already used
-- for every other bilingual field in this app (origin/destination,
-- city names, etc).
ALTER TABLE fleets ADD COLUMN IF NOT EXISTS name_ur varchar;

UPDATE fleets SET name_ur = 'کیو اے پشاور کراچی کوچز' WHERE id = '0ad2186e-6cd6-4369-81f2-74bda2d30558';
UPDATE fleets SET name_ur = 'کیو اے لاہور ملتان ایکسپریس' WHERE id = '9bfa65e1-ef9f-4384-8179-40bbd56931f2';

CREATE OR REPLACE FUNCTION public.create_my_fleet(p_name character varying, p_name_ur character varying DEFAULT NULL::character varying)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF trim(coalesce(p_name, '')) = '' THEN RAISE EXCEPTION 'Enter a name for your fleet.' USING ERRCODE = 'P0001'; END IF;
  INSERT INTO fleets (owning_portal_user_id, name, name_ur) VALUES (v_portal_user_id, trim(p_name), NULLIF(trim(coalesce(p_name_ur, '')), '')) RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$
;

-- Expose the fleet's Urdu name alongside service_name/service_logo_url
-- wherever a trip card resolves "who is running this bus", so the
-- client's existing nm(en, ur) helper can pick it up the same way it
-- already picks origin_ur/destination_ur.
CREATE OR REPLACE FUNCTION public.routes_to_destination(p_city_name text, p_travel_date date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_date date := COALESCE(p_travel_date, (now() AT TIME ZONE 'Asia/Karachi')::date); v_dow int;
BEGIN
  v_dow := extract(dow FROM v_date)::int;
  RETURN (
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'id', r.id, 'origin', r.origin, 'origin_ur', r.origin_ur, 'destination', r.destination, 'destination_ur', r.destination_ur,
      'fare_per_seat_pkr', COALESCE(route_headline_fare_per_seat(r), r.fare_per_seat_pkr), 'vehicle_id', r.vehicle_id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type,
      'vehicle_number', v.vehicle_number, 'route_duration_min', r.route_duration_min,
      'service_name', COALESCE(f.name, v.owner_name), 'service_name_ur', f.name_ur, 'service_logo_url', COALESCE(f.logo_url, v.logo_url),
      'departure_time', r.departure_time, 'return_departure_time', r.return_departure_time, 'is_two_way', r.is_two_way,
      'classification', r.classification, 'is_monthly_fixed', r.is_monthly_fixed, 'is_sleeper', v.is_sleeper,
      'total_seats', coalesce(r.seat_override, v.total_seats),
      'seats_available', route_seats_available(r.id, v_date)
    ) ORDER BY r.departure_time ASC NULLS LAST), '[]'::jsonb)
    FROM vehicle_routes r
    JOIN vehicles v ON v.id = r.vehicle_id
    LEFT JOIN fleets f ON f.id = v.fleet_id
    WHERE r.is_active = true AND r.destination ILIKE '%' || p_city_name || '%'
      AND v_dow = ANY(r.days_of_week)
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.browse_open_trip_offers(p_city_key text, p_travel_date date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', o.id, 'vehicle_id', o.vehicle_id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
    'service_name', COALESCE(f.name, v.owner_name), 'service_name_ur', f.name_ur, 'service_logo_url', COALESCE(f.logo_url, v.logo_url),
    'avg_rating', (SELECT round(avg(r.stars)::numeric, 1) FROM ratings r WHERE r.target_party_type = 'vehicle' AND r.target_party_id = v.id),
    'origin', o.origin, 'origin_ur', o.origin_ur, 'destination', o.destination, 'destination_ur', o.destination_ur,
    'classification', o.classification, 'travel_date', o.travel_date, 'departure_time_estimate', o.departure_time_estimate,
    'seats_available', o.seats_available, 'listed_fare_per_seat_pkr', o.listed_fare_per_seat_pkr, 'trip_type', o.trip_type,
    'source', CASE WHEN aqe.id IS NOT NULL THEN 'adda' ELSE 'shared' END,
    'adda_name', a.name, 'adda_name_ur', a.name_ur, 'queue_position', aqe.position
  ) ORDER BY o.travel_date ASC, o.departure_time_estimate ASC NULLS LAST), '[]'::jsonb)
  FROM vehicle_trip_offers o
  JOIN vehicles v ON v.id = o.vehicle_id
  LEFT JOIN fleets f ON f.id = v.fleet_id
  LEFT JOIN adda_queue_entries aqe ON aqe.trip_offer_id = o.id AND aqe.status IN ('waiting', 'current')
  LEFT JOIN addas a ON a.id = aqe.adda_id
  WHERE o.status = 'open' AND o.seats_available > 0
    AND o.travel_date = COALESCE(p_travel_date, o.travel_date)
    AND o.travel_date >= (now() AT TIME ZONE 'Asia/Karachi')::date
    AND lower(trim(o.destination)) = lower(trim(p_city_key));
$function$
;
