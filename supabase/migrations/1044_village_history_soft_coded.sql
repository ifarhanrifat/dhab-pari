-- Real ask, 2026-12-11: the About page's "Village History" paragraphs
-- were hardcoded i18n template strings (x.villageHistoryP1/P2, with
-- {name}/{district}/{province}/{established} placeholders), not
-- editable anywhere in Admin Settings -- unlike about_text/vision/
-- mission, which already are. Seeded with the exact same text those
-- templates already render for dhab-pari (confirmed word-for-word
-- identical), so this changes nothing visible yet -- it only makes it
-- editable going forward, same fallback pattern as about_text: a
-- tenant with this left blank still sees the old generic template.
INSERT INTO site_settings (key, value, description) VALUES
  ('village_history_p1', 'Dhab Pari is a historic village located in District Chakwal, Punjab, Pakistan. Nestled in the Potohar Plateau, the village has been home to resilient communities for generations, with agriculture and livestock as the backbone of its economy.', 'About page: Village History, first paragraph (English)'),
  ('village_history_p1_ur', 'ڈھاب پڑی ضلع Chakwal، Punjab، پاکستان میں واقع ایک تاریخی گاؤں ہے۔ پوٹھوہار کے سطح مرتفع میں واقع یہ گاؤں نسل در نسل مضبوط اور باہمت برادریوں کا مسکن رہا ہے، جہاں زراعت اور مویشی پالنا معیشت کی بنیاد ہیں۔', 'About page: Village History, first paragraph (Urdu)'),
  ('village_history_p2', 'In 2018, a group of dedicated villagers established the Water & Welfare Committee to address critical infrastructure needs — starting with clean water supply, street lighting, and road construction. What began as a small initiative has grown into a community-driven transparency portal serving hundreds of households.', 'About page: Village History, second paragraph (English)'),
  ('village_history_p2_ur', '2018 میں گاؤں کے چند بااخلاص افراد نے واٹر اینڈ ویلفیئر کمیٹی قائم کی تاکہ بنیادی سہولیات کی کمی کو دور کیا جا سکے — صاف پانی کی فراہمی، گلیوں کی روشنی اور سڑکوں کی تعمیر سے آغاز ہوا۔ جو ایک چھوٹی سی کوشش کے طور پر شروع ہوا، وہ آج سینکڑوں گھرانوں کی خدمت کرنے والا ایک کمیونٹی پر مبنی شفاف پورٹل بن چکا ہے۔', 'About page: Village History, second paragraph (Urdu)')
ON CONFLICT (tenant_id, key) DO NOTHING;
