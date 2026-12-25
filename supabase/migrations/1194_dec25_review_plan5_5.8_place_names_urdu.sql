-- Plan 5, item 5.8: "Place names in Urdu" (R6, S4).
-- Review: "'Peshawar', 'Karachi' and 'GT Road Terminal' are in
-- English on the staff side, the city list mixes both, and the
-- village is spelled 'ڈھاب پری' instead of 'ڈھاب پڑی'."
--
-- The village-spelling part was already fixed in an earlier pass
-- (tenants.name_ur is correctly 'ڈھاب پڑی' live, used via useSite())
-- -- the only remaining wrong spelling was a dead, unused i18n key
-- (vp.myAreaOriginLabel), fixed directly in messages.ts, no migration
-- needed for that part.
--
-- Confirmed live: 23 of 28 route_stops rows have no label_ur at all,
-- including every major city/terminal name (Peshawar x3, Karachi x3,
-- Lahore, Multan, plus named terminals). Wherever these feed a city
-- picker built from distinct stop labels, that's also the "city list
-- mixes both" symptom -- some rows have an Urdu label, most don't,
-- so the same list shows whichever language each individual row
-- happens to have. 3 vehicle_routes rows also have no origin_ur/
-- destination_ur. Backfilling the real city/terminal names (not the
-- handful of free-text reverse-geocoded pin addresses also missing
-- label_ur, like "Mian Mair, Chakwal District, Punjab" -- those
-- aren't canonical place names and are left as a smaller, lower-
-- value gap).

update route_stops set label_ur = 'پشاور' where label = 'Peshawar' and label_ur is null;
update route_stops set label_ur = 'کراچی' where label = 'Karachi' and label_ur is null;
update route_stops set label_ur = 'لاہور' where label = 'Lahore' and label_ur is null;
update route_stops set label_ur = 'لاہور · لاہور مین ٹرمینل' where label = 'Lahore · Lahore Main Terminal' and label_ur is null;
update route_stops set label_ur = 'ملتان' where label = 'Multan' and label_ur is null;
update route_stops set label_ur = 'ملتان · ملتان مین ٹرمینل' where label = 'Multan · Multan Main Terminal' and label_ur is null;
update route_stops set label_ur = 'ملتان جنرل بس اسٹینڈ' where label = 'Multan General Bus Stand' and label_ur is null;
update route_stops set label_ur = 'چکوال سٹی ٹرمینل' where label = 'Chakwal City Terminal' and label_ur is null;
update route_stops set label_ur = 'فیصل آباد جنرل بس اسٹینڈ' where label = 'Faisalabad General Bus Stand' and label_ur is null;
update route_stops set label_ur = 'کلر کہار ٹرمینل' where label = 'Kalar Kahar Terminal' and label_ur is null;
update route_stops set label_ur = 'راولپنڈی فیض آباد ٹرمینل' where label = 'Rawalpindi Faizabad Terminal' and label_ur is null;
update route_stops set label_ur = 'سہراب گوٹھ ٹرمینل' where label = 'Sohrab Goth Terminal' and label_ur is null;
update route_stops set label_ur = 'تلہ گنگ بس اسٹینڈ' where label = 'Talagang Bus Stand' and label_ur is null;

update vehicle_routes set origin_ur = 'پشاور' where origin = 'Peshawar' and origin_ur is null;
update vehicle_routes set origin_ur = 'راولپنڈی' where origin = 'Rawalpindi' and origin_ur is null;
update vehicle_routes set destination_ur = 'کراچی' where destination = 'Karachi' and destination_ur is null;
