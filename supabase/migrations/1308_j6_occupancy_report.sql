-- Migration 1308, Part J item 6 (overnight order Dec 28, "New features"
-- list): "occupancy % reports and rider refund-status lookup".
--
-- Rider refund-status lookup already exists in full — the no-account
-- ticket+mobile lookup page (F2, Dec 27 fix order) already surfaces
-- refund_pct/refund_amount_pkr/cancellation_reason for a cancelled
-- booking and refund_pct_if_cancelled_now for a still-confirmed one.
-- Nothing to add there.
--
-- Occupancy reporting was explicitly scoped OUT of fleet/reports/page.tsx
-- before (2026-11-18 comment on that page: "no real fleet-wide
-- occupancy aggregate exists ... faking those cards would show a report
-- with nothing real behind it"). Real seats-booked data exists in both
-- ride_bookings and manual_ride_bookings, and route_seats_available
-- (1305, true-latest) already establishes exactly which statuses count
-- as occupying a seat (announced/confirmed/reserved_unpaid online,
-- confirmed manual) and the real per-date seat total
-- (route_effective_seats_for_date) — this report reuses both, so it's
-- now a real aggregate, not an invented one.
--
-- Scoped like fleet_booking_summary (871/1136): owner-or-accountant
-- only, excludes monthly-fixed routes (a fixed subscriber base makes
-- per-day occupancy a different, less meaningful question than a
-- plain per-seat route), one row per route per day in range.

CREATE OR REPLACE FUNCTION public.fleet_occupancy_report(p_fleet_id uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_result jsonb;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this report.' USING ERRCODE = 'P0001';
  END IF;

  WITH days AS (
    SELECT generate_series(p_from, p_to, interval '1 day')::date AS travel_date
  ),
  active_routes AS (
    SELECT vr.id AS route_id, vr.origin, vr.origin_ur, vr.destination, vr.destination_ur, vr.days_of_week, vr.one_off_date
    FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id
    WHERE v.fleet_id = p_fleet_id AND vr.is_active AND NOT vr.is_monthly_fixed
  ),
  route_days AS (
    SELECT r.route_id, r.origin, r.origin_ur, r.destination, r.destination_ur, d.travel_date
    FROM active_routes r CROSS JOIN days d
    WHERE (r.one_off_date IS NOT NULL AND r.one_off_date = d.travel_date)
       OR (r.one_off_date IS NULL AND extract(dow FROM d.travel_date)::int = ANY(r.days_of_week))
  ),
  booked AS (
    SELECT rb.route_id, rb.travel_date, SUM(rb.seats)::int AS cnt
    FROM ride_bookings rb JOIN active_routes r ON r.route_id = rb.route_id
    WHERE rb.direction = 'outbound' AND rb.travel_date BETWEEN p_from AND p_to AND rb.status IN ('announced', 'confirmed', 'reserved_unpaid')
    GROUP BY rb.route_id, rb.travel_date
  ),
  manual AS (
    SELECT mb.route_id, mb.travel_date, SUM(mb.seats)::int AS cnt
    FROM manual_ride_bookings mb JOIN active_routes r ON r.route_id = mb.route_id
    WHERE mb.direction = 'outbound' AND mb.travel_date BETWEEN p_from AND p_to AND mb.status = 'confirmed'
    GROUP BY mb.route_id, mb.travel_date
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'route_id', rd.route_id, 'origin', rd.origin, 'origin_ur', rd.origin_ur, 'destination', rd.destination, 'destination_ur', rd.destination_ur,
    'travel_date', rd.travel_date, 'total_seats', route_effective_seats_for_date(rd.route_id, rd.travel_date),
    'booked_seats', COALESCE(b.cnt, 0) + COALESCE(m.cnt, 0),
    'occupancy_pct', CASE WHEN route_effective_seats_for_date(rd.route_id, rd.travel_date) > 0
      THEN round(100.0 * (COALESCE(b.cnt, 0) + COALESCE(m.cnt, 0)) / route_effective_seats_for_date(rd.route_id, rd.travel_date), 1)
      ELSE NULL END
  ) ORDER BY rd.travel_date, rd.origin), '[]'::jsonb) INTO v_result
  FROM route_days rd
  LEFT JOIN booked b ON b.route_id = rd.route_id AND b.travel_date = rd.travel_date
  LEFT JOIN manual m ON m.route_id = rd.route_id AND m.travel_date = rd.travel_date;

  RETURN v_result;
END;
$$;
REVOKE ALL ON FUNCTION fleet_occupancy_report(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION fleet_occupancy_report(uuid, date, date) TO authenticated;
