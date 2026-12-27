-- F4: optional per-seat gender, self-service side only. Manual/counter
-- bookings already have gender on manual_ride_booking_passengers
-- (keyed by manual_ride_booking_id + seat_number) -- this column only
-- covers app (ride_booking_id) rows, which had nowhere to put it.
alter table ride_booking_seat_numbers add column if not exists gender character varying;
comment on column ride_booking_seat_numbers.gender is 'Optional, self-reported, self-service bookings only (male/female/NULL). Manual/counter bookings carry gender on manual_ride_booking_passengers instead.';
