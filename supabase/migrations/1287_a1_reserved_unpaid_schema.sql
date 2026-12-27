-- A1, Dec 27 deep retest: pay_at_boarding currently confirms a seat
-- (QR, ride group, live map) with zero payment and no fleet opt-in or
-- caps -- one rider can block a whole bus with unpaid "bookings".
-- Schema half of the fix: a per-fleet opt-in, and a new status that
-- means "seat held, not yet paid, not yet a real confirmed booking."

alter table fleets add column if not exists allow_pay_at_boarding boolean not null default false;

alter table ride_bookings drop constraint if exists ride_bookings_status_check;
alter table ride_bookings add constraint ride_bookings_status_check
  check ((status)::text = any ((array['announced','confirmed','rejected','cancelled','no_show','reserved_unpaid']::character varying[])::text[]));
