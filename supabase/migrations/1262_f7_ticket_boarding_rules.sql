-- F7, Dec 27 fix order (Part 4, Features): "Ticket shows luggage
-- allowance, reporting time, CNIC rule, boarding terminal address/
-- phone." Boarding terminal address/phone already reach the ticket via
-- vehicle_payment_info()'s counters[] (fleet_counters.address/phone) --
-- pure UI wiring, no schema change needed there. Luggage allowance,
-- reporting time and the CNIC rule have nowhere to live yet; route-
-- level is the natural home since these vary by service class/route,
-- not just by fleet.
alter table vehicle_routes
  add column if not exists luggage_allowance text,
  add column if not exists reporting_minutes integer,
  add column if not exists cnic_required boolean not null default false;

comment on column vehicle_routes.luggage_allowance is 'Free-text shown on the ticket, e.g. "1 bag + 1 hand carry". Null hides the row.';
comment on column vehicle_routes.reporting_minutes is 'Minutes before departure_time/return_departure_time a passenger should report at the terminal. Null hides the row.';
comment on column vehicle_routes.cnic_required is 'Whether a CNIC/ID is required at boarding on this route.';
