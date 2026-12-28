-- Dec 29 fix order, A2 (launch blocker): "Counter staff can't sell a
-- ticket." Same root cause as A1 (1336): fleet/bookings/page.tsx (the
-- counter sale form) also reads `vehicles` with two raw client-side
-- selects --
--   .from('vehicles').select('id, total_seats, is_sleeper,
--     vehicle_categories(vehicle_kind)').in('id', vehicleIds)   (batched preload)
--   .from('vehicles').select('total_seats, is_sleeper, category_id,
--     vehicle_categories(vehicle_kind), ladies_seat_numbers')
--     .eq('id', vid).single()                                   (per-vehicle, on route pick)
-- `authenticated` has no GRANT SELECT on vehicles at all (see 1336's
-- header for the full trace), so both 403 silently, `seating`/
-- `seatingById` stay null, SeatPickerField never renders here either,
-- and record_manual_booking gets p_seat_numbers: null for a van-kind
-- vehicle -- the exact same "Pick exactly 1 seat(s)." this form's own
-- staff user hit.
--
-- One function, not two separate single/batch ones: takes an array,
-- the single-vehicle call site just passes a 1-element array and
-- reads the first row. is_van_kind is computed server-side (the join
-- this call site used to do client-side) so there's no nested
-- vehicle_categories shape to unpick on the client. Same curated,
-- non-financial-field, no-explicit-grant convention as
-- vehicle_kind_for_booking (1315) and vehicle_booking_profile (1336).
CREATE OR REPLACE FUNCTION public.vehicle_seating_profile(p_vehicle_ids uuid[])
RETURNS TABLE(id uuid, total_seats int, is_sleeper boolean, is_van_kind boolean, ladies_seat_numbers int[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT v.id, v.total_seats, v.is_sleeper, (vc.vehicle_kind = 'van'), v.ladies_seat_numbers
  FROM vehicles v LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
  WHERE v.id = ANY(p_vehicle_ids);
$$;

-- Read-only check: run after applying.
-- select * from vehicle_seating_profile(array(select id from vehicles where vehicle_number in ('QA-BUS-01','QA-BUS-02')));
-- Expect two rows, both total_seats 32 and is_van_kind true.
