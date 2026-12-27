-- Dec 27 fix order (Part 4 follow-up): rate limit + attempt cap on the
-- F2 no-account ticket lookup/cancel (1257), per IP and per ticket
-- number. Service-role only, no policies at all (mirrors
-- qa_login_codes from 1212) -- nothing here should ever be reachable
-- from an anon/authenticated client directly, only from the two new
-- API routes using the admin client.
create table transport_track_attempts (
  id uuid primary key default gen_random_uuid(),
  ticket_no text not null,
  request_ip text,
  action text not null check (action in ('lookup', 'cancel')),
  created_at timestamptz not null default now()
);
alter table transport_track_attempts enable row level security;
create index transport_track_attempts_ticket_idx on transport_track_attempts (ticket_no, created_at desc);
create index transport_track_attempts_ip_idx on transport_track_attempts (request_ip, created_at desc);
