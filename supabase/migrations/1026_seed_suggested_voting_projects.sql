-- Real ask: launch the "Suggested Projects" voting section on the
-- homepage with a few real rows to vote on, instead of shipping it
-- empty. These 3 are placeholder community-infrastructure proposals I
-- picked (continuing the real "Project No. N" naming convention the
-- committee already uses for infrastructure projects) -- not votes,
-- not fake numbers, just the proposal itself, attributed to a real
-- existing portal account per the ask ("create from any account").
-- vote_target is a starting estimate; the committee should edit title/
-- budget/vote_target to the real ask via the admin Projects screen
-- before/after launch. No project_votes rows are seeded -- votes start
-- genuinely at zero so real villagers vote on it themselves; project_
-- votes_public exposes who voted by name, so fabricating votes under
-- real accounts would be dishonest and wasn't done.
INSERT INTO projects (title, title_ur, description, description_ur, category, location, status, unlisted, budget_pkr, vote_target, proposed_by_portal_user_id, tenant_id)
SELECT * FROM (VALUES
  ('پروجیکٹ نمبر 13، گاؤں کے مرکزی چوک میں سولر لائٹس – فیز 2'::varchar, 'پروجیکٹ نمبر 13، گاؤں کے مرکزی چوک میں سولر لائٹس – فیز 2'::varchar,
   'فیز 1 میں مرکزی سڑک پر سولر لائٹس کامیابی سے نصب کی گئیں۔ فیز 2 میں باقی گلیوں کو روشن کیا جائے گا تاکہ رات کے وقت آمدورفت مزید محفوظ ہو۔'::text,
   'فیز 1 میں مرکزی سڑک پر سولر لائٹس کامیابی سے نصب کی گئیں۔ فیز 2 میں باقی گلیوں کو روشن کیا جائے گا تاکہ رات کے وقت آمدورفت مزید محفوظ ہو۔'::text,
   'infrastructure'::varchar, ''::varchar, 'upcoming'::varchar, false, 180000::decimal, 60, '67edcb71-4c45-46f2-a242-7ebf0994d917'::uuid, 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid),
  ('پروجیکٹ نمبر 14، بچوں کے لیے کھیل کا میدان'::varchar, 'پروجیکٹ نمبر 14، بچوں کے لیے کھیل کا میدان'::varchar,
   'گاؤں میں بچوں کے کھیلنے کے لیے کوئی محفوظ جگہ موجود نہیں۔ اس منصوبے میں ایک کھلا میدان ہموار کر کے جھولے اور بینچ لگائے جائیں گے۔'::text,
   'گاؤں میں بچوں کے کھیلنے کے لیے کوئی محفوظ جگہ موجود نہیں۔ اس منصوبے میں ایک کھلا میدان ہموار کر کے جھولے اور بینچ لگائے جائیں گے۔'::text,
   'welfare'::varchar, ''::varchar, 'upcoming'::varchar, false, 320000::decimal, 80, '67edcb71-4c45-46f2-a242-7ebf0994d917'::uuid, 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid),
  ('پروجیکٹ نمبر 15، مین روڈ پر شجر کاری مہم'::varchar, 'پروجیکٹ نمبر 15، مین روڈ پر شجر کاری مہم'::varchar,
   'مین روڈ کے دونوں اطراف سایہ دار درخت لگانے کی مہم تاکہ آنے والے سالوں میں گرمی سے بچاؤ ہو۔'::text,
   'مین روڈ کے دونوں اطراف سایہ دار درخت لگانے کی مہم تاکہ آنے والے سالوں میں گرمی سے بچاؤ ہو۔'::text,
   'environment'::varchar, ''::varchar, 'upcoming'::varchar, false, 90000::decimal, 40, '67edcb71-4c45-46f2-a242-7ebf0994d917'::uuid, 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
) AS seed(title, title_ur, description, description_ur, category, location, status, unlisted, budget_pkr, vote_target, proposed_by_portal_user_id, tenant_id)
WHERE NOT EXISTS (SELECT 1 FROM projects p WHERE p.title = seed.title AND p.tenant_id = seed.tenant_id);
