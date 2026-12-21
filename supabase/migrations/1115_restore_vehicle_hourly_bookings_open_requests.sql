-- Security/money bug (Batch 3): vehicle_hourly_bookings' WHERE clause
-- is just `b.vehicle_id = p_vehicle_id` live — migration 813 silently
-- dropped 787's second branch (`OR (b.vehicle_id IS NULL AND b.status
-- = 'requested' AND b.rental_tier = v_tier AND ...)`), which is how
-- an UNASSIGNED, broadcast hourly request (no specific vehicle yet,
-- matching a vehicle's own tier/year) ever becomes visible to an
-- eligible driver to accept in the first place. 813 only meant to add
-- the new overtime/pause fields (hourly_rate_pkr, overage_per_km_pkr,
-- overtime_minutes, overtime_amount_pkr, paused_at, paused_minutes)
-- — its own replace just reused a narrower field list and WHERE
-- clause than 787's current body, the same "didn't grep the current
-- definition first" mistake flagged elsewhere in this review.
--
-- Restores 787's full field list, declarations, and WHERE clause
-- (including the open-broadcast-request branch), with 813's new
-- fields layered on top — nothing from 813 is reverted.

CREATE OR REPLACE FUNCTION public.vehicle_hourly_bookings(p_vehicle_id uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb; v_tier varchar; v_year int; v_tenant uuid;
BEGIN
  IF NOT (COALESCE(current_admin_permission('manage_parties'), false) OR EXISTS (SELECT 1 FROM vehicles v WHERE v.id = p_vehicle_id AND v.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  SELECT rental_tier, model_year, tenant_id INTO v_tier, v_year, v_tenant FROM vehicles WHERE id = p_vehicle_id;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', b.id, 'hours', b.hours, 'status', b.status, 'pickup_address', b.pickup_address, 'pickup_lat', b.pickup_lat, 'pickup_lng', b.pickup_lng, 'decline_reason', b.decline_reason,
    'destination_address', b.destination_address, 'is_outstation', b.is_outstation, 'vehicle_id', b.vehicle_id,
    'base_amount_pkr', b.base_amount_pkr, 'total_amount_pkr', b.total_amount_pkr, 'distance_km', b.distance_km,
    'included_km', b.included_km, 'overage_km', b.overage_km, 'overage_amount_pkr', b.overage_amount_pkr,
    'requested_at', b.requested_at, 'started_at', b.started_at, 'ended_at', b.ended_at, 'status_confirmed', b.status_confirmed,
    'notes', b.notes, 'payment_method', b.payment_method,
    'customer_portal_user_id', pu.id, 'customer_name', pu.full_name, 'customer_mobile', pu.mobile, 'customer_trust', portal_user_trust(pu.id)
  ) || jsonb_build_object(
    'hourly_rate_pkr', b.hourly_rate_pkr, 'overage_per_km_pkr', b.overage_per_km_pkr,
    'overtime_minutes', b.overtime_minutes, 'overtime_amount_pkr', b.overtime_amount_pkr,
    'paused_at', b.paused_at, 'paused_minutes', b.paused_minutes
  ) ORDER BY b.requested_at DESC), '[]'::jsonb) INTO v_result
  FROM hourly_bookings b JOIN portal_users pu ON pu.id = b.portal_user_id
  WHERE b.vehicle_id = p_vehicle_id
    OR (
      b.vehicle_id IS NULL AND b.status = 'requested' AND b.rental_tier = v_tier AND v_tier IS NOT NULL
      AND (
        b.preferred_year IS NULL OR v_year = b.preferred_year
        OR NOT EXISTS (SELECT 1 FROM vehicles v2 WHERE v2.rental_tier = b.rental_tier AND v2.is_active AND v2.offers_hourly AND v2.tenant_id = v_tenant AND v2.model_year = b.preferred_year)
      )
    );
  RETURN v_result;
END;
$function$;
