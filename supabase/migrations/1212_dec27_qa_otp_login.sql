-- Approved 2026-12-27: a QA tester (another Claude session with Gmail
-- access, no "take control" browser handoff) needs to sign into a
-- small, explicit allowlist of QA accounts without ever being given a
-- real password or an invite link. Every other login path in this app
-- (portal username+password, admin email+password, both invite flows)
-- either requires setting a real password or sending a clickable link
-- -- neither is acceptable here. This is net-new: a 6-digit, single-
-- use, short-lived emailed code, scoped server-side to only the
-- accounts explicitly listed in qa_otp_allowlist. Everyone else keeps
-- the normal password login untouched; nothing here changes an
-- existing account's password or session handling.
--
-- Service-role only on both tables (no policies at all) -- nothing
-- here should ever be reachable from an anon/authenticated client
-- directly, only from the two API routes using the admin client.

create table qa_otp_allowlist (
  id uuid primary key default gen_random_uuid(),
  account_type text not null check (account_type in ('portal_user', 'admin_user')),
  account_id uuid not null,
  -- Where the code actually gets delivered -- deliberately NOT the
  -- account's own Supabase Auth identity email, since a portal
  -- account's real one is a synthetic, non-deliverable
  -- <mobile>@portal.dhabpari.local address (see syntheticEmail() in
  -- /api/portal/login). A Gmail plus-alias of the real developer's
  -- own inbox, per this approval.
  notify_email text not null,
  note text,
  created_at timestamptz not null default now(),
  unique (account_type, account_id)
);
alter table qa_otp_allowlist enable row level security;

create table qa_login_codes (
  id uuid primary key default gen_random_uuid(),
  account_type text not null check (account_type in ('portal_user', 'admin_user')),
  account_id uuid not null,
  code_hash text not null,
  request_ip text,
  attempts int not null default 0,
  used_at timestamptz,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);
alter table qa_login_codes enable row level security;
create index qa_login_codes_account_idx on qa_login_codes (account_type, account_id, created_at desc);
create index qa_login_codes_ip_idx on qa_login_codes (request_ip, created_at desc);
