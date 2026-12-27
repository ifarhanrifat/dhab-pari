-- F3, Dec 27 fix order: "Seat hold (10-minute hold on seat pick,
-- countdown, auto-release if unpaid)." This already exists end to end
-- as live, tested infrastructure -- place_ride_booking leaves a
-- non-pay_at_boarding booking with no proof yet as status='announced',
-- payment_hold_expires_at=NULL, and run_ride_booking_response_sweep
-- (migration 994, cron 'ride-booking-fast-response-sweep' every 5
-- minutes) cancels exactly that state and frees the seat
-- (ride_booking_seat_numbers deleted) once it's older than
-- ride_booking_response_minutes. The only gap was the window (20
-- minutes, not the 10 this ticket asks for) and that nothing ever
-- showed the rider a countdown against it -- the countdown is added
-- client-side this same batch (RequestWaitingSheet.tsx,
-- RideTicketSheet.tsx), reading this same setting. No schema change
-- needed; this is a pure retune of an existing, already-scheduled
-- sweep to the number this ticket specifies.
update site_settings
set value = '10'
where key = 'ride_booking_response_minutes';
