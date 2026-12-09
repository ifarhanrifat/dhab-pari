-- Real gap, reported live: once a booker sends wedding requests out to
-- several hand-picked vehicles (status 'collecting'), there was no way
-- to drop or swap ONE of them -- the only existing action was
-- cancel_shadi_event (478), which kills the whole booking, every
-- vehicle, not just one. withdraw_shadi_request/invite_shadi_replacement
-- (481) don't help here either: those are driver-initiated, and only
-- ever apply to an already-'accepted' request on an already-'confirmed'
-- event -- a still-pending ('requested') row before any driver has
-- responded has no equivalent.
--
-- Also per the user's own framing ("replace button rather than cancel
-- button"): a bare cancel just leaves a gap the booker then has to
-- separately fill via "Invite Another Vehicle". Building both a plain
-- remove and a combined replace (cancel old + invite new in one step)
-- so swapping a pending vehicle for a different one doesn't need two
-- separate actions.
--
-- Deliberately NOT reusing replaces_request_id/invite_shadi_replacement
-- for this -- that column/function exist specifically to transfer a
-- *reserved advance_share_pkr* from a withdrawn-after-confirmation slot,
-- which doesn't exist yet at the pending/collecting stage (confirm_
-- shadi_advance hasn't run). This stays a plain cancel + plain insert.

CREATE OR REPLACE FUNCTION cancel_shadi_vehicle_request(p_request_id uuid) RETURNS void AS $$
DECLARE r shadi_vehicle_requests%ROWTYPE; e shadi_events%ROWTYPE;
BEGIN
  SELECT * INTO r FROM shadi_vehicle_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO e FROM shadi_events WHERE id = r.event_id FOR UPDATE;
  IF e.portal_user_id <> current_portal_user_id() THEN RAISE EXCEPTION 'This is not your booking.' USING ERRCODE = 'P0001'; END IF;
  IF e.status <> 'collecting' THEN RAISE EXCEPTION 'This booking is no longer collecting responses.' USING ERRCODE = 'P0001'; END IF;
  IF r.status <> 'requested' THEN RAISE EXCEPTION 'This request has already been responded to.' USING ERRCODE = 'P0001'; END IF;

  UPDATE shadi_vehicle_requests SET status = 'cancelled' WHERE id = p_request_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION cancel_shadi_vehicle_request(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION cancel_shadi_vehicle_request(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION replace_shadi_vehicle_request(p_old_request_id uuid, p_new_vehicle_id uuid) RETURNS uuid AS $$
DECLARE r shadi_vehicle_requests%ROWTYPE; e shadi_events%ROWTYPE; v vehicles%ROWTYPE; v_request_id uuid;
BEGIN
  SELECT * INTO r FROM shadi_vehicle_requests WHERE id = p_old_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO e FROM shadi_events WHERE id = r.event_id FOR UPDATE;
  IF e.portal_user_id <> current_portal_user_id() THEN RAISE EXCEPTION 'This is not your booking.' USING ERRCODE = 'P0001'; END IF;
  IF e.status <> 'collecting' THEN RAISE EXCEPTION 'This booking is no longer collecting responses.' USING ERRCODE = 'P0001'; END IF;
  IF r.status <> 'requested' THEN RAISE EXCEPTION 'This request has already been responded to.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v FROM vehicles WHERE id = p_new_vehicle_id AND is_active AND offers_shadi;
  IF NOT FOUND OR v.shadi_full_day_rate_pkr IS NULL THEN RAISE EXCEPTION 'This vehicle is not available for wedding booking.' USING ERRCODE = 'P0001'; END IF;
  IF v.portal_user_id = e.portal_user_id THEN RAISE EXCEPTION 'You cannot book your own vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM shadi_vehicle_requests WHERE event_id = e.id AND vehicle_id = p_new_vehicle_id AND id <> p_old_request_id) THEN
    RAISE EXCEPTION 'This vehicle has already been asked for this event.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE shadi_vehicle_requests SET status = 'cancelled' WHERE id = p_old_request_id;

  INSERT INTO shadi_vehicle_requests (event_id, vehicle_id, full_day_rate_pkr) VALUES (e.id, p_new_vehicle_id, v.shadi_full_day_rate_pkr)
  RETURNING id INTO v_request_id;

  IF v.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v.portal_user_id, 'shadi_request_received', 'Wedding booking request',
      'For ' || to_char(e.event_date, 'DD Mon YYYY') || ' — Rs ' || round(v.shadi_full_day_rate_pkr) || ' full day', '/portal/my-vehicle/shadi');
  END IF;
  RETURN v_request_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION replace_shadi_vehicle_request(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION replace_shadi_vehicle_request(uuid, uuid) TO authenticated;
