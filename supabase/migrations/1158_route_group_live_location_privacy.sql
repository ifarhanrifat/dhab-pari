-- Applied live and verified 2026-12-23.
--
-- Real privacy gap found while building job 5 (rider live tracking,
-- 1157): the permanent Route Group shares the driver's (and any
-- sharing rider's) live location with every rider who has EVER booked
-- the route — is_route_member() never expires, so someone from a trip
-- months ago can still open the group and see today's live bus. Chat
-- and membership staying permanent was a real, explicit earlier ask;
-- live location was never meant to be part of that permanence.
--
-- Decision: live location (both the route_live_locations table read
-- and route_group_detail's own live_locations field) is now limited to
-- riders who currently hold a confirmed seat (seat_accepted_at set,
-- status announced/confirmed) on the trip actually running right now —
-- same route, same direction as their own booking, same travel_date as
-- the active run. Past riders keep the group's chat and roster, just
-- lose the map/location. Drivers, co-drivers, the owner and fleet staff
-- are unaffected — is_route_owner already covers the vehicle's own
-- driver, the fleet owner, and any fleet_staff row (can_manage_vehicle
-- has no role filter), and is_route_operator covers co-drivers and an
-- active same-day substitute; both stay in the allow list exactly as
-- they already were via is_route_member.
--
-- Two things change:
--   1. New helper can_view_route_live_location(route_id) — the shared
--      gate both of the below now use.
--   2. route_live_locations' own RLS SELECT policy
--      (route_live_locations_member_read) — this is the actual
--      security boundary (any authenticated client can query a table
--      directly over PostgREST), not just this RPC.
--   3. route_group_detail(route_id) — only its live_locations field's
--      gate changes from is_member to the new helper; every other
--      field (chat, roster, participants list, sharing_location flags)
--      is untouched, so past members keep everything except the map.

CREATE OR REPLACE FUNCTION public.can_view_route_live_location(p_route_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT is_route_owner(p_route_id) OR is_route_operator(p_route_id) OR EXISTS (
    SELECT 1 FROM ride_bookings rb
    JOIN route_runs rr ON rr.route_id = rb.route_id AND rr.direction = COALESCE(rb.direction, 'outbound') AND rr.ended_at IS NULL
      AND (rr.started_at AT TIME ZONE 'Asia/Karachi')::date = rb.travel_date
    WHERE rb.route_id = p_route_id AND rb.portal_user_id = current_portal_user_id()
      AND rb.seat_accepted_at IS NOT NULL AND rb.status IN ('announced', 'confirmed') AND rb.dropped_off_at IS NULL
  );
$function$;
REVOKE ALL ON FUNCTION public.can_view_route_live_location(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_view_route_live_location(uuid) TO authenticated;

DROP POLICY IF EXISTS route_live_locations_member_read ON public.route_live_locations;
CREATE POLICY route_live_locations_member_read ON public.route_live_locations
  FOR SELECT TO authenticated USING (can_view_route_live_location(route_id));

CREATE OR REPLACE FUNCTION public.route_group_detail(p_route_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_is_owner boolean := is_route_owner(p_route_id);
  v_can_run_ride boolean := is_route_operator(p_route_id);
  v_is_member boolean := is_route_member(p_route_id);
  v_can_view_location boolean := can_view_route_live_location(p_route_id);
  v_sharing boolean := false;
  v_owner_portal_user_id uuid;
  v_route vehicle_routes%ROWTYPE;
  v_active_run route_runs%ROWTYPE;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_pending_booking jsonb;
  v_my_booking jsonb;
  v_today_delay jsonb;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  SELECT v.portal_user_id INTO v_owner_portal_user_id FROM vehicles v WHERE v.id = v_route.vehicle_id;
  SELECT * INTO v_active_run FROM route_runs WHERE route_id = p_route_id AND ended_at IS NULL ORDER BY started_at DESC LIMIT 1;

  IF v_is_member THEN
    SELECT sharing_location INTO v_sharing FROM route_participants WHERE route_id = p_route_id AND portal_user_id = v_portal_user_id;
  ELSE
    SELECT jsonb_build_object('booking_id', rb.id, 'travel_date', rb.travel_date, 'seats', rb.seats)
    INTO v_pending_booking
    FROM ride_bookings rb
    WHERE rb.route_id = p_route_id AND rb.portal_user_id = v_portal_user_id
      AND rb.status = 'announced' AND rb.seat_accepted_at IS NULL AND rb.dropped_off_at IS NULL
    ORDER BY rb.created_at DESC LIMIT 1;
  END IF;

  SELECT jsonb_build_object('booking_id', rb.id, 'travel_date', rb.travel_date, 'seat_accepted_at', rb.seat_accepted_at, 'boarded_at', rb.boarded_at, 'dropped_off_at', rb.dropped_off_at)
  INTO v_my_booking
  FROM ride_bookings rb
  WHERE rb.route_id = p_route_id AND rb.portal_user_id = v_portal_user_id AND rb.status = 'announced'
  ORDER BY (rb.dropped_off_at IS NULL) DESC, (rb.travel_date = v_today) DESC, rb.travel_date DESC, rb.created_at DESC LIMIT 1;

  SELECT jsonb_build_object('delay_minutes', d.delay_minutes, 'note', d.note, 'auto_detected', d.auto_detected, 'direction', d.direction)
  INTO v_today_delay
  FROM route_day_delays d
  WHERE d.route_id = p_route_id AND d.travel_date = v_today
  ORDER BY (v_active_run.id IS NOT NULL AND d.direction = v_active_run.direction) DESC LIMIT 1;

  RETURN jsonb_build_object(
    'is_owner', v_is_owner,
    'can_run_ride', v_can_run_ride,
    'is_member', v_is_member,
    'pending_seat_booking', v_pending_booking,
    'my_booking', v_my_booking,
    'today_delay', v_today_delay,
    'sharing_location', coalesce(v_sharing, false),
    'owner_portal_user_id', v_owner_portal_user_id,
    'route_path', v_route.route_path,
    'route_duration_min', v_route.route_duration_min,
    'is_two_way', v_route.is_two_way,
    'return_wait_minutes', v_route.return_wait_minutes,
    'return_seats_available_today', CASE WHEN v_route.is_two_way THEN return_seats_available(p_route_id, v_today) ELSE NULL END,
    'active_run', CASE WHEN v_active_run.id IS NOT NULL THEN jsonb_build_object('id', v_active_run.id, 'started_at', v_active_run.started_at, 'direction', v_active_run.direction, 'outbound_arrived_at', v_active_run.outbound_arrived_at) ELSE NULL END,
    'todays_runs', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'direction', direction, 'started_at', started_at, 'ended_at', ended_at) ORDER BY started_at), '[]'::jsonb)
      FROM route_runs WHERE route_id = p_route_id
        AND ((started_at AT TIME ZONE 'Asia/Karachi')::date = v_today
          OR (ended_at IS NOT NULL AND (ended_at AT TIME ZONE 'Asia/Karachi')::date = v_today))),
    'stops', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', s.id, 'label', s.label, 'label_ur', s.label_ur, 'lat', s.lat, 'lng', s.lng) ORDER BY s.stop_order), '[]'::jsonb) FROM route_stops s WHERE s.route_id = p_route_id),
    'roster_today', CASE WHEN v_is_owner THEN (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'subscription_id', rs.id, 'name', pu.full_name,
        'on_leave_today', EXISTS (SELECT 1 FROM route_subscription_leave_days ld WHERE ld.subscription_id = rs.id AND ld.leave_date = v_today),
        'present', COALESCE((SELECT present FROM route_run_attendance ra WHERE ra.subscription_id = rs.id AND ra.run_date = v_today),
          NOT EXISTS (SELECT 1 FROM route_subscription_leave_days ld WHERE ld.subscription_id = rs.id AND ld.leave_date = v_today))
      ) ORDER BY rs.applied_at), '[]'::jsonb)
      FROM route_subscriptions rs JOIN portal_users pu ON pu.id = rs.portal_user_id
      WHERE rs.route_id = p_route_id AND rs.status IN ('active', 'pending_cancellation')
    ) ELSE '[]'::jsonb END,
    'pending_seat_requests', CASE WHEN v_is_owner THEN route_pending_seat_requests(p_route_id) ELSE '[]'::jsonb END,
    'pending_monthly_applications', CASE WHEN v_is_owner THEN (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'id', rs.id, 'name', pu.full_name, 'monthly_fee_pkr', rs.monthly_fee_pkr, 'stop_label', rst.label, 'applied_at', rs.applied_at,
        'deposit_pkr', rsc.amount_pkr, 'proof_url', rsc.proof_url, 'payment_method', rsc.payment_method
      ) ORDER BY rs.applied_at), '[]'::jsonb)
      FROM route_subscriptions rs JOIN portal_users pu ON pu.id = rs.portal_user_id
        LEFT JOIN route_stops rst ON rst.id = rs.board_stop_id
        LEFT JOIN route_subscription_charges rsc ON rsc.subscription_id = rs.id AND rsc.status = 'due'
      WHERE rs.route_id = p_route_id AND rs.status = 'pending'
    ) ELSE '[]'::jsonb END,
    'todays_outbound_bookings', CASE WHEN v_is_owner THEN (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'booking_id', rb.id, 'name', pu.full_name, 'seats', rb.seats,
        'offboarded', EXISTS (SELECT 1 FROM route_run_offboards o WHERE o.ride_booking_id = rb.id)
      ) ORDER BY rb.created_at), '[]'::jsonb)
      FROM ride_bookings rb JOIN portal_users pu ON pu.id = rb.portal_user_id
      WHERE rb.route_id = p_route_id AND rb.travel_date = v_today AND rb.direction = 'outbound' AND rb.status IN ('announced', 'confirmed')
    ) ELSE '[]'::jsonb END,
    'participants', CASE WHEN v_is_member THEN (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'portal_user_id', pu.id, 'name', pu.full_name, 'sharing_location', rp.sharing_location
      ) ORDER BY rp.joined_at), '[]'::jsonb)
      FROM route_participants rp JOIN portal_users pu ON pu.id = rp.portal_user_id
      WHERE rp.route_id = p_route_id AND rp.is_active = true
    ) ELSE '[]'::jsonb END,
    'messages', CASE WHEN v_is_member THEN (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'id', m.id, 'sender_portal_user_id', m.sender_portal_user_id, 'sender_name', pu.full_name,
        'is_own', m.sender_portal_user_id = v_portal_user_id, 'body', m.body, 'created_at', m.created_at
      ) ORDER BY m.created_at), '[]'::jsonb)
      FROM route_chat_messages m JOIN portal_users pu ON pu.id = m.sender_portal_user_id
      WHERE m.route_id = p_route_id
    ) ELSE '[]'::jsonb END,
    'live_locations', CASE WHEN v_can_view_location THEN (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'portal_user_id', pu.id, 'name', pu.full_name, 'is_own', rl.portal_user_id = v_portal_user_id,
        'is_owner', rl.portal_user_id = v_owner_portal_user_id,
        'lat', rl.lat, 'lng', rl.lng, 'updated_at', rl.updated_at
      )), '[]'::jsonb)
      FROM route_live_locations rl JOIN portal_users pu ON pu.id = rl.portal_user_id
      WHERE rl.route_id = p_route_id
    ) ELSE '[]'::jsonb END
  );
END;
$function$;
REVOKE ALL ON FUNCTION public.route_group_detail(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.route_group_detail(uuid) TO authenticated;
