-- Diamond-tier perk: a donor who has reached Diamond (or the honorary
-- Royal Patron tier) can apply for committee membership. Real ask,
-- 2026-12-08. Scoped deliberately narrow: this is an APPLICATION the
-- committee reviews (approve/reject), never an automatic grant of any
-- real login/admin access or a public committee_members roster row --
-- those stay a committee decision made by hand through the existing
-- /admin/members page, exactly as every other admin account is created
-- today. This table is just the intake + review queue.

create table if not exists committee_membership_applications (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default coalesce(my_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid),
  portal_user_id uuid not null references portal_users(id) on delete cascade,
  message text not null,
  status varchar not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  reviewed_by uuid references admin_users(id) on delete set null,
  reviewed_at timestamptz,
  review_note text,
  created_at timestamptz not null default now()
);

-- Only one undecided application per donor at a time -- same rule
-- propose-project already applies to a donor's own proposals.
create unique index if not exists committee_membership_applications_one_pending
  on committee_membership_applications (portal_user_id) where (status = 'pending');

create index if not exists committee_membership_applications_tenant_idx
  on committee_membership_applications (tenant_id, status);

alter table committee_membership_applications enable row level security;

-- A donor can submit one, provided they've actually reached Diamond or
-- Royal Patron -- checked server-side, not just hidden client-side.
create policy committee_applications_insert on committee_membership_applications for insert
with check (
  tenant_id = coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  and portal_user_id = current_portal_user_id()
  and donor_badge_tier(current_portal_user_id()) in ('ocean', 'wellspring')
);

-- A donor sees only their own application(s); admin/staff see all of this
-- tenant's.
create policy committee_applications_read on committee_membership_applications for select
using (
  tenant_id = coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  and (portal_user_id = current_portal_user_id() or current_admin_role() is not null)
);

-- Only staff decide an application -- a donor can read their own but never
-- edit status/review fields themselves.
create policy committee_applications_admin_update on committee_membership_applications for update
using (tenant_id = my_tenant_id() and current_admin_role() is not null)
with check (tenant_id = my_tenant_id() and current_admin_role() is not null);
