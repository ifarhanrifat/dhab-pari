-- Dec 27 fix order, D1 (design/wording): the city list mixes English
-- and Urdu -- fleet_counters.city_ur/name_ur and vehicle_routes.
-- origin_ur/destination_ur already exist as columns, but several rows
-- were never given an Urdu value (Lahore and Multan's en-only routes
-- literally stored the English string as their own "_ur" value), and
-- one route's own origin_ur still carried the old wrong spelling
-- "ڈھاب پری" (real spelling, already fixed in code, is "ڈھاب پڑی" --
-- this is the same bug surviving in data, not code).

update fleet_counters set city_ur = 'چکوال', name_ur = 'چکوال سٹی ٹرمینل' where city = 'Chakwal' and city_ur is null;
update fleet_counters set city_ur = 'فیصل آباد', name_ur = 'فیصل آباد جنرل بس اسٹینڈ' where city = 'Faisalabad' and city_ur is null;
update fleet_counters set city_ur = 'کلر کہار', name_ur = 'کلر کہار ٹرمینل' where city = 'Kalar Kahar' and city_ur is null;
update fleet_counters set city_ur = 'لاہور', name_ur = 'لاہور مین ٹرمینل' where city = 'Lahore' and city_ur is null;
update fleet_counters set city_ur = 'ملتان', name_ur = 'ملتان مین ٹرمینل' where city = 'Multan' and city_ur is null;
update fleet_counters set city_ur = 'راولپنڈی', name_ur = 'فیض آباد ٹرمینل' where city = 'Rawalpindi' and city_ur is null;
update fleet_counters set city_ur = 'تلہ گنگ', name_ur = 'تلہ گنگ بس اسٹینڈ' where city = 'Talagang' and city_ur is null;

update vehicle_routes set origin_ur = 'لاہور' where origin = 'Lahore' and origin_ur = 'Lahore';
update vehicle_routes set destination_ur = 'لاہور' where destination = 'Lahore' and destination_ur = 'Lahore';
update vehicle_routes set origin_ur = 'ملتان' where origin = 'Multan' and origin_ur = 'Multan';
update vehicle_routes set destination_ur = 'ملتان' where destination = 'Multan' and destination_ur = 'Multan';
update vehicle_routes set origin_ur = 'ڈھاب پڑی' where origin_ur = 'ڈھاب پری';
update vehicle_routes set destination_ur = 'ڈھاب پڑی' where destination_ur = 'ڈھاب پری';
