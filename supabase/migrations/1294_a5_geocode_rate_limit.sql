-- Security retest A5, Dec 27: /api/geocode (the server-side Photon proxy
-- behind the Urdu-locale reverse-geocoding workaround) had no rate limit
-- at all. New IP-keyed attempt log, same shape as transport_track_attempts
-- (1270) -- service-role only, no policies, nothing here should ever be
-- reachable from an anon/authenticated client directly, only from the
-- /api/geocode route using the admin client.
-- IF NOT EXISTS throughout: this table was already created live once
-- before this migration's own apply-order reached it (confirmed via
-- the remote's own "already exists" error on a bare CREATE TABLE) --
-- re-run is made safe rather than assuming a fresh database.
create table if not exists geocode_proxy_attempts (
  id uuid primary key default gen_random_uuid(),
  request_ip text,
  mode text not null check (mode in ('search', 'reverse')),
  created_at timestamptz not null default now()
);
alter table geocode_proxy_attempts enable row level security;
create index if not exists geocode_proxy_attempts_ip_idx on geocode_proxy_attempts (request_ip, created_at desc);
