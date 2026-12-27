-- Security retest A5, Dec 27: /api/geocode (the server-side Photon proxy
-- behind the Urdu-locale reverse-geocoding workaround) had no rate limit
-- at all. New IP-keyed attempt log, same shape as transport_track_attempts
-- (1270) -- service-role only, no policies, nothing here should ever be
-- reachable from an anon/authenticated client directly, only from the
-- /api/geocode route using the admin client.
create table geocode_proxy_attempts (
  id uuid primary key default gen_random_uuid(),
  request_ip text,
  mode text not null check (mode in ('search', 'reverse')),
  created_at timestamptz not null default now()
);
alter table geocode_proxy_attempts enable row level security;
create index geocode_proxy_attempts_ip_idx on geocode_proxy_attempts (request_ip, created_at desc);
