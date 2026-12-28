-- Dec 29 fix order, A1 (launch blocker): "Riders can't book any bus
-- online." Reproduced live (localhost against prod DB, qatestrider,
-- QA-BUS-02 Peshawar->Karachi): the browser console showed a flat
-- 42501 on the vehicles select RouteDetailPanel.tsx does directly --
--   permission denied for table vehicles
--   hint: Grant the required privileges to the current role with:
--   GRANT SELECT ON public.vehicles TO authenticated;
-- Not a fresh regression -- 1332's own header comment already found
-- and documented this exact gap ("`authenticated` has no GRANT SELECT
-- on `vehicles` at all ... the rest of this app's ~50 vehicle read
-- call sites apparently all go through SECURITY DEFINER RPCs") and
-- worked around it there with a narrow RPC rather than a blanket
-- grant. RouteDetailPanel.tsx's raw select never got the same
-- treatment -- it's the one place in the whole rider booking flow
-- still reading the bare table, so `vehicle` stays null, SeatPickerField
-- never gets totalSeats/is_sleeper/ladies_seat_numbers to render
-- against, and submitting with no seat numbers hits place_ride_booking's
-- van-kind check (1320), which is where "Pick exactly 1 seat(s)."
-- actually comes from -- isSeatNumbered (1315's own fix) was a red
-- herring: it does resolve correctly now, the seat picker UI itself
-- just has no vehicle to size itself against.
--
-- Deliberately NOT a GRANT SELECT ON vehicles TO authenticated: that
-- table also carries bank_account_number, easypaisa_number,
-- jazzcash_number and the matching account-title columns -- a blanket
-- grant would hand every authenticated rider direct REST read access
-- to every fleet's payment account details, the exact thing the
-- SECURITY DEFINER convention this app already uses everywhere else
-- exists to prevent. Same minimal, curated, no-explicit-grant pattern
-- as vehicle_kind_for_booking (1315) and vehicle_public_profile
-- (1206) instead -- only the columns RouteDetailPanel.tsx actually
-- reads, nothing financial.
-- B4/B5/B6/B12, Dec 29 fix order: "Bus"/"Coaster" leaking through in
-- Urdu mode everywhere this panel shows vehicle_type raw.
-- vehicleDisplayName() (src/lib/vehicleDisplayName.ts) already exists
-- specifically for this -- it takes an optional localizedType, "that
-- already-isUrdu-resolved string, passed in by whichever caller's own
-- RPC now selects it" per its own header comment -- but this RPC
-- (written tonight, not yet applied) never selected one, so
-- RouteDetailPanel.tsx's one raw `vehicle.vehicle_type` render site
-- had nothing to pass. Added category_name_ur from vehicle_categories
-- (707, real data already there) alongside it.
-- B6, Dec 29 fix order: "no photos" on the standalone route/booking
-- page -- RouteDetailPanel.tsx never rendered any image at all, even
-- though the search results list two screens back already shows a
-- fleet/vehicle logo (buses/page.tsx's own fleetLogo ?? fleets.logo_url
-- ?? vehicles.logo_url fallback chain). Added the same two source
-- columns here so the booking panel can show the same image.
CREATE OR REPLACE FUNCTION public.vehicle_booking_profile(p_vehicle_id uuid)
RETURNS TABLE(
  id uuid, owner_name varchar, vehicle_type varchar, total_seats int, commission_mode varchar,
  category_id uuid, vehicle_number varchar, is_sleeper boolean, ladies_seat_numbers int[],
  has_ac boolean, has_wifi boolean, has_charging boolean, has_toilet boolean, category_name_ur varchar,
  logo_url varchar, fleet_logo_url varchar
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT v.id, v.owner_name, v.vehicle_type, v.total_seats, v.commission_mode,
    v.category_id, v.vehicle_number, v.is_sleeper, v.ladies_seat_numbers,
    v.has_ac, v.has_wifi, v.has_charging, v.has_toilet, vc.name_ur,
    v.logo_url, f.logo_url
  FROM vehicles v LEFT JOIN vehicle_categories vc ON vc.id = v.category_id LEFT JOIN fleets f ON f.id = v.fleet_id WHERE v.id = p_vehicle_id;
$$;

-- Read-only check: run this after applying to confirm it's live and
-- returns the same fields RouteDetailPanel.tsx used to read directly.
-- select * from vehicle_booking_profile((select id from vehicles where vehicle_number = 'QA-BUS-02'));
