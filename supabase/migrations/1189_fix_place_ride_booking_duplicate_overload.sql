-- Real bug found while working on an unrelated item (5.1): migration
-- 1185 appended p_seat_type to place_ride_booking via CREATE OR
-- REPLACE, reasoning (per this session's own standing rule) that a
-- single new DEFAULT-valued trailing param is safe without a DROP.
-- That reasoning is wrong — Postgres treats a different *argument
-- count* as a different function identity regardless of defaults, so
-- CREATE OR REPLACE created a SECOND overload instead of replacing
-- the first. Confirmed live: both the old 13-param and new 14-param
-- signatures exist simultaneously, and both have every parameter
-- past p_proof_url defaulted — so any caller passing only the first
-- few params (confirmed live: buses/page.tsx's cross-tenant booking
-- call, which only ever sends 6) matches both candidates, the exact
-- PGRST203 "could not choose the best candidate function" ambiguity
-- this session already has standing scar tissue for. Drop the dead
-- old signature; the 14-param one (p_seat_type defaulted) already
-- covers every real caller, old and new.
DROP FUNCTION IF EXISTS public.place_ride_booking(
  p_route_id uuid, p_travel_date date, p_seats integer, p_method character varying, p_proof_url text,
  p_board_stop_id uuid, p_alight_stop_id uuid, p_seat_numbers integer[], p_board_lat numeric, p_board_lng numeric,
  p_passenger_name character varying, p_passenger_mobile character varying, p_trip_group_id uuid
);
