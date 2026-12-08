-- Real privacy bug, 2026-12-09: achievements_public's "project completed"
-- branch quoted COALESCE(p.title_ur, p.title) -- the project's internal
-- bookkeeping title, which for a medical project IS the real patient's
-- (and father's) name, used for accounting only. Every other public
-- surface (Home2's carousel, /projects, /projects/[id]) already prefers
-- display_name -- the privacy-safe alias the committee sets for exactly
-- this reason -- over the raw title. This view was the one place that
-- skipped it, so a medical project's real name was quoted verbatim in a
-- fully public, unauthenticated "Our Achievements" line the moment it
-- was marked completed.
--
-- True-replace of the view, same 4-branch union, only the project
-- branch's name expression changed.
create or replace view achievements_public as
select ai.id, ai.text_ur, ai.done_at, ai.is_private,
  case when ai.is_private then null::varchar else au.full_name end as done_by_name,
  'meeting'::varchar as source
from agenda_items ai
left join admin_users au on au.id = ai.done_by_admin_user_id
where ai.status = 'done' and ai.tenant_id = coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)

union all

select m.id, m.text_ur, m.occurred_at as done_at, false as is_private,
  au.full_name as done_by_name, 'manual'::varchar as source
from manual_achievements m
left join admin_users au on au.id = m.added_by
where m.tenant_id = coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)

union all

select p.id,
  'منصوبہ "' || coalesce(p.display_name, p.title_ur, p.title) || '" مکمل ہو گیا۔' as text_ur,
  p.completed_at as done_at, false as is_private, null::varchar as done_by_name,
  'project'::varchar as source
from projects p
where p.status = 'completed' and p.completed_at is not null
  and p.tenant_id = coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)

union all

select ts.id,
  'کمیونٹی نے "' || ts.display_name || '" کی ضرورت پوری کر دی۔' as text_ur,
  ts.fulfilled_at as done_at, false as is_private,
  (select string_agg(s.name, '، ' order by s.created_at) from talent_showcase_supporters s where s.talent_showcase_id = ts.id) as done_by_name,
  'talent'::varchar as source
from talent_showcases ts
where ts.support_status = 'fulfilled' and ts.fulfilled_at is not null and ts.is_published = true
  and ts.tenant_id = coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)

order by 3 desc;
