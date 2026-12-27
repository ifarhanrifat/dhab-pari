-- Migration 1239 added a trailing p_override_reason parameter to
-- record_manual_return_booking via CREATE OR REPLACE, which in
-- Postgres creates a second overload rather than replacing the
-- original signature -- PostgREST's named-parameter RPC call then
-- can't pick between the two and fails every call. Drop the old
-- 15-parameter signature explicitly (the standing rule from the
-- B5/M1 commission work earlier this project: always drop the old
-- signature in the same migration that changes a parameter list).
drop function if exists public.record_manual_return_booking(uuid, date, integer, character varying, numeric, uuid, character varying, character varying, uuid, integer[], character varying, jsonb, uuid, numeric, numeric);
