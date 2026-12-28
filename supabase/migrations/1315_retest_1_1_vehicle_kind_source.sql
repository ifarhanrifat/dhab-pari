-- Retest fix order, item 1.1 (launch blocker): "Riders can't book any
-- QA bus online." RouteDetailPanel.tsx reads vehicle_kind with a
-- direct anon/authenticated client-side select on vehicle_categories,
-- RLS-scoped to tenant_id = COALESCE(request_tenant_id(), my_tenant_id(),
-- <default tenant>) (707). request_tenant_id() reads the x-tenant-id
-- header proxy.ts sets on server-rendered requests -- a client-side
-- browser call straight to Supabase never carries it, and an
-- anonymous rider has no my_tenant_id() either, so this select
-- silently falls through to the hardcoded default tenant and returns
-- no row whenever the vehicle's real tenant differs from that
-- default. isSeatNumbered then stays false and SeatPickerField never
-- renders, while place_ride_booking (1309) still demands seat numbers
-- server-side for vehicle_kind = 'van' (reading vehicle_categories
-- itself, as SECURITY DEFINER, with no RLS at all) -- so Book always
-- fails with "Pick exactly 1 seat(s)." on any such route.
--
-- Fix per the order: get the kind from the same source the server
-- uses, not a second independent client-side lookup. New, minimal,
-- single-purpose function -- no signature to collide with, no
-- existing caller to break. Public, non-sensitive data (a vehicle's
-- own category classification), same no-explicit-grant pattern as
-- vehicle_public_profile (1206): SECURITY DEFINER bypasses RLS, and a
-- newly created function is PUBLIC-executable by default unless
-- explicitly revoked, which this project only does for sensitive data.
CREATE OR REPLACE FUNCTION public.vehicle_kind_for_booking(p_vehicle_id uuid)
RETURNS varchar
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
  SELECT vc.vehicle_kind FROM vehicles v JOIN vehicle_categories vc ON vc.id = v.category_id WHERE v.id = p_vehicle_id;
$$;
