-- Real gap, 2026-12-09: post_categories.label_ur has existed in the
-- schema all along but every row shipped with it NULL, and the /news
-- page's query never even selected it -- every category filter pill and
-- every post's category badge showed raw English regardless of site
-- language. No admin page manages this small, fixed set of content
-- types, so seeded directly here, same as the rows themselves were.
update post_categories set label_ur = case key
  when 'announcement' then 'اعلان'
  when 'event' then 'تقریب'
  when 'social' then 'سماجی'
  when 'health' then 'صحت'
  when 'education' then 'تعلیم'
  when 'environment' then 'ماحولیات'
  when 'sports' then 'کھیل'
  when 'editorial' then 'اداریہ'
  when 'poetry' then 'شاعری'
  when 'blog' then 'بلاگ'
  else label_ur
end
where label_ur is null;
