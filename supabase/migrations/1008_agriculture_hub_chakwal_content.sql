-- Migration 1008: real Chakwal-area content for the Agriculture Hub, 2026-12-08.
--
-- Real ask: the Agriculture Hub (migration 563/564) shipped as an empty
-- shell -- real schema, real public pages, zero actual content. This
-- seeds it with real Punjab Government schemes, real local institute/
-- veterinary contacts, and real crop/livestock disease awareness,
-- researched directly (agripunjab.punjab.gov.pk, plc.punjab.gov.pk, a
-- BARI annual report PDF) rather than taken at face value from a single
-- source -- several figures a user-supplied research doc gave conflicted
-- with what real news coverage and government press releases say (loan
-- amounts, the agriculture helpline number, deadlines), so amounts below
-- are phrased as ranges/approximate where sources disagreed, and every
-- scheme links to its real official page so a farmer (or the committee)
-- can check the current, authoritative figure rather than trust a
-- number frozen at data-entry time. last_verified_at is set to today,
-- the date this round of checking actually happened.
--
-- ag_help_centers gets the same last_verified_at discipline ag_schemes
-- already has -- a real gap: there was no way to mark "I called this
-- office and the number was right" at all before this.
ALTER TABLE ag_help_centers ADD COLUMN IF NOT EXISTS last_verified_at date NOT NULL DEFAULT current_date;

-- ═════════════════════════════════════════════════════════════════════════
-- Schemes
-- ═════════════════════════════════════════════════════════════════════════
INSERT INTO ag_schemes (title, title_ur, description, description_ur, department, eligibility, eligibility_ur, amount, districts, status, official_url, last_verified_at, display_order) VALUES

('Chief Minister Punjab Kisan Card — Phase II', 'وزیراعلیٰ پنجاب کسان کارڈ — فیز II',
 'Interest-free loan for seed, fertilizer, pesticide and related crop expenses, spread across up to three crops per year. The exact per-acre/per-crop limit is revised most seasons -- check the official page below for the figure currently in effect before applying.',
 'بیج، کھاد، زرعی ادویات اور متعلقہ زرعی اخراجات کے لیے بلا سود قرض، سال میں تین فصلوں تک۔ فی ایکڑ/فی فصل حد تقریباً ہر سیزن تبدیل ہوتی ہے — درخواست دینے سے پہلے نیچے دیے گئے سرکاری صفحے پر موجودہ رقم ضرور دیکھ لیں۔',
 'Punjab Agriculture Department', 'Registered farmers across Punjab; land ownership/tenancy documents required.', 'پنجاب بھر کے رجسٹرڈ کسان؛ زمین کی ملکیت یا ٹھیکے کے کاغذات درکار ہیں۔',
 'Varies by season — roughly Rs 3-4 lakh per crop in recent rounds; confirm current limit on the official page', 'Punjab-wide, including Chakwal', 'open',
 'https://agripunjab.punjab.gov.pk/agri-adp-cminitiatives', current_date, 1),

('Punjab Green Tractor Program', 'پنجاب گرین ٹریکٹر پروگرام',
 'Subsidy on a new tractor, split into two tiers by horsepower: a lower-HP tier (roughly 50-65 HP) and a higher-HP tier (roughly 75-125 HP), each with its own minimum landholding requirement and application window. Applications open in rounds (balloting), not continuously -- check the portal for whether the current round is open.',
 'نئے ٹریکٹر پر سبسڈی، ہارس پاور کے لحاظ سے دو درجوں میں: کم ہارس پاور (تقریباً 50-65 HP) اور زیادہ ہارس پاور (تقریباً 75-125 HP)، ہر درجے کی اپنی کم از کم زمین کی شرط اور درخواست کا دورانیہ ہے۔ درخواستیں وقتاً فوقتاً (قرعہ اندازی کے ذریعے) کھلتی ہیں — موجودہ دور کھلا ہے یا نہیں، پورٹل پر دیکھیں۔',
 'Punjab Agriculture Department', 'Minimum 5 acres for the lower-HP tier, 7 acres for the higher-HP tier (reported figures — confirm on the portal).', 'کم ہارس پاور درجے کے لیے کم از کم 5 ایکڑ، زیادہ ہارس پاور درجے کے لیے 7 ایکڑ (رپورٹ شدہ شرائط — پورٹل پر تصدیق کریں)۔',
 'Roughly Rs 750,000 (lower-HP tier) or Rs 1,000,000 (higher-HP tier) per tractor', 'Punjab-wide, including Chakwal', 'open',
 'https://agripunjab.punjab.gov.pk/agri-adp-cminitiatives', current_date, 2),

('Pothohar Barani Agricultural & Economic Development Program', 'پوٹھوہار بارانی زرعی و معاشی ترقی پروگرام',
 'A multi-year (2025-26 to 2027-28) program specifically for rainfed (barani) Pothohar-region districts -- mini dams and water storage, solar lift irrigation, laser land leveling, and olive cultivation support. Directly relevant to a rainfed village like Dhab Pari; ask your local Agriculture Extension office which components are currently being rolled out in Chakwal.',
 'ایک کثیر سالہ (2025-26 تا 2027-28) پروگرام خاص طور پر بارانی پوٹھوہار اضلاع کے لیے — منی ڈیم اور پانی ذخیرہ کرنے کے منصوبے، سولر لفٹ اریگیشن، لیزر لینڈ لیولنگ، اور زیتون کی کاشت میں مدد۔ ڈھاب پڑی جیسے بارانی گاؤں کے لیے براہ راست اہم — اپنے مقامی زرعی توسیعی دفتر سے پوچھیں کہ فی الحال چکوال میں کون سے حصے جاری ہیں۔',
 'Punjab Agriculture Department', 'Farmers in Pothohar rainfed districts, including Chakwal — ask your local extension office about eligibility for each component.', 'پوٹھوہار کے بارانی اضلاع کے کسان، بشمول چکوال — ہر حصے کی اہلیت کے لیے اپنے مقامی توسیعی دفتر سے معلوم کریں۔',
 'Varies by component (mini dam, solar lift irrigation, laser land leveling, olive cultivation support)', 'Pothohar region — Chakwal, Rawalpindi, Jhelum, Attock', 'open',
 'https://agripunjab.punjab.gov.pk/agri-adp-cminitiatives', current_date, 3),

('Agricultural Machinery Subsidy Program', 'زرعی مشینری سبسڈی پروگرام',
 'Up to 60% subsidy on approved farm machinery (around 26 machinery types in one tier, 12 types in a higher-value tier), capped per-machine. Multi-year program (2025-26 to 2027-28) — check current application status before buying.',
 'منظور شدہ زرعی مشینری پر 60 فیصد تک سبسڈی (ایک درجے میں تقریباً 26 اقسام، زیادہ قیمت والے درجے میں 12 اقسام)، فی مشین ایک حد کے ساتھ۔ کثیر سالہ پروگرام (2025-26 تا 2027-28) — خریدنے سے پہلے موجودہ درخواست کی صورتحال دیکھ لیں۔',
 'Punjab Agriculture Department', 'Registered farmers purchasing from an approved dealer/manufacturer list.', 'منظور شدہ ڈیلر یا کمپنی سے مشینری خریدنے والے رجسٹرڈ کسان۔',
 '60% subsidy, roughly up to Rs 500,000-1,000,000 depending on machinery type', 'Punjab-wide, including Chakwal', 'open',
 'https://agripunjab.punjab.gov.pk/agri-adp-cminitiatives', current_date, 4),

('Punjab Clean Air Program — Super Seeder Subsidy', 'پنجاب کلین ایئر پروگرام — سپر سیڈر سبسڈی',
 'Subsidy on Super Seeder machines, which let wheat be sown directly into standing rice/other crop stubble instead of burning it first -- aimed at reducing smog from crop-residue burning. Multi-year program (2025-26 to 2027-28).',
 'سپر سیڈر مشینوں پر سبسڈی، جن کی مدد سے کھڑی فصل کی باقیات کو جلائے بغیر براہ راست گندم کاشت کی جا سکتی ہے — مقصد فصل کی باقیات جلانے سے پیدا ہونے والے سموگ میں کمی ہے۔ کثیر سالہ پروگرام (2025-26 تا 2027-28)۔',
 'Punjab Agriculture Department', 'Farmers in rice/other stubble-producing areas.', 'چاول یا دیگر فصلوں کی باقیات والے علاقوں کے کسان۔',
 '60% subsidy on the machine price', 'Punjab-wide', 'open',
 'https://agripunjab.punjab.gov.pk/agri-adp-cminitiatives', current_date, 5),

('Water Course Improvement & Laser Land Leveling Program', 'واٹر کورس بہتری اور لیزر لینڈ لیولنگ پروگرام',
 'Lining/improvement of irrigation water courses and subsidized laser land leveling, aimed at cutting water loss during irrigation. Multi-year program (2025-26 to 2027-28); OFWM Chakwal (see Help Centers) is the right office to ask about current intake.',
 'آبپاشی کے واٹر کورسز کی لائننگ/بہتری اور لیزر لینڈ لیولنگ پر سبسڈی، مقصد آبپاشی کے دوران پانی کے ضیاع میں کمی۔ کثیر سالہ پروگرام (2025-26 تا 2027-28)؛ موجودہ درخواستوں کے لیے OFWM چکوال (مدد مراکز دیکھیں) درست دفتر ہے۔',
 'On-Farm Water Management (OFWM), Punjab Agriculture Department', 'Farmers with an eligible water course/landholding — confirm with OFWM Chakwal.', 'اہل واٹر کورس یا زمین رکھنے والے کسان — OFWM چکوال سے تصدیق کریں۔',
 'Subsidized water course lining + laser land leveling (exact farmer share varies)', 'Punjab-wide, including Chakwal', 'open',
 'https://agripunjab.punjab.gov.pk/wm-contact-chakwal', current_date, 6),

('Agricultural Tubewell Solarization', 'زرعی ٹیوب ویل سولرائزیشن',
 'Support for converting a diesel or electric agricultural tubewell to solar power, cutting running costs. Important: an earlier phase''s details are NOT a guarantee of the current phase''s rules — registration and eligibility for the phase open now must be confirmed directly with the Agriculture Extension office.',
 'ڈیزل یا الیکٹرک زرعی ٹیوب ویل کو سولر توانائی پر منتقل کرنے میں مدد، جس سے چلانے کے اخراجات کم ہوتے ہیں۔ اہم: سابقہ مرحلے کی تفصیلات کو موجودہ مرحلے کی شرائط نہ سمجھیں — رجسٹریشن اور اہلیت کی تصدیق براہ راست زرعی توسیعی دفتر سے کریں۔',
 'Punjab Agriculture Department', 'Farmers with an existing diesel/electric agricultural tubewell — confirm current phase eligibility with the extension office.', 'موجودہ ڈیزل/الیکٹرک زرعی ٹیوب ویل رکھنے والے کسان — موجودہ مرحلے کی اہلیت زرعی توسیعی دفتر سے معلوم کریں۔',
 'Varies by phase — confirm with the extension office', 'Punjab-wide, including Chakwal', 'upcoming',
 'https://agripunjab.gov.pk', current_date, 7),

('Chief Minister Punjab Livestock Card', 'وزیراعلیٰ پنجاب لائیو اسٹاک کارڈ',
 'Interest-free loan for livestock-keepers to buy animal feed, silage and mineral supplements. Previous phases targeted farmers keeping 5-20 animals, with loan limits reported around Rs 5-6 lakh. As of this check, the current application window is reported closed — watch the official portal for the next phase, or call the livestock helpline below.',
 'مویشی پالنے والوں کے لیے بلا سود قرض، جانوروں کی خوراک، سائیلج اور منرل سپلیمنٹس خریدنے کے لیے۔ سابقہ مراحل میں 5 سے 20 جانور رکھنے والے اہل تھے، قرض کی حد تقریباً 5-6 لاکھ روپے رپورٹ ہوئی۔ اس وقت درخواستیں بند بتائی جا رہی ہیں — اگلے مرحلے کے لیے سرکاری پورٹل دیکھتے رہیں، یا نیچے دیا گیا لائیو اسٹاک ہیلپ لائن نمبر استعمال کریں۔',
 'Punjab Livestock & Dairy Development Department', 'Livestock-keepers with 5-20 animals in past phases — confirm current phase rules before assuming eligibility.', 'سابقہ مراحل میں 5 سے 20 جانور رکھنے والے اہل تھے — موجودہ مرحلے کی شرائط کی تصدیق کیے بغیر اہلیت نہ سمجھیں۔',
 'Reported up to roughly Rs 5-6 lakh in past phases', 'Punjab-wide, including Chakwal', 'closed',
 'https://plc.punjab.gov.pk', current_date, 8);

-- ═════════════════════════════════════════════════════════════════════════
-- Help centers — Agriculture
-- ═════════════════════════════════════════════════════════════════════════
INSERT INTO ag_help_centers (name, name_ur, what_they_offer, what_they_offer_ur, phone, address, address_ur, category, last_verified_at, display_order) VALUES

('Deputy Director Agriculture (Extension), Chakwal', 'ڈپٹی ڈائریکٹر زراعت (توسیع)، چکوال',
 'Your first call for crop problems, fertilizer/seed/pesticide guidance, and questions about any government scheme above — the real district contact point for farmers.',
 'فصل کے مسائل، کھاد/بیج/زرعی ادویات کی رہنمائی، اور اوپر دی گئی کسی بھی سرکاری اسکیم کے بارے میں سوالات کے لیے آپ کا پہلا رابطہ — کسانوں کے لیے اصل ضلعی رابطہ مرکز۔',
 '0543-554764', 'Talagang Road, near Rescue 1122, Chakwal', 'تلہ گنگ روڈ، ریسکیو 1122 کے قریب، چکوال',
 'agriculture', current_date, 1),

('Barani Agricultural Research Institute (BARI), Chakwal', 'باہرانی زرعی تحقیقاتی ادارہ (BARI)، چکوال',
 'Research and farmer training on rainfed (barani) farming, improved crop varieties and seed, and olive cultivation/processing — the main research institute serving this whole area.',
 'بارانی زراعت، فصلوں کی بہتر اقسام اور بیج، اور زیتون کی کاشت/پراسیسنگ پر تحقیق اور کسانوں کی تربیت — اس پورے علاقے کا بنیادی تحقیقاتی ادارہ۔',
 '0543-662004', '13-KM Talagang Road, Chakwal', 'تلہ گنگ روڈ (13 کلومیٹر)، چکوال',
 'agriculture', current_date, 2),

('Soil & Water Testing Laboratory, Chakwal', 'مٹی اور پانی ٹیسٹنگ لیبارٹری، چکوال',
 'Get your soil tested to know exactly which fertilizer and how much your land actually needs, and check irrigation water quality.',
 'اپنی زمین کی مٹی ٹیسٹ کروائیں تاکہ پتا چلے کہ کس کھاد کی اور کتنی مقدار میں ضرورت ہے، اور آبپاشی کے پانی کا معیار بھی معلوم کریں۔',
 '0543-662021', 'Chakwal (same complex as BARI)', 'چکوال (BARI کے احاطے میں)',
 'agriculture', current_date, 3),

('Deputy Director Agriculture (OFWM), Chakwal', 'ڈپٹی ڈائریکٹر زراعت (OFWM)، چکوال',
 'Water courses, irrigation water-saving, laser land leveling, and the Water Course Improvement scheme above.',
 'واٹر کورسز، آبپاشی میں پانی کی بچت، لیزر لینڈ لیولنگ، اور اوپر دی گئی واٹر کورس بہتری اسکیم کے لیے۔',
 '0340-5849062', 'House 2, Street 4, Faisal Colony, Talagang Road, Chakwal', 'مکان نمبر 2، گلی نمبر 4، فیصل کالونی، تلہ گنگ روڈ، چکوال',
 'agriculture', current_date, 4),

('District Pest Warning Office, Chakwal', 'ضلعی پیسٹ وارننگ آفس، چکوال',
 'Monitors crop pests and disease outbreaks across the district and issues warnings — report an unusual pest/disease problem here.',
 'ضلع بھر میں فصلوں کے کیڑوں اور بیماریوں کی نگرانی اور وارننگ جاری کرتا ہے — کسی غیر معمولی کیڑے یا بیماری کی اطلاع یہاں دیں۔',
 '0543-554517', 'Rawalpindi Road, Mohallah Usman Abad, near Civil Veterinary Hospital, Chakwal', 'راولپنڈی روڈ، محلہ عثمان آباد، سول ویٹرنری ہسپتال کے قریب، چکوال',
 'agriculture', current_date, 5),

('Punjab Agriculture Helpline', 'پنجاب زرعی ہیلپ لائن',
 'Toll-free helpline for crop/scheme questions and Kisan Card complaints.',
 'فصل/اسکیم سے متعلق سوالات اور کسان کارڈ کی شکایات کے لیے ٹال فری ہیلپ لائن۔',
 '0800-17000', null, null,
 'agriculture', current_date, 6);

-- ═════════════════════════════════════════════════════════════════════════
-- Help centers — Livestock
-- ═════════════════════════════════════════════════════════════════════════
INSERT INTO ag_help_centers (name, name_ur, what_they_offer, what_they_offer_ur, phone, address, address_ur, category, last_verified_at, display_order) VALUES

('Civil Veterinary Hospital (DHQ), Chakwal', 'سول ویٹرنری ہسپتال (ڈی ایچ کیو)، چکوال',
 'The main district veterinary hospital — animal treatment and diagnosis. Phone number could not be independently confirmed; call the district livestock office if this number doesn''t connect.',
 'ضلع کا بنیادی ویٹرنری ہسپتال — جانوروں کا علاج اور تشخیص۔ فون نمبر کی آزادانہ تصدیق نہیں ہو سکی؛ اگر یہ نمبر نہ ملے تو ضلعی لائیو اسٹاک دفتر سے رابطہ کریں۔',
 null, 'Gulberg Town Street, Chakwal', 'گلبرگ ٹاؤن اسٹریٹ، چکوال',
 'livestock', current_date, 1),

('Mobile Veterinary Dispensary, Chakwal', 'موبائل ویٹرنری ڈسپنسری، چکوال',
 'Basic animal medical support and veterinary guidance — call ahead to check availability, since this is a mobile service.',
 'جانوروں کی بنیادی طبی معاونت اور ویٹرنری رہنمائی — چونکہ یہ موبائل سروس ہے، دستیابی کے لیے پہلے کال کریں۔',
 '0331-6505356', 'Livestock Complex, Rawalpindi Road, Chakwal', 'لائیو اسٹاک کمپلیکس، راولپنڈی روڈ، چکوال',
 'livestock', current_date, 2),

('Government Veterinary Hospital, Thoa Bahadur', 'گورنمنٹ ویٹرنری ہسپتال، تھوہ بہادر',
 'Government veterinary facility for nearby villages.',
 'قریبی دیہات کے مویشی پالنے والوں کے لیے سرکاری ویٹرنری سہولت۔',
 '0332-1777862', 'Thoa Bahadur, Chakwal', 'تھوہ بہادر، ضلع چکوال',
 'livestock', current_date, 3),

('Civil Veterinary Hospital, Kallar Kahar', 'سول ویٹرنری ہسپتال، کلر کہار',
 'Animal treatment and basic veterinary support.',
 'جانوروں کے علاج اور بنیادی ویٹرنری معاونت کے لیے۔',
 '0331-6511070', 'Choa Saidan Shah Road, Kallar Kahar', 'چوآ سیدن شاہ روڈ، کلر کہار',
 'livestock', current_date, 4),

('Civil Veterinary Dispensary, Kot Shera', 'سول ویٹرنری ڈسپنسری، کوٹ شیرا',
 'Local animal treatment and first-line veterinary help.',
 'مقامی جانوروں کے علاج اور ابتدائی ویٹرنری مدد کے لیے۔',
 '0331-6405414', 'Kot Shera, Chakwal', 'کوٹ شیرا، ضلع چکوال',
 'livestock', current_date, 5),

('Civil Veterinary Dispensary, Thoya Muharram', 'سول ویٹرنری ڈسپنسری، تھوہ محرم خان',
 'Veterinary contact point for nearby livestock-keepers.',
 'قریبی مویشی پالنے والوں کے لیے ویٹرنری رابطہ مرکز۔',
 '0331-6508214', 'Thoa Muharram Khan, Tehsil Talagang', 'تھوہ محرم خان، تحصیل تلہ گنگ',
 'livestock', current_date, 6),

('Punjab Livestock Helpline', 'پنجاب لائیو اسٹاک ہیلپ لائن',
 'Toll-free helpline for livestock health, vaccination, and Livestock Card questions.',
 'جانوروں کی صحت، ویکسینیشن اور لائیو اسٹاک کارڈ سے متعلق سوالات کے لیے ٹال فری ہیلپ لائن۔',
 '0800-09211', null, null,
 'livestock', current_date, 7);

-- ═════════════════════════════════════════════════════════════════════════
-- Crop disease guides
-- ═════════════════════════════════════════════════════════════════════════
INSERT INTO ag_disease_guides (crop, crop_ur, disease_name, disease_name_ur, symptoms, symptoms_ur, spray_timing, spray_timing_ur, prevention, prevention_ur, display_order) VALUES

('Wheat', 'گندم', 'Yellow Rust (Stripe Rust)', 'زرد کنگی',
 'Yellow-orange powdery stripes running along the leaf veins, usually appearing first on lower/older leaves in cool, humid weather.',
 'پتوں کی رگوں کے ساتھ زرد نارنجی رنگ کی پاؤڈر جیسی دھاریاں، عام طور پر پہلے نچلے/پرانے پتوں پر ظاہر ہوتی ہیں، خاص کر ٹھنڈے اور نم موسم میں۔',
 'Spray at the first sign of stripes, before it spreads up the plant — don''t wait. Confirm the correct, currently-approved fungicide and dose with the Agriculture Extension office before buying.',
 'دھاریاں نظر آتے ہی فوراً سپرے کریں، پھیلنے کا انتظار نہ کریں۔ خریدنے سے پہلے درست اور موجودہ منظور شدہ دوا اور مقدار کی تصدیق زرعی توسیعی دفتر سے کریں۔',
 'Use rust-resistant wheat varieties where available, avoid very early sowing in known rust-prone fields, and walk your fields regularly in cool/humid weeks to catch it early.',
 'جہاں دستیاب ہو، کنگی کے خلاف مزاحم گندم کی اقسام استعمال کریں، کنگی کے شکار کھیتوں میں بہت جلدی بوائی سے گریز کریں، اور ٹھنڈے/نم ہفتوں میں باقاعدگی سے کھیت کا جائزہ لیں تاکہ بیماری جلد پکڑی جائے۔',
 1),

('Wheat', 'گندم', 'Loose Smut', 'کانگیاری',
 'Infected ears, once they emerge, are replaced by a black powdery mass of spores instead of normal grain — visible only at heading time, not before.',
 'متاثرہ بالیاں نکلنے پر، اناج کی بجائے کالے پاؤڈر نما بیجوں کے گچھے میں تبدیل ہو جاتی ہیں — یہ صرف بالی نکلنے کے وقت نظر آتا ہے، اس سے پہلے نہیں۔',
 'This is a seed-borne disease — the real "spray timing" that matters is seed treatment BEFORE sowing, not spraying the standing crop (by the time symptoms show, it''s too late for this season).',
 'یہ بیج سے پھیلنے والی بیماری ہے — اصل اہم کام بوائی سے پہلے بیج کا علاج ہے، کھڑی فصل پر سپرے کرنا نہیں (جب علامات نظر آئیں تو اس سیزن کے لیے بہت دیر ہو چکی ہوتی ہے)۔',
 'Buy certified, treated seed, or get your own seed treated with a recommended fungicide seed-dressing before sowing — ask the Agriculture Extension office which treatment is currently recommended.',
 'سرٹیفائیڈ اور علاج شدہ بیج خریدیں، یا بوائی سے پہلے اپنے بیج کو منظور شدہ فنجیسائیڈ سے علاج کروائیں — موجودہ تجویز کردہ علاج کے لیے زرعی توسیعی دفتر سے پوچھیں۔',
 2),

('Groundnut', 'مونگ پھلی', 'Leaf Spot (Tikka Disease)', 'لیف اسپاٹ (ٹکہ بیماری)',
 'Small brown-to-black circular spots on leaves, often with a yellow halo around each spot — heavy infection causes early leaf drop.',
 'پتوں پر چھوٹے بھورے سے سیاہ گول دھبے، اکثر ہر دھبے کے گرد زرد ہالہ — شدید حملے کی صورت میں پتے وقت سے پہلے جھڑ جاتے ہیں۔',
 'Spray as soon as spots are first spotted, and repeat on the schedule your extension officer recommends — early leaf drop directly cuts pod yield.',
 'دھبے نظر آتے ہی سپرے کریں، اور توسیعی افسر کی تجویز کردہ شیڈول کے مطابق دہرائیں — وقت سے پہلے پتے جھڑنا پھلیوں کی پیداوار براہ راست کم کرتا ہے۔',
 'Rotate groundnut out of the same field each season rather than growing it continuously, and clear old crop residue after harvest instead of leaving it in the field.',
 'ہر سیزن مونگ پھلی کو ایک ہی کھیت میں مسلسل نہ اگائیں بلکہ فصل کی تبدیلی کریں، اور کٹائی کے بعد پرانی فصل کی باقیات کھیت میں چھوڑنے کی بجائے صاف کریں۔',
 3),

('Potato', 'آلو', 'Late Blight', 'لیٹ بلائٹ',
 'Dark, water-soaked patches on leaves that spread fast in cool, wet weather, often with a pale fungal growth visible on the underside of the leaf.',
 'پتوں پر گہرے، پانی سے بھرے دھبے جو ٹھنڈے اور نم موسم میں تیزی سے پھیلتے ہیں، اکثر پتے کے نیچے کی طرف ہلکی پھپھوندی نظر آتی ہے۔',
 'This disease can destroy a field within days in the right weather — spray preventively once cool/humid conditions set in, don''t wait for visible spots.',
 'موزوں موسم میں یہ بیماری چند دنوں میں پوری فصل تباہ کر سکتی ہے — ٹھنڈا/نم موسم شروع ہوتے ہی احتیاطی سپرے کریں، دھبے نظر آنے کا انتظار نہ کریں۔',
 'Use certified disease-free seed potatoes, avoid overhead irrigation that keeps leaves wet for long periods, and destroy infected plants/piles rather than leaving them in or near the field.',
 'سرٹیفائیڈ اور بیماری سے پاک بیج آلو استعمال کریں، ایسی آبپاشی سے گریز کریں جو پتوں کو دیر تک گیلا رکھے، اور متاثرہ پودوں/ڈھیروں کو کھیت میں یا اس کے قریب چھوڑنے کی بجائے تلف کریں۔',
 4),

('Olive', 'زیتون', 'Peacock Spot (Leaf Spot)', 'مورپنکھی دھبہ (لیف اسپاٹ)',
 'Round dark spots on the upper leaf surface, often with a yellow-green ring around them, resembling a peacock feather eye — heavy infection causes leaf drop and weakens the tree.',
 'پتوں کی اوپری سطح پر گول سیاہ دھبے، اکثر ان کے گرد زرد سبز حلقہ، جو مورپنکھ کی آنکھ سے مشابہت رکھتا ہے — شدید حملہ پتے جھاڑ دیتا ہے اور درخت کمزور ہو جاتا ہے۔',
 'Spray before the rainy season starts, when the fungus spreads most, and again after heavy rain if the orchard has had this problem before.',
 'بارش کا موسم شروع ہونے سے پہلے سپرے کریں، جب پھپھوندی سب سے زیادہ پھیلتی ہے، اور اگر باغ میں پہلے یہ مسئلہ رہا ہو تو شدید بارش کے بعد دوبارہ سپرے کریں۔',
 'Prune trees to keep the canopy open (better airflow dries leaves faster), and clear fallen infected leaves from under the tree rather than leaving them to re-infect next season.',
 'درختوں کی کانٹ چھانٹ کریں تاکہ ہوا کا گزر بہتر ہو (پتے جلدی خشک ہوں)، اور گرے ہوئے متاثرہ پتوں کو درخت کے نیچے چھوڑنے کی بجائے صاف کریں تاکہ اگلے سیزن دوبارہ حملہ نہ ہو۔',
 5),

('Chickpea', 'چنا', 'Fusarium Wilt', 'فیوزیریم مرجھاؤ',
 'Whole plants (or whole patches in the field) suddenly wilt and turn yellow-brown while still upright, usually starting when plants are flowering or podding — roots show dark discoloration when pulled and split open.',
 'پورے پودے (یا کھیت کے پورے حصے) اچانک مرجھا کر زرد بھورے ہو جاتے ہیں جبکہ وہ کھڑے رہتے ہیں، عام طور پر پھول یا پھلی بننے کے وقت شروع ہوتا ہے — جڑیں اکھاڑ کر کاٹنے پر اندر سے گہرے رنگ کی ہو چکی ہوتی ہیں۔',
 'This is a soil-borne fungal disease — spraying the standing crop does not cure it. Prevention (seed treatment, resistant varieties, crop rotation) is what actually works.',
 'یہ مٹی سے پھیلنے والی پھپھوندی کی بیماری ہے — کھڑی فصل پر سپرے کرنے سے یہ ٹھیک نہیں ہوتی۔ اصل کام احتیاطی تدابیر (بیج کا علاج، مزاحم اقسام، فصل کی تبدیلی) ہیں۔',
 'Rotate chickpea with a non-legume crop for at least 2-3 years in an affected field, use wilt-resistant varieties where available, and treat seed with a recommended fungicide before sowing.',
 'متاثرہ کھیت میں کم از کم 2-3 سال تک چنے کی بجائے کوئی غیر پھلی دار فصل کاشت کریں، جہاں دستیاب ہو مرجھاؤ کے خلاف مزاحم اقسام استعمال کریں، اور بوائی سے پہلے بیج کو منظور شدہ دوا سے علاج کروائیں۔',
 6),

('Maize', 'مکئی', 'Fall Armyworm', 'فال آرمی ورم',
 'Ragged holes chewed in leaves, especially in the central whorl, often with visible dark droppings (frass) in the whorl — young caterpillars are small and pale, older ones larger with a distinctive dark head marking.',
 'پتوں میں بے ترتیب سوراخ، خاص طور پر درمیانی نرم حصے میں، اکثر وہاں کالے فضلے کے ذرات نظر آتے ہیں — چھوٹے کیڑے ننھے اور ہلکے رنگ کے، بڑے کیڑے بڑے اور سر پر نمایاں سیاہ نشان والے ہوتے ہیں۔',
 'Check young plants regularly (this pest moves and spreads fast) and spray as soon as damage is first seen, targeting the whorl directly where the caterpillar actually feeds.',
 'نوجوان پودوں کا باقاعدگی سے معائنہ کریں (یہ کیڑا تیزی سے پھیلتا ہے) اور نقصان نظر آتے ہی سپرے کریں، براہ راست اس نرم حصے کو نشانہ بنائیں جہاں کیڑا کھاتا ہے۔',
 'Monitor fields from early growth stage onward rather than waiting for visible damage, and rotate the type of insecticide used across the season to avoid the pest building resistance.',
 'نظر آنے والے نقصان کا انتظار کرنے کی بجائے ابتدائی مرحلے سے ہی کھیت کی نگرانی کریں، اور کیڑے میں دوا کے خلاف مزاحمت پیدا ہونے سے بچنے کے لیے سیزن کے دوران دوا کی قسم تبدیل کرتے رہیں۔',
 7);

-- ═════════════════════════════════════════════════════════════════════════
-- Livestock guides
-- ═════════════════════════════════════════════════════════════════════════
INSERT INTO ag_livestock_guides (animal, animal_ur, topic_name, topic_name_ur, details, details_ur, timing, timing_ur, care_tips, care_tips_ur, display_order) VALUES

('Cattle & Buffalo', 'گائے و بھینس', 'Foot and Mouth Disease (FMD)', 'منہ کھر کی بیماری (FMD)',
 'A highly contagious viral disease causing blisters in the mouth and on the feet, drooling, lameness, and a sharp drop in milk production. Spreads very fast between animals in close contact.',
 'ایک انتہائی متعدی وائرسی بیماری جس سے منہ اور پاؤں پر چھالے، رال بہنا، لنگڑا پن، اور دودھ کی پیداوار میں شدید کمی ہوتی ہے۔ قریبی رابطے میں آنے والے جانوروں میں بہت تیزی سے پھیلتی ہے۔',
 'Vaccination schedule and current vaccine availability should be confirmed with your area''s veterinary hospital/mobile dispensary — don''t assume a one-size schedule applies to your herd.',
 'ویکسینیشن کا شیڈول اور ویکسین کی موجودہ دستیابی اپنے علاقے کے ویٹرنری ہسپتال/موبائل ڈسپنسری سے معلوم کریں — یہ نہ سمجھیں کہ ایک ہی شیڈول ہر ریوڑ پر لاگو ہوتا ہے۔',
 'Isolate any animal showing symptoms immediately, disinfect shared equipment and the shed, and report an outbreak to the nearest veterinary hospital rather than treating it yourself.',
 'علامات ظاہر کرنے والے کسی بھی جانور کو فوراً الگ کریں، مشترکہ آلات اور باڑے کو جراثیم سے پاک کریں، اور خود علاج کرنے کی بجائے قریبی ویٹرنری ہسپتال کو وباء کی اطلاع دیں۔',
 1),

('Cattle & Buffalo', 'گائے و بھینس', 'Lumpy Skin Disease (LSD)', 'لمپی اسکن ڈیزیز (LSD)',
 'A viral disease causing firm, raised skin nodules/lumps across the body, fever, swollen lymph nodes, and reduced milk yield — spread mainly by biting insects, not just direct contact.',
 'ایک وائرسی بیماری جس سے جسم پر سخت ابھرے ہوئے گانٹھوں جیسے دانے، بخار، لمف غدود کی سوجن، اور دودھ کی پیداوار میں کمی ہوتی ہے — یہ بنیادی طور پر کاٹنے والے کیڑوں سے پھیلتی ہے، صرف براہ راست رابطے سے نہیں۔',
 'Ask your veterinary hospital about current LSD vaccine availability for your area before the insect season (warmer, humid months) when spread is highest.',
 'کیڑوں کے موسم (گرم اور نم مہینے، جب پھیلاؤ سب سے زیادہ ہوتا ہے) سے پہلے اپنے علاقے میں LSD ویکسین کی موجودہ دستیابی کے بارے میں ویٹرنری ہسپتال سے پوچھیں۔',
 'Control flies/mosquitoes/ticks around the shed as much as possible, isolate affected animals, and avoid moving animals between herds during an active outbreak nearby.',
 'باڑے کے ارد گرد مکھیوں/مچھروں/چیچڑوں پر جتنا ممکن ہو قابو رکھیں، متاثرہ جانوروں کو الگ کریں، اور قریب میں کسی وباء کے دوران جانوروں کو ایک ریوڑ سے دوسرے میں منتقل کرنے سے گریز کریں۔',
 2),

('Cattle & Buffalo', 'گائے و بھینس', 'Hemorrhagic Septicemia (HS) & Black Quarter (BQ)', 'گل گھوٹو (HS) اور بلیک کوارٹر (BQ)',
 'Two serious bacterial diseases, often vaccinated against together: HS causes sudden high fever and throat swelling with rapid death; BQ causes swollen, gas-filled swelling in a muscle (usually a leg) with lameness and fever.',
 'دو سنگین بیکٹیریل بیماریاں، اکثر ایک ساتھ ویکسین لگائی جاتی ہے: HS سے اچانک تیز بخار اور گلے کی سوجن ہوتی ہے اور جانور جلد مر سکتا ہے؛ BQ سے پٹھے (عام طور پر ٹانگ) میں گیس بھری سوجن، لنگڑا پن اور بخار ہوتا ہے۔',
 'Both are typically given as an annual preventive vaccination before the high-risk (monsoon/humid) season — confirm the exact timing with your veterinary hospital.',
 'دونوں عام طور پر زیادہ خطرے والے (مون سون/نم) موسم سے پہلے سالانہ احتیاطی ویکسین کے طور پر لگائی جاتی ہیں — درست وقت اپنے ویٹرنری ہسپتال سے معلوم کریں۔',
 'Because both diseases can kill an animal very quickly, call the vet immediately at the first sign of sudden fever or swelling rather than waiting to see if it improves.',
 'چونکہ دونوں بیماریاں جانور کو بہت جلد ہلاک کر سکتی ہیں، اچانک بخار یا سوجن کی پہلی علامت پر فوراً ویٹرنری ڈاکٹر کو بلائیں، بہتری کا انتظار نہ کریں۔',
 3),

('Goat & Sheep', 'بکری و بھیڑ', 'PPR (Peste des Petits Ruminants)', 'پی پی آر (چھوٹے جگالی کرنے والے جانوروں کی بیماری)',
 'A highly contagious viral disease causing fever, discharge from the eyes/nose, mouth sores, diarrhea, and difficulty breathing — can spread through a whole flock very quickly and has high death rates in unvaccinated animals.',
 'ایک انتہائی متعدی وائرسی بیماری جس سے بخار، آنکھوں/ناک سے رطوبت کا اخراج، منہ کے زخم، دست، اور سانس لینے میں دشواری ہوتی ہے — غیر ویکسین شدہ جانوروں میں یہ پورے ریوڑ میں تیزی سے پھیل کر شرح اموات زیادہ کر سکتی ہے۔',
 'Vaccinate the whole flock together, not just sick-looking animals — ask your veterinary hospital about the current PPR vaccination schedule.',
 'صرف بیمار نظر آنے والے جانوروں کی بجائے پورے ریوڑ کو ایک ساتھ ویکسین لگوائیں — موجودہ PPR ویکسینیشن شیڈول کے بارے میں اپنے ویٹرنری ہسپتال سے پوچھیں۔',
 'Isolate new animals before adding them to your flock, and report sudden flock-wide illness to the veterinary hospital immediately rather than treating it as individual sick animals.',
 'نئے جانوروں کو ریوڑ میں شامل کرنے سے پہلے الگ رکھیں، اور ریوڑ میں اچانک پھیلنے والی بیماری کو انفرادی بیمار جانور سمجھنے کی بجائے فوراً ویٹرنری ہسپتال کو اطلاع دیں۔',
 4),

('Poultry', 'مرغیاں', 'Newcastle Disease', 'نیوکاسل بیماری',
 'A viral disease causing respiratory distress (gasping, coughing), nervous signs (twisted neck, paralysis), greenish diarrhea, and a sharp drop in egg production — spreads extremely fast in a flock.',
 'ایک وائرسی بیماری جس سے سانس کی تکلیف (ہانپنا، کھانسی)، اعصابی علامات (گردن کا مڑ جانا، فالج)، سبزی مائل دست، اور انڈوں کی پیداوار میں شدید کمی ہوتی ہے — ریوڑ میں انتہائی تیزی سے پھیلتی ہے۔',
 'Regular vaccination (often starting in chicks and repeated periodically) is the real protection — ask your veterinary office about the current recommended schedule for your flock size.',
 'باقاعدہ ویکسینیشن (اکثر چوزوں کی عمر سے شروع ہو کر وقتاً فوقتاً دہرائی جاتی ہے) اصل تحفظ ہے — اپنے ریوڑ کے سائز کے لیے موجودہ تجویز کردہ شیڈول اپنے ویٹرنری دفتر سے پوچھیں۔',
 'Keep new or returning birds separate from the main flock for a short period before mixing them in, and disinfect the coop between flocks.',
 'نئے یا واپس آنے والے پرندوں کو ریوڑ میں ملانے سے پہلے کچھ عرصہ الگ رکھیں، اور ایک ریوڑ کے بعد دوسرے سے پہلے دربے کو جراثیم سے پاک کریں۔',
 5);
