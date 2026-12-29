-- Order 1 item 2.5: the public (pre-login) /transport search needs the
-- same "cars sharing this route" section buses/page.tsx now shows, for
-- an exact origin/destination/date match -- browse_open_trip_offers
-- (destination-only, not anon-grantable) doesn't fit either requirement.
-- vehicles/fleets have no anon SELECT RLS (1344's own header comment),
-- so a plain anon .from() on vehicle_trip_offers would come back with
-- an empty owner/company name even if the row itself were visible.
CREATE OR REPLACE FUNCTION public.public_open_trip_offers(p_origin text, p_destination text, p_travel_date date)
RETURNS TABLE(id uuid, vehicle_type varchar, vehicle_number varchar, company_name varchar, company_name_ur varchar, departure_time_estimate time, seats_available int, listed_fare_per_seat_pkr numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT o.id, v.vehicle_type, v.vehicle_number, COALESCE(f.name, v.vehicle_number, v.owner_name), f.name_ur,
    o.departure_time_estimate, o.seats_available, o.listed_fare_per_seat_pkr
  FROM vehicle_trip_offers o
  JOIN vehicles v ON v.id = o.vehicle_id
  LEFT JOIN fleets f ON f.id = v.fleet_id
  WHERE o.status = 'open' AND o.seats_available > 0 AND o.travel_date = p_travel_date
    AND lower(trim(o.origin)) = lower(trim(p_origin)) AND lower(trim(o.destination)) = lower(trim(p_destination))
    AND v.is_active AND NOT fleet_hidden_from_public(v.fleet_id)
  ORDER BY o.departure_time_estimate ASC NULLS LAST;
$$;
GRANT EXECUTE ON FUNCTION public.public_open_trip_offers(text, text, date) TO anon, authenticated;

-- Read-only check, once applied: pick a real origin/destination/date
-- with an open trip offer and confirm it comes back with a company
-- name resolved (not null unless the vehicle genuinely has neither a
-- fleet nor an owner_name).
-- select * from public_open_trip_offers('Peshawar', 'Karachi', current_date);
