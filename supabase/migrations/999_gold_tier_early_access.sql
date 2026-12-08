-- Gold-tier early access to newly-upcoming (voting-phase) projects.
-- Real ask, 2026-12-08: a donor who reaches the Gold badge should see a
-- project the moment it opens for community voting, before the general
-- public does -- a real, enforced perk (RLS-level), not just a client-side
-- hint, same standard every other real gate in this app holds to.
--
-- public_read_projects today shows every non-hidden, non-private project
-- to literally anyone regardless of status -- 'upcoming' included. This
-- adds a time-boxed carve-out: for the configurable window after a
-- project first enters 'upcoming' (site_settings.project_early_access_hours,
-- default 24h, admin-editable from Settings), only Gold/Platinum/Diamond/
-- Royal Patron donors (donor_badge_tier() in stream/river/ocean/wellspring),
-- the project's own proposer, and admin/staff can see it. Once the window
-- passes, visibility reverts to exactly today's "anyone" behaviour.

-- 1. upcoming_since -- when the project first entered 'upcoming'. NULL for
-- every project that was already upcoming/launched before this migration,
-- which the policy below treats as "no gating" so nothing existing gets
-- hidden by this change.
alter table projects add column if not exists upcoming_since timestamptz;

-- 2. Set it exactly once, the same way trg_project_completed_at already
-- stamps completed_at -- BEFORE INSERT too, since a project can in
-- principle be created directly as 'upcoming' (e.g. an admin-created
-- project, or a fast-tracked proposer skipping 'announced').
create or replace function set_project_upcoming_since()
returns trigger
language plpgsql
as $function$
begin
  if new.status = 'upcoming'
     and (tg_op = 'INSERT' or old.status is distinct from 'upcoming')
     and new.upcoming_since is null then
    new.upcoming_since := now();
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_project_upcoming_since on projects;
create trigger trg_project_upcoming_since
  before insert or update on projects
  for each row execute function set_project_upcoming_since();

-- 3. The actual gate -- true-replace of public_read_projects, same
-- tenant-scoping and proposer/admin carve-outs as today, with the new
-- early-access condition added only inside the general-public branch.
drop policy if exists public_read_projects on projects;
create policy public_read_projects on projects for select
using (
  (tenant_id = coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid))
  and (
    (
      admin_hidden = false and is_private = false
      and (
        status is distinct from 'upcoming'
        or upcoming_since is null
        or now() >= upcoming_since + (
          coalesce(
            (select value::int from site_settings where tenant_id = projects.tenant_id and key = 'project_early_access_hours'),
            24
          ) || ' hours'
        )::interval
        or donor_badge_tier(current_portal_user_id()) in ('stream', 'river', 'ocean', 'wellspring')
      )
    )
    or proposed_by_portal_user_id = current_portal_user_id()
    or current_admin_role() is not null
  )
);
