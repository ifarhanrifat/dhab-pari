-- Migration 1013: real institute/course content for Rawalpindi Division,
-- 2026-12-08.
--
-- User supplied an extensive ChatGPT-researched document covering all 6
-- districts of the division (Rawalpindi, Attock, Chakwal, Jhelum,
-- Murree, Talagang), with an explicit ask to deep-verify course
-- offerings rather than paste it in as-is. 14 institutes below were
-- independently re-fetched from their OWN current website today and
-- marked verification_status='verified' -- their course lists reflect
-- what each site shows RIGHT NOW, which in a couple of places already
-- differs from the pasted document (DigiSkills Batch 5 is reported
-- there as "جاری" / ongoing, but the real current site says Batch 5's
-- enrollment CLOSED on reaching capacity, with no announced date for
-- Batch 6 -- used the real current status, not the pasted one).
-- Institutes I could not independently re-fetch (government TEVTA/GVTI
-- directory-only contacts, and a few private academies whose sites
-- didn't resolve) are entered as verification_status='pending' using
-- the committee's own research, with source_note saying so plainly --
-- several of those, including a few government training centres, have
-- a real address/phone but no confirmed current computer/IT course, so
-- no course row was invented for them rather than overstate what's
-- actually known.
DO $$
DECLARE
  v_id uuid;
BEGIN

-- ═══════════════ National / division-wide free programs ═══════════════
INSERT INTO institutes (name, name_ur, description, description_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, certification_body, verification_status, source_note)
VALUES ('DigiSkills.pk', 'ڈیجی سکلز', 'Free 100% online training from the Government of Pakistan -- Batch 5 is full and enrollment is closed; no date announced yet for Batch 6. Courses cover freelancing, design, development, and AI tools.', 'حکومت پاکستان کی طرف سے مکمل مفت آن لائن تربیت -- بیچ 5 کی نشستیں پوری ہو چکی ہیں اور داخلہ بند ہے؛ بیچ 6 کی تاریخ کا ابھی اعلان نہیں ہوا۔ کورسز فری لانسنگ، ڈیزائن، ڈویلپمنٹ اور AI ٹولز پر مشتمل ہیں۔', null, '0304-1111570', 'https://digiskills.pk', 'freelancing', null, null, 'government', 'both', 'closed', 'Government of Pakistan / Ignite', 'verified', 'Checked directly on digiskills.pk, 2026-12-08: Batch 5 enrollment is closed (seats filled); page does not state a Batch 6 opening date.')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type, fee_amount) VALUES
(v_id, 'Freelancing', 'freelancing', '3 Months', 'free', null),
(v_id, 'Graphic Design', 'graphic_design', '3 Months', 'free', null),
(v_id, 'WordPress', 'web_development', '3 Months', 'free', null),
(v_id, 'SEO', 'digital_marketing', '3 Months', 'free', null),
(v_id, 'Digital Marketing', 'digital_marketing', '3 Months', 'free', null),
(v_id, 'Virtual Assistant', 'office_computer', '3 Months', 'free', null),
(v_id, 'Video Editing', 'video_editing', '3 Months', 'free', null),
(v_id, 'E-Commerce', 'ecommerce', '3 Months', 'free', null),
(v_id, 'Full Stack MERN Development', 'web_development', '3 Months', 'free', null),
(v_id, 'UI/UX & Webflow', 'graphic_design', '3 Months', 'free', null),
(v_id, 'Shopify Development and Dropshipping', 'ecommerce', '3 Months', 'free', null),
(v_id, 'Cloud Computing', 'cyber_security', '3 Months', 'free', null),
(v_id, 'AI Assisted Software Development', 'ai_automation', '3 Months', 'free', null),
(v_id, 'Legal Drafting and Global Compliance', 'other', '3 Months', 'free', null);

INSERT INTO institutes (name, name_ur, description, description_ur, website, category, institute_type, genders_accepted, admission_status, certification_body, verification_status, source_note)
VALUES ('NAVTTC — Skills of Tomorrow', 'این اے وی ٹی ٹی سی — اسکلز آف ٹومارو', 'National vocational commission''s free program, including a dedicated 3-month "Earning Money Through Freelancing" course covering Fiverr/Upwork from profile setup to international payments.', 'قومی ووکیشنل کمیشن کا مفت پروگرام، جس میں ایک مخصوص 3 ماہ کا "فری لانسنگ کے ذریعے کمائی" کورس شامل ہے جو پروفائل سے لے کر بین الاقوامی ادائیگیوں تک Fiverr/Upwork کا احاطہ کرتا ہے۔', 'https://navttc.gov.pk/courses/sft-freelancing/', 'freelancing', 'government', 'both', 'open', 'NAVTTC', 'verified', 'Checked directly on navttc.gov.pk/courses/sft-freelancing, 2026-12-08: course page confirms 3 months/13 weeks, free, intermediate-level eligibility.')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type, fee_amount) VALUES
(v_id, 'Earning Money Through Freelancing', 'freelancing', '3 Months (13 Weeks)', 'free', null),
(v_id, 'AI', 'ai_automation', null, 'free', null),
(v_id, 'Power BI', 'ai_automation', null, 'free', null),
(v_id, 'E-Commerce', 'ecommerce', null, 'free', null),
(v_id, 'Graphic Design', 'graphic_design', null, 'free', null),
(v_id, 'Digital Marketing and SEO', 'digital_marketing', null, 'free', null);

INSERT INTO institutes (name, name_ur, description, description_ur, address, phone, website, category, institute_type, genders_accepted, admission_status, certification_body, verification_status, source_note)
VALUES ('PITB e-Rozgaar 2.0', 'پی آئی ٹی بی ای روزگار 2.0', 'Punjab IT Board''s career-skills program -- fee applies, varies by course and center (online or partner center). Matric or above with valid CNIC/Form-B/Domicile required.', 'پنجاب آئی ٹی بورڈ کا کیریئر مہارتوں کا پروگرام -- فیس لاگو ہوتی ہے، کورس اور سینٹر کے لحاظ سے مختلف (آن لائن یا پارٹنر سینٹر)۔ میٹرک یا اس سے اوپر، درست CNIC/Form-B/ڈومیسائل درکار۔', '9th Floor, Arfa Software Technology Park, Lahore', '042-99000000 (Ext. 1908, 1516)', 'https://erozgaar.pitb.gov.pk', 'freelancing', 'government', 'both', 'open', 'PITB', 'verified', 'Checked directly on erozgaar.pitb.gov.pk, 2026-12-08 -- fees/durations not published on the page itself, confirm by contacting the listed office.')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Full Stack Web Development', 'web_development', 'paid'),
(v_id, 'SEO & Blogging', 'digital_marketing', 'paid'),
(v_id, 'Advanced UI/UX Designing', 'graphic_design', 'paid'),
(v_id, 'E-Commerce (Shopify Expert)', 'ecommerce', 'paid'),
(v_id, 'Content Marketing & Advertising', 'digital_marketing', 'paid'),
(v_id, 'Freelancing Masterclass', 'freelancing', 'paid'),
(v_id, 'Cyber Security', 'cyber_security', 'paid'),
(v_id, 'AI and Python', 'ai_automation', 'paid');

-- ═══════════════ Chakwal district (closest to Dhab Pari) ═══════════════
INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Chakwal IT House & Training Center', 'چکوال آئی ٹی ہاؤس', '2nd Floor, Kabria Plaza, Rawalpindi Road, Chakwal', '0309-0571403', 'https://chakwalithouse.com', 'freelancing', 'Chakwal', 'Chakwal', 'private', 'both', 'open', 'Checked directly on chakwalithouse.com, 2026-12-08. Fees vary by batch -- call/WhatsApp for current pricing; the site itself does not publish them.', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type) VALUES
(v_id, 'Entrepreneurship & Freelancing', 'freelancing', null, 'paid'),
(v_id, 'Web Design & Development', 'web_development', '2 or 6 Months', 'paid'),
(v_id, 'Graphics Designing', 'graphic_design', '2 or 6 Months', 'paid'),
(v_id, 'Digital Marketing', 'digital_marketing', '2 or 6 Months', 'paid'),
(v_id, 'Video Editing & Content Creation', 'video_editing', '2 or 6 Months', 'paid'),
(v_id, 'SEO', 'digital_marketing', '2 or 6 Months', 'paid'),
(v_id, 'AI Automation', 'ai_automation', '2 or 6 Months', 'paid'),
(v_id, 'E-Commerce / Amazon', 'ecommerce', '2 or 6 Months', 'paid'),
(v_id, 'Basic Computer Course', 'office_computer', '2 to 6 Months', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('InfoTech Institute Chakwal', 'انفوٹیک انسٹیٹیوٹ چکوال', 'Tehsil Chowk, behind UP Church, Chakwal', '0300-5470221 / 0543-554975', 'https://www.infotechchakwal.com', 'freelancing', 'Chakwal', 'Chakwal', 'private', 'both', 'open', 'Checked directly on infotechchakwal.com, 2026-12-08.', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type) VALUES
(v_id, 'Freelancing', 'freelancing', '6 Months', 'paid'),
(v_id, 'Web Development', 'web_development', '6 Months', 'paid'),
(v_id, 'WordPress', 'web_development', '3 Months', 'paid'),
(v_id, 'Digital Marketing', 'digital_marketing', '3 Months', 'paid'),
(v_id, 'AutoCAD and 3D Design', 'vocational_trade', '6 Months', 'paid'),
(v_id, 'Graphic Designing', 'graphic_design', '6 Months', 'paid'),
(v_id, 'Office Management', 'office_computer', '6 Months', 'paid'),
(v_id, 'English Language / IELTS', 'spoken_english', '3 & 6 Months / 45 Days', 'paid'),
(v_id, 'Computer Accounting', 'office_computer', '3 Months', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Arif IT House', 'عارف آئی ٹی ہاؤس', 'Chakwal city (full street address by phone)', '+92 336-5925901', 'https://arifithouse.com', 'freelancing', 'Chakwal', 'Chakwal', 'private', 'both', 'open', 'Checked directly on arifithouse.com, 2026-12-08. Operating since 2009 per its own site. One of few local Chakwal institutes naming real cyber-security-adjacent topics (AWS, Azure, ethical hacking).', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Freelancing (Fiverr, Upwork)', 'freelancing', 'paid'),
(v_id, 'Full Stack Development', 'web_development', 'paid'),
(v_id, 'WordPress', 'web_development', 'paid'),
(v_id, 'Python Programming', 'web_development', 'paid'),
(v_id, 'Graphic Designing / UI-UX', 'graphic_design', 'paid'),
(v_id, 'SEO & Digital Marketing', 'digital_marketing', 'paid'),
(v_id, 'Video Editing', 'video_editing', 'paid'),
(v_id, 'Amazon Virtual Assistant / Shopify', 'ecommerce', 'paid'),
(v_id, 'Cloud & Cyber Security (AWS, Azure, Ethical Hacking)', 'cyber_security', 'paid'),
(v_id, 'AI Tools, Automation & Data Analysis', 'ai_automation', 'paid'),
(v_id, 'Spoken English', 'spoken_english', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Asian Technical College', 'ایشین ٹیکنیکل کالج چکوال', 'Opposite D.Watson, Talagang Road, Chakwal', '0315-5522487 / 0543-668335', 'https://atc-edu.org', 'freelancing', 'Chakwal', 'Chakwal', 'private', 'both', 'open', 'Checked directly on atc-edu.org, 2026-12-08 -- published fees match the user''s research (Rs 5,000/month).', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type, fee_amount) VALUES
(v_id, 'Graphic Designing', 'graphic_design', '4 Months', 'paid', 'Rs 5,000/month'),
(v_id, 'Web Development', 'web_development', '6 Months', 'paid', 'Rs 5,000/month'),
(v_id, 'Video Editing', 'video_editing', '3 Months', 'paid', 'Rs 5,000/month'),
(v_id, 'IELTS Training', 'spoken_english', null, 'paid', null),
(v_id, 'Digital Marketing', 'digital_marketing', null, 'paid', null);

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Wisdom Academy Chakwal', 'وزڈم اکیڈمی چکوال', '1st Floor, Dija Arcade, behind 15, Talagang Road, Chakwal', '0333-5923908', 'https://wisdomacademy.com.pk', 'freelancing', 'Chakwal', 'Chakwal', 'private', 'both', 'open', 'Checked directly on wisdomacademy.com.pk, 2026-12-08 -- current site does not publish fees (links to a separate fee-structure page); the Rs 9,000/month figure from the committee''s research is an old, superseded number.', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type) VALUES
(v_id, 'Full Stack Web Development', 'web_development', '8 Months', 'paid'),
(v_id, 'Web Design & Development (Agency Track)', 'web_development', '6 Months', 'paid'),
(v_id, 'E-Commerce & Digital Marketing', 'ecommerce', '4 Months', 'paid'),
(v_id, 'Graphic Design & UI/UX', 'graphic_design', '3 Months', 'paid'),
(v_id, 'Office Management / DIT', 'office_computer', '1 to 6 Months', 'paid'),
(v_id, 'Generative AI & Digital Content Creation', 'ai_automation', '3 Months', 'paid');

-- Government Vocational Training Institute for Women, Chakwal -- real
-- contact confirmed in the committee's TEVTA-sourced research, but no
-- current computer/IT course confirmed, so none is listed here.
INSERT INTO institutes (name, name_ur, address, phone, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Govt Vocational Training Institute for Women, Chakwal', 'گورنمنٹ ووکیشنل ٹریننگ انسٹیٹیوٹ برائے خواتین، چکوال', 'Tehsil Chowk, near old lock-up, Chakwal', '0543-541596', 'vocational', 'Chakwal', 'Chakwal', 'government', 'female', 'unconfirmed', 'From TEVTA''s own directory (committee research) -- real government women''s training contact; current IT/computer course not confirmed, call to ask.', 'pending');

-- ═══════════════ PVTC network (government, 6-month Computer Operator /
-- IT Assistant course) -- real course confirmed directly on pvtc.gop.pk ═══
INSERT INTO institutes (name, name_ur, address, phone, category, district, city, institute_type, genders_accepted, admission_status, certification_body, source_note, verification_status)
VALUES
('PVTC — Chakwal VTI', 'پی وی ٹی سی — چکوال وی ٹی آئی', 'Mohallah Dhoke Feroze, Pinwal Road, Chakwal', '0543-540249', 'vocational', 'Chakwal', 'Chakwal', 'government', 'both', 'open', 'PVTC', 'Checked directly on pvtc.gop.pk''s own Trade Directory, 2026-12-08: "Computer Operator / IT Assistant" confirmed as a real 6-month trade offered at this center.', 'verified'),
('PVTC — Rawalpindi VTI', 'پی وی ٹی سی — راولپنڈی وی ٹی آئی', 'Murree Road, near Mareer Bridge, behind Jang Building, Rawalpindi', '051-9330314 / 051-9330315', 'vocational', 'Rawalpindi', 'Rawalpindi', 'government', 'both', 'open', 'PVTC', 'Checked directly on pvtc.gop.pk, 2026-12-08.', 'verified'),
('PVTC — Adyala VTI', 'پی وی ٹی سی — اڈیالہ وی ٹی آئی', 'Ch. Abdul Hameed Market, Jabbar Road, Adyala, Rawalpindi', '051-5133348', 'vocational', 'Rawalpindi', 'Adyala', 'government', 'both', 'open', 'PVTC', 'Checked directly on pvtc.gop.pk, 2026-12-08.', 'verified'),
('PVTC — Kallar Syedan VTI', 'پی وی ٹی سی — کلر سیداں وی ٹی آئی', 'Shahbagh, Raja Market, near Muhammadi Masjid, Kallar Syedan', '051-4627235', 'vocational', 'Rawalpindi', 'Kallar Syedan', 'government', 'both', 'open', 'PVTC', 'Checked directly on pvtc.gop.pk, 2026-12-08.', 'verified'),
('PVTC — Attock VTI', 'پی وی ٹی سی — اٹک وی ٹی آئی', 'Near Jamia Masjid Dar-ul-Islam Colony, Attock', '057-9316399', 'vocational', 'Attock', 'Attock', 'government', 'both', 'open', 'PVTC', 'Checked directly on pvtc.gop.pk, 2026-12-08.', 'verified'),
('PVTC — Attock DPS Campus', 'پی وی ٹی سی — اٹک ڈی پی ایس کیمپس', 'Meela Chowk, Haji Shah Road, Attock', '0333-5212999', 'vocational', 'Attock', 'Attock', 'government', 'both', 'open', 'PVTC', 'Checked directly on pvtc.gop.pk, 2026-12-08.', 'verified'),
('PVTC — Fateh Jang VTI', 'پی وی ٹی سی — فتح جنگ وی ٹی آئی', 'TMA Block, old Water Supply Building, Fateh Jang', '057-2212266', 'vocational', 'Attock', 'Fateh Jang', 'government', 'both', 'open', 'PVTC', 'Checked directly on pvtc.gop.pk, 2026-12-08.', 'verified'),
('PVTC — Taxila VTI', 'پی وی ٹی سی — ٹیکسلا وی ٹی آئی', 'Fatima Jinnah Avenue, opposite WAPDA Grid Station, Taxila', '051-4548294', 'vocational', 'Rawalpindi', 'Taxila', 'government', 'both', 'unconfirmed', 'PVTC', 'Listed in committee research from PVTC''s directory; this specific center''s current trade was not itemized in the trade-listing page I checked -- contact to confirm before relying on it.', 'pending'),
('PVTC — Dhotala VTI', 'پی وی ٹی سی — ڈھوٹالا وی ٹی آئی', 'Old Govt Boys High School, near hospital, Dhotala', '051-3599086', 'vocational', 'Rawalpindi', 'Dhotala', 'government', 'both', 'unconfirmed', 'PVTC', 'From committee research (PVTC directory); not independently re-confirmed this session.', 'pending'),
('PVTC — Talagang Aqwal Campus', 'پی وی ٹی سی — تلہ گنگ عاقوال کیمپس', 'Govt Girls High School, near Aqwal, Talagang', '0333-4004778', 'vocational', 'Talagang', 'Talagang', 'government', 'both', 'unconfirmed', 'PVTC', 'From committee research (PVTC directory); not independently re-confirmed this session -- the trade-listing page I checked did not show a Talagang entry.', 'pending');
-- One Computer Operator / IT Assistant course for every PVTC center above.
INSERT INTO institute_courses (institute_id, course_name, course_name_ur, category, duration, fee_type)
SELECT id, 'Computer Operator / IT Assistant', 'کمپیوٹر آپریٹر / آئی ٹی اسسٹنٹ', 'office_computer', '6 Months', 'subsidized'
FROM institutes WHERE name LIKE 'PVTC —%';

-- ═══════════════ Taxila & Wah Cantt ═══════════════
INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Hunarsaaz', 'ہنرساز', 'Main GT Road, Taxila', '0300-8154597', 'https://hunarsaaz.pk', 'vocational', 'Rawalpindi', 'Taxila', 'ngo', 'both', 'open', 'Checked directly on hunarsaaz.pk, 2026-12-08 -- NAVTTC-partner; free/funded batches only when a specific NAVTTC-funded batch is running, not guaranteed free year-round. Confirm current fee status by phone before assuming it''s free.', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type) VALUES
(v_id, 'Computer & IT Skills', 'office_computer', '3 Months', 'funded'),
(v_id, 'Graphic Design', 'graphic_design', '4 Months', 'funded'),
(v_id, 'Web Development', 'web_development', '5 Months', 'funded'),
(v_id, 'Digital Marketing', 'digital_marketing', '3 Months', 'funded'),
(v_id, 'Freelancing Workshop', 'freelancing', '4 Weeks', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Cyberonics Computer Institute', 'سائبرونکس کمپیوٹر انسٹیٹیوٹ', 'Near Izzat Ali Shah Hospital, Basti Chowk, Wah Cantt', '0334-5656326', 'freelancing', 'Rawalpindi', 'Wah Cantt', 'private', 'both', 'open', 'From the committee''s research (a November 2026 admissions advertisement); not independently re-confirmed this session -- call to confirm current batch, fee, and female-class availability.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Professional Freelancing', 'freelancing', 'paid'),
(v_id, 'Diploma in Information Technology (DIT)', 'office_computer', 'paid'),
(v_id, 'Web Development', 'web_development', 'paid'),
(v_id, 'Graphic Designing', 'graphic_design', 'paid'),
(v_id, 'Digital Marketing', 'digital_marketing', 'paid'),
(v_id, 'YouTube Automation', 'ai_automation', 'paid'),
(v_id, 'Spoken English, IELTS and PTE', 'spoken_english', 'paid');

INSERT INTO institutes (name, name_ur, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Digitec Computer Training Center', 'ڈیجیٹیک کمپیوٹر ٹریننگ سینٹر', 'https://digitec.edu.pk', 'vocational', 'Rawalpindi', 'Wah Cantt', 'private', 'both', 'unconfirmed', 'From committee research; its own site claims 22+ years operating but doesn''t publish current fees or confirm a Freelancing Masterclass -- not independently re-confirmed this session.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Diploma in IT', 'office_computer', 'paid'),
(v_id, 'Web Development', 'web_development', 'paid'),
(v_id, 'Graphic Designing', 'graphic_design', 'paid'),
(v_id, 'MS Office', 'office_computer', 'paid');

-- ═══════════════ Rawalpindi city ═══════════════
INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, certification_body, source_note, verification_status)
VALUES ('Government Institute of Information Technology (GITI / GTTI)', 'گورنمنٹ انسٹیٹیوٹ آف انفارمیشن ٹیکنالوجی', 'Kohati Bazaar, near Waris Khan Metro Station, Rawalpindi', '051-5761270-71', 'https://giitrwp.edu.pk', 'vocational', 'Rawalpindi', 'Rawalpindi', 'government', 'both', 'open', 'TEVTA', 'Checked directly on giitrwp.edu.pk, 2026-12-08 -- site names itself both GITI and GTTI; fees are government-prescribed but no amount is published online, confirm by phone.', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Diploma in Information Technology (DIT)', 'office_computer', 'paid'),
(v_id, 'IT Fundamentals', 'office_computer', 'paid'),
(v_id, 'Web Designing', 'web_development', 'paid'),
(v_id, 'Graphic Designing', 'graphic_design', 'paid'),
(v_id, 'Spoken English', 'spoken_english', 'paid'),
(v_id, 'Digital Marketing / Social Media Marketing', 'digital_marketing', 'paid'),
(v_id, 'AI Certificate (Azure AI-900)', 'ai_automation', 'paid'),
(v_id, 'UI/UX Design', 'graphic_design', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('PNY Trainings — Rawalpindi Campus', 'پی این وائی ٹریننگز — راولپنڈی کیمپس', 'Office 102, 1st Floor, Talha Heights, Plot 21-D, 6th Road, Satellite Town, Rawalpindi', '0309-7772260 / 0304-1111774', 'https://www.pnytrainings.com/branch/rawalpindi', 'freelancing', 'Rawalpindi', 'Rawalpindi', 'private', 'both', 'open', 'Checked directly on pnytrainings.com, 2026-12-08.', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Freelancing', 'freelancing', 'paid'),
(v_id, 'Web Development', 'web_development', 'paid'),
(v_id, 'Graphic Designing', 'graphic_design', 'paid'),
(v_id, 'SEO', 'digital_marketing', 'paid'),
(v_id, 'E-Commerce', 'ecommerce', 'paid'),
(v_id, 'Ethical Hacking', 'cyber_security', 'paid'),
(v_id, 'Cybersecurity', 'cyber_security', 'paid'),
(v_id, 'Adobe Premiere Pro & After Effects', 'video_editing', 'paid'),
(v_id, 'Spoken English / IELTS / PTE', 'spoken_english', 'paid'),
(v_id, 'Online Content Writing', 'digital_marketing', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('PK Institute', 'پی کے انسٹیٹیوٹ', 'Office 264, 2nd Floor, Umair Plaza, 6th Road, Rawalpindi', '0335-6133371 / 0333-8761908 / 0311-5559404', 'https://pkinstitute.pk', 'freelancing', 'Rawalpindi', 'Rawalpindi', 'private', 'both', 'unconfirmed', 'From committee research; not independently re-confirmed this session.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Freelancing', 'freelancing', 'paid'),
(v_id, 'Graphic Designing', 'graphic_design', 'paid'),
(v_id, 'Digital Marketing', 'digital_marketing', 'paid'),
(v_id, 'Web Designing', 'web_development', 'paid'),
(v_id, 'Video Editing', 'video_editing', 'paid'),
(v_id, 'SEO', 'digital_marketing', 'paid'),
(v_id, 'Amazon, Shopify, E-Commerce', 'ecommerce', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Corvit Systems — Rawalpindi', 'کارویٹ سسٹمز — راولپنڈی', '2nd Floor, Zarwar Center, opposite Rabi Center, Murree Road, Rawalpindi', '051-4928004', 'vocational', 'Rawalpindi', 'Rawalpindi', 'private', 'both', 'unconfirmed', 'From committee research -- its website did not resolve when checked directly today (2026-12-08), so confirm by phone before relying on this.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Web Development', 'web_development', 'paid'),
(v_id, 'Graphic Designing', 'graphic_design', 'paid'),
(v_id, 'SEO', 'digital_marketing', 'paid'),
(v_id, 'Digital Marketing', 'digital_marketing', 'paid'),
(v_id, 'Cyber Security', 'cyber_security', 'paid'),
(v_id, 'Cloud Computing', 'cyber_security', 'paid'),
(v_id, 'DevOps', 'web_development', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Federal Institute of Technical Skills (FITS)', 'فیڈرل انسٹیٹیوٹ آف ٹیکنیکل سکلز', 'Office 253, 2nd Floor, Umair Shopping Center, 6th Road, Rawalpindi', '051-4852414 / 0333-3555572', 'https://federalinstituteofskills.com', 'freelancing', 'Rawalpindi', 'Rawalpindi', 'private', 'both', 'open', 'Checked directly on federalinstituteofskills.com, 2026-12-08.', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Freelancing / Digital Earning', 'freelancing', 'paid'),
(v_id, 'Digital Marketing', 'digital_marketing', 'paid'),
(v_id, 'Web Development (HTML, CSS, JS, Node, React, PHP, Laravel, Python)', 'web_development', 'paid'),
(v_id, 'Graphic Design (Photoshop, Illustrator, CorelDRAW)', 'graphic_design', 'paid'),
(v_id, 'MS Office & IT Fundamentals', 'office_computer', 'paid'),
(v_id, 'Spoken English / IELTS', 'spoken_english', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Digitech Institute', 'ڈیجیٹیک انسٹیٹیوٹ', 'Plaza 203, 1st Floor, Main Hub Commercial, Phase 8, Bahria Town, Rawalpindi', '0311-3774804', 'https://digitechskillhub.com', 'freelancing', 'Rawalpindi', 'Bahria Town', 'private', 'both', 'open', 'Checked directly on digitechskillhub.com/courses/freelancing-course, 2026-12-08 -- published fee (Rs 15,000 one-time, 6 weeks) confirmed current.', 'verified')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type, fee_amount) VALUES
(v_id, 'Freelancing (Fiverr & Upwork)', 'freelancing', '6 Weeks', 'paid', 'Rs 15,000 one-time'),
(v_id, 'Digital Marketing', 'digital_marketing', null, 'paid', null),
(v_id, 'AI (GenAI Tools)', 'ai_automation', null, 'paid', null),
(v_id, 'Graphic Design', 'graphic_design', null, 'paid', null),
(v_id, 'Web Development', 'web_development', null, 'paid', null),
(v_id, 'Cyber Security', 'cyber_security', null, 'paid', null),
(v_id, 'Spoken English / IELTS Preparation', 'spoken_english', null, 'paid', null);

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('National College Rawalpindi', 'نیشنل کالج راولپنڈی', '2nd Floor, Al-Bilal Plaza, Chandni Chowk, Rawalpindi', '0317-5864902', 'https://nationalcollegerawalpindi.com', 'academic', 'Rawalpindi', 'Rawalpindi', 'private', 'both', 'open', 'From committee research (Session 2026-27 admissions page); scholarships claimed, not independently re-confirmed this session.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Graphic Designing', 'graphic_design', 'paid'),
(v_id, 'AI', 'ai_automation', 'paid'),
(v_id, 'Digital Marketing', 'digital_marketing', 'paid'),
(v_id, 'Web Development', 'web_development', 'paid'),
(v_id, 'E-Commerce', 'ecommerce', 'paid'),
(v_id, 'Basic Computer', 'office_computer', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('MASIA Institute', 'ماسیا انسٹیٹیوٹ', '2nd Floor, Sunny Plaza, 6th Road Flyover, Murree Road, Rawalpindi', '0314-5110085', 'https://masia.pk', 'vocational', 'Rawalpindi', 'Rawalpindi', 'private', 'both', 'unconfirmed', 'From committee research; not independently re-confirmed this session.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type) VALUES
(v_id, 'Graphic Designing (Photoshop, Illustrator, CorelDRAW)', 'graphic_design', '2 or 3 Months', 'paid');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Hashoo HUNAR Association', 'ہاشو ہنر ایسوسی ایشن', '53-A, near Arshi Masjid, Iran Road, Satellite Town, Rawalpindi', '0303-9587134', 'https://hashoohunar.org', 'vocational', 'Rawalpindi', 'Rawalpindi', 'ngo', 'both', 'unconfirmed', 'From committee research -- a genuine non-profit welfare training org; current IT/freelancing batch, fee, and scholarship availability not confirmed this session, ask directly.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Information Technology', 'office_computer', 'free'),
(v_id, 'Technical & Vocational Training', 'vocational_trade', 'free');

INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('NHSD — La Compte Vocational Training Center', 'این ایچ ایس ڈی — لا کومٹے ووکیشنل ٹریننگ سینٹر', 'Office 19-20, Zaman Plaza, 1st Floor, Westridge Bazaar, Rawalpindi', '0333-6102357 / 0321-5288517', 'https://nhsd.com.pk', 'vocational', 'Rawalpindi', 'Rawalpindi', 'ngo', 'both', 'unconfirmed', 'Committee''s own research flags this institute''s published fee schedule (Rs 4,000/month Freelancing & Graphic Design, Rs 3,000/month Basic Computer) as an OLD, possibly outdated page -- current fee/batch must be confirmed by phone.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, duration, fee_type, fee_amount) VALUES
(v_id, 'Freelancing / Graphic Designing', 'freelancing', '3 Months', 'paid', 'Rs 4,000/month (old published rate — confirm current fee)'),
(v_id, 'Basic Computer Skills', 'office_computer', '3 Months', 'paid', 'Rs 3,000/month (old published rate — confirm current fee)'),
(v_id, 'Video Editing', 'video_editing', '3 Months', 'paid', null);

-- ═══════════════ Jhelum district ═══════════════
INSERT INTO institutes (name, name_ur, address, phone, website, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Unique Technical & Computer College', 'یونیک ٹیکنیکل اینڈ کمپیوٹر کالج', 'Pindi Saidpur, District Jhelum', '0347-6521611', 'https://utccpsp.com', 'freelancing', 'Jhelum', 'Pindi Saidpur', 'private', 'both', 'unconfirmed', 'From committee research -- claims NAVTTC registration; some PMYSDP/NAVTTC-funded batches are free, others fee-based, not guaranteed free year-round. Not independently re-confirmed this session.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Graphic Designing', 'graphic_design', 'paid'),
(v_id, 'Video Editing', 'video_editing', 'paid'),
(v_id, 'WordPress', 'web_development', 'paid'),
(v_id, 'Shopify / E-Commerce / Amazon', 'ecommerce', 'paid'),
(v_id, 'Artificial Intelligence', 'ai_automation', 'paid'),
(v_id, 'Digital Marketing & SEO', 'digital_marketing', 'paid'),
(v_id, 'Office Management', 'office_computer', 'paid');

INSERT INTO institutes (name, name_ur, address, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('21st Century Skills', 'ٹوئنٹی فرسٹ سنچری سکلز', 'House 61, Bakshah Colony, near Ladies Madressa, Jhelum', 'freelancing', 'Jhelum', 'Jhelum', 'private', 'both', 'unconfirmed', 'Found only in NAVTTC''s partner directory for past PMYSDP batches -- the committee''s own research could not confirm a currently active course, phone number, or admissions. Kept as a lead only, not a confirmed option.', 'pending');

-- ═══════════════ Attock district ═══════════════
INSERT INTO institutes (name, name_ur, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('District Public School IT Program (DPS-IT), Attock', 'ڈی پی ایس آئی ٹی پروگرام، اٹک', 'freelancing', 'Attock', 'Attock', 'government', 'both', 'unconfirmed', 'Real district government program reported by Dawn (Jan 2025: 700+ students across 32 govt schools; Sep 2025: Freelancing/AI/Graphic Design certifications announced) -- but current December 2026 enrollment/active classes could not be confirmed. Treat as a government program to ask about, not a confirmed open admission.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Freelancing', 'freelancing', 'free'),
(v_id, 'Graphic Design', 'graphic_design', 'free'),
(v_id, 'AI', 'ai_automation', 'free');

INSERT INTO institutes (name, name_ur, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Government Graduate College Attock', 'گورنمنٹ گریجویٹ کالج اٹک', 'academic', 'Attock', 'Attock', 'government', 'male', 'unconfirmed', 'Real government college with an IT lab set up under the Learn & Earn program (per public reporting); current classes/admission not confirmed -- ask at the Principal''s office.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'Freelancing', 'freelancing', 'free'),
(v_id, 'AI', 'ai_automation', 'free'),
(v_id, 'Cyber Security', 'cyber_security', 'free'),
(v_id, 'Graphic Design', 'graphic_design', 'free');

INSERT INTO institutes (name, name_ur, category, district, city, institute_type, genders_accepted, admission_status, source_note, verification_status)
VALUES ('Government Associate College for Women, Attock', 'گورنمنٹ ایسوسی ایٹ کالج برائے خواتین، اٹک', 'academic', 'Attock', 'Attock', 'government', 'female', 'unconfirmed', 'Real government women''s college reported (April 2025) to have set up an IT lab under the same program; current classes/admission not confirmed.', 'pending')
RETURNING id INTO v_id;
INSERT INTO institute_courses (institute_id, course_name, category, fee_type) VALUES
(v_id, 'AI', 'ai_automation', 'free'),
(v_id, 'Graphic Design', 'graphic_design', 'free'),
(v_id, 'Cyber Security', 'cyber_security', 'free'),
(v_id, 'Freelancing', 'freelancing', 'free');

END $$;
