# Fix order for Claude Code: Dhab Pari bus system, Dec 29

From Rizwan's main chat, after a live test on dhabpari.com on the night of Dec 28–29 (00:55–01:25 PKT) with the QA accounts. Save this whole message to docs/fix-order-dec29.md first so it can't be lost.

## Ground rules (Rizwan's words before sleep: "no push ni migrate needed just finished all fixing and next morning we will push and deploy")

**Build, test and commit only; no push, no migrations, no deploys; write migrations but don't apply them; Rizwan pushes and deploys in the morning.**

- Never use `supabase db push` on dhab-pari (the CLI history is wrong). Write each migration as a file, numbered after 1331, with a read-only check query beside it so Rizwan can see whether it is already live.
- For every function you redefine, copy its body from the highest earlier migration and say which one in the report.
- tsc and build clean. Run the role-test slice for each area you touch and one full role-test run at the end (at most one full run per 10 minutes, auth rate limit).
- Commit each part separately. Delete no data. Send no real SMS or WhatsApp.
- End with `docs/morning-report-dec29.md`: one row per item below (done / partial / not done, commit, files, migration, test), the migration apply list in order with its checks, and what's still open with the reason.

Order of work: Part A, then B, then C, then D, then E, then F.

---

## Part A. Launch blockers and wrong information (do first)

**A1. Riders can't book any bus online (claimed fixed Dec 28, still broken live).**
- Seen: rider 1 opens QA-BUS-02 Peshawar→Karachi Dec 29 9 PM (and QA-COA-03). No seat map shows. Pressing book gives "1 نشست(یں) درست تعداد میں منتخب کریں۔" Nothing is created.
- Expected: the seat map (seat-map component, `vehicles.seat_layout`) renders for every bus and coaster in the route panel on /transport and /portal/marketplace/buses; one tap picks a seat; booking succeeds; the server check matches what the UI sends.
- Verify: as qatestrider, book one seat on QA-BUS-02 for a future date end to end, then cancel it (label the booking as a QA test). Also check at 360, 390, 412 px.

**A2. Counter staff can't sell a ticket.**
- Seen: qastaffpeshawar, counter sale for Dec 29 7 AM QA-BUS-01 is refused with "Pick exactly 1 seat(s)." The counter form has no seat picker anywhere, not even under passenger details.
- Expected: the same seat-map component in the counter sale sheet (and the driver's walk-in form), seat required, then sale goes through. Error text in Urdu.
- Verify: QA walk-up sale on a future QA trip in under 30 s, then cancel it.

**A3. Counter sale date defaults to yesterday (UTC).**
- Seen: at 01:07 PKT Dec 29 the counter sale form and its search default to 2026-12-28; the departures board and chalan use Dec 29.
- Expected: every date default on staff, driver, owner and rider screens uses Asia/Karachi. Grep for `toISOString().slice(0, 10)` and `new Date().toISOString` used as a date default across transport pages and replace them with one PKT helper.
- Verify: with the system clock between 00:00 and 05:00 PKT, every page defaults to the PKT date.

**A4. Coaster fare is different on every screen.**
- Seen for QA-COA-03 Peshawar→Karachi Dec 29: ₨4,200 on /transport, ₨16,617 in the marketplace card, the route panel total and the driver's walk-in fare box (prefilled "16617"). Older bookings on the same route were ₨3,800 and ₨100.
- Expected: one fare source (route fare policy for the stop pair) used by /transport, marketplace card, route panel, counter, driver walk-in, ticket and refunds. ₨16,617 looks like a whole-vehicle or per-km figure leaking into the per-seat price; find it.
- Verify: same price in all six places for Peshawar→Karachi and for a mid-route pair such as Peshawar→Multan.

**A5. Three different pay-at-boarding rules are shown to riders.**
- Seen: route panel says "بک کرتے ہی آپ کی نشست تصدیق شدہ ہے"; a notification says the seat is held, not confirmed, and freed if unpaid 30 min before departure; another says pay the driver directly and until he confirms another paying passenger can take the seat. The pill says "ادائیگی باقی" while My bookings says "تصدیق شدہ" for the same Jan 21 booking.
- Expected: one rule (the live server behaviour), one status word per state from `src/lib/status.ts`, and the same sentence in the panel, ticket, notification and My bookings. Never say the driver confirms.
- Verify: walk one QA pay-at-boarding booking through reserved_unpaid → confirmed → cancelled and read the word in pill, My bookings, panel, ticket, notification, staff list, chalan, owner bookings.

**A6. Trips that already left are sold and listed as upcoming.**
- Seen: marketplace search for Dec 28 lists the 8 AM Dec 28 trip with "سیٹ بک کریں" and "31 seats left" 17 h after it left (server refuses only after stops are picked). My bookings "Upcoming (3)" includes the Dec 27 and Dec 28 trips; the pill shows the Dec 28 trip as active "روانہ ہو گیا". The driver's job calendar shows "Mon, 28 Dec 3 PM" as the next duty.
- Expected: date pickers start at today (PKT); past departures leave search, upcoming lists, the pill and the driver calendar (MB-01 to MB-08: one late pill until the driver starts, then "بس نکل گئی" under a collapsed group, never a Book button). Each bus card shows one state worked out for the rider's boarding stop (fixes the red "time passed" text plus grey "departed" button on /marketplace/buses).
- Verify: as rider 1 and driver qadrivercoaster3 at night PKT.

**A7. Roster breaks driver rules and allows impossible duties (safety). Use the five rules in Part C.**
- Seen on /portal/fleet/roster for Dec 29–Jan 4:
  - QA Driver Bus One: Peshawar→Karachi Dec 29 7 AM with chip "48 گھنٹے کی ڈیوٹی", alone, then Dec 31 7 AM from Peshawar again. Zero rest, and he would still be in Karachi.
  - QA Driver Coaster Three: Dec 30 3 PM Karachi→Peshawar (25 h, ends Dec 31 ~4 PM) and Dec 31 2 PM Peshawar→Karachi. Overlapping duties (the double-booking fix from 1163 doesn't catch it).
  - QA-BUS-01, QA-BUS-02 and QA-BUS-03 run one way only (BUS-03 Rawalpindi→Karachi "روزانہ") with no return leg, so the bus can never be at the start city.
  - No co-driver slot anywhere; the reassign panel only hints "تقسیم کرنے پر غور کریں".
- Expected: Part C rules enforced in roster assign, auto-roster, trip sale opening and Start. Route set-up warns when a route has no return leg and blocks daily departures for a bus that can't be back in time.
- Verify: the four cases above each get refused with the rule named, and the owner can override with a typed reason that is logged.

**A8. Driver start-time text is wrong.**
- Seen: "آپ روانگی سے 2 گھنٹے پہلے تک شروع کر سکتے ہیں، یعنی دوپہر 2:00 پر" for a 2 PM departure. The gate itself works.
- Expected: "دوپہر 12:00 سے روٹ شروع کر سکتے ہیں" (departure minus 2 h), computed in PKT.

**A9. Chalan stop names still in English (claimed fixed).**
- Seen as staff: "ابتدائی اسٹاپ · Peshawar", "Multan General Bus Stand · Multan", "Sohrab Goth Terminal · Karachi"; trip picker "QA-COA-03 · Peshawar → Karachi"; subtitle "Bus · QA Driver Bus One · Peshawar → Karachi". Only لاہور is Urdu.
- Expected: Urdu names (1311 name fields, add `name_ur` for cities and terminals only where missing) in chalan, departures board heading ("Peshawar · GT Road Terminal"), counter form stops, staff counter dropdowns, roster, overview schedule, driver drop-off list (which also lists Sohrab Goth twice), floating pill and notifications.

---

## Part B. Other findings from this test (fix after A)

Rider
- B1. Rider dashboard is still the donation dashboard with the donation ticker; marketplace badge "388 new" (rider 1) and "83 new" (rider 2). Show the next trip card and a bus tickets entry; badges count unread only.
- B2. Floating pill: "565h 2m" countdown, list redraws every second so taps miss (FB-05), masculine "روانہ ہو گیا". Days/hours format, redraw once a minute, feminine verbs for بس.
- B3. My bookings card title is the driver's name; amounts with no ₨; tapping a booking opens the route panel, not a ticket with QR. Title = company, open the ticket.
- B4. Route panel: ↩️ and 📍 emoji, "(+1d)" English, ISO date "2027-01-21", "fare could not be found" shown before drop-off is picked, clipped "کوئی ترجیح نہیں", total "16,617" without ₨.
- B5. Marketplace bus page: car, rickshaw and bike filters on the bus search; 🚐, 🚌 and ⭐ "بہترین انتخاب" even with one result; "7:00 AM" English; arrival without +1 دن; "Bus"/"Coaster" English; "24گھنٹے"; capacity vs seats-left wording mixed; summary arrow "راولپنڈی ← کراچی" reads backwards; "1 بسیں".
- B6. Bus page: back arrow points the wrong way in RTL; no photos; no Book button; "32 برتھ" vs "32 سیٹیں".
- B7. /transport: US date "12/29/2026", no آج/کل chips, cards have no company, class, arrival, duration or terminal, no operator filter or sort. Book while signed out lands on a page titled "فلیٹ لاگ ان". List trips by departure time with company filter chips on top, not one block per company.
- B8. Terminal page: no address, map, phone or hours; the 9 PM QA-BUS-02 departure from Peshawar is missing.
- B9. Notifications: about 100 automated "L4 test" items for rider 1 (stop role tests from notifying real-looking QA riders, or clean them); English items left ("The driver didn't confirm your seat within 10 minutes..."); English city names; not grouped by trip.
- B10. Public header shows "لاگ اِن" on first paint when signed in.

Terminal staff
- B11. Header still "ڈھاب پڑی پورٹل · سواری، خریداری اور مشینری"; departures board "0 بک / 32 نشست(یں)", "شروع نہیں ہوا"; English toast "Pick a date in the future."; 4 count tiles on top of the counter form; calendar shows other months' days.

Owner and manager
- B12. Vehicles page: inline driver dropdown offers drivers already on other buses and "QA Driver Rawalpindi Two · QA-VERIFY-928"; type "Bus/Coaster" English; "32 برتھ (سلیپر)" on QA-BUS-01; confusing help paragraph about driver logins.
- B13. Add-bus form: "رجسٹریشن نمبر (اختیاری) *" (optional and required at once); type options English; no fitness certificate, route permit, insurance or tracker fields with expiry dates.
- B14. Staff page: role and counter dropdowns act at once (put them behind the confirm sheet, H3); drivers get both "counter" and "home terminal" boxes; QA Driver Bus One and Rawalpindi Two have no home terminal. Salary tab: four number boxes and one text box per person with no labels; overtime is a manual amount, not linked to roster hours.
- B15. Overview: "صبح بخیر، QA" at 1 AM (use the time of day and the Urdu name); "772 منٹ باقی" (show hours); "واپسی Wed 3:00 PM"; stale "ترسیل بورڈ 29 new"; "روٹس" and "شیڈول بورڈ کھولیں" go to /portal/my-vehicle/routes.
- B16. Owner bottom nav "روانگیاں" opens an empty page that says the board shows one terminal; show all terminals with a terminal filter.
- B17. Reports: QA-BUS-03 wallet ₨988,380 with no explanation (likely ~40 automated ₨3,500 bank-transfer approvals); bookish labels "نشستوں کا اشغال", "سفر کی شراکت", "کمیٹی کمیشن سیٹلمنٹ".
- B18. Payment approvals history: ~40 identical approved ₨3,500 rows with no passenger, booking code, seat or travel date, no paging or filter, English times.
- B19. Company profile: the only help number is the owner's personal one marked "غیر تصدیق شدہ" and routes still sell. Block selling until one verified business help number exists; add fleet terminals (address, map pin, phones, hours) here or link to counters.
- B20. Manager: bottom nav still shows "نقدی" which opens a no-access page; overview shows "کبھی کبھار استعمال ہونے والے مالک کے ٹولز". Company profile: owner-only edit, manager read-only.

Driver
- B21. Floating pill "آپ کی گاڑی · انتظار Peshawar → Karachi 12h 45m" in English while the card says "12 گھنٹے 46 منٹ".
- B22. "بورڈنگ بند کریں اور اسٹاپ چالان بنائیں" is live 12 h before departure; allow from 2 h before.
- B23. Pay tab shows no hours driven, rest or overtime hours (needed by Part C).

New fleet owner
- B24. /portal/fleet for a rider is one "فلیٹ کا نام" box. Add an onboarding checklist: company name Urdu/English, business help number, CNIC/NTN, first terminal, first bus with documents, first route with return leg, staff invite, then "ready to sell". Show what admin checks and how long it takes.

QA kit
- B25. qadriverbus1 got no code (not allowlisted or another username); admin +qaadmin1 and accountant got no code after about six codes in 20 minutes. Check the allowlist and any send rate limit, and list every QA username with its alias in the report.

---

## Part C. Driver duty and refund rules (decided by Rizwan's main chat)

1. **Two drivers on every route over 365 km, in all provinces**, and on any trip with more than 8 hours of duty. The trip can't open for sale, and can't Start, until driver 2 is set. Show "دوسرا ڈرائیور چاہیے" until then.
2. **Rest before the next duty: 10 hours at least** after a duty ends, at the end terminal.
3. **Co-driver time in a moving bus never counts as that rest.** It counts as a break only.
4. **Block, with owner override plus a typed reason.** Every override is logged (who, when, rule, reason) and shown on the trip and in reports.
5. **Refunds stay as today** (tiers from 1165).

Also build, as warnings unless noted: 5 h maximum stint before a swap; 8 h driving a day and 48 h a week (warn at 44 h); 24 h weekly rest (block a seventh day in a row); positioning (a driver in Karachi can't take a Peshawar departure until travel time plus rest has passed; block); no double booking (block); expired licence, medical or bus fitness blocks assignment and Start, with alerts 30 and 7 days ahead. Availability board: one row per driver with state, where, free from, hours left today and this week, next duty. Roster pick names the rule when it refuses. Overtime hours come from the recorded duty hours at twice the rate (RTWO 1961 s.4, s.8). Schema as migration files only.

---

## Part D. Items you skipped or held on Dec 28 (do them now)

- R-1 one shared search → results → seat flow for /transport and the portal bus page.
- R-3 trip detail sheet with route panel fare, R-4 seat step with hold timer, R-5 passenger step, R-6 payment step (methods only when the fleet supports them), the 9 native dropdowns replaced by picker sheets.
- R-9 track page and map card; rest of R-7 (ticket stub, grid reflow, WhatsApp/PDF share).
- Seat-map consolidation (one component for rider, counter, driver walk-in): this is also the fix for A1 and A2.
- English terminal headings (A9).
- Meal, TV and water route ticks lost since 1305: map them to bus feature keys so nothing is lost.
- Bank-transfer approve step: write a role test that approves a QA claim end to end on a test fleet.
- L22 test failing: fix it or explain.
- Logo (D1.14).

## Part E. Rest of the Dec 28 design order

Stage 3 remainder (D3.1–D3.11 not yet done), then Stage 4 terminal staff (D4.1 board, D4.2 sell sheet, D4.3 scanner and manifest, D4.4 chalan, D4.5 cash hand-over), Stage 5 driver (D5.1–D5.5, including the pre-trip check with real Fail that blocks Start on brakes or tyres), Stage 6 owner and manager (D6.1–D6.9), Stage 7 accountant, Stage 8 admin, Stage 9 tickets (one TicketView, 80 mm, 58 mm, A5 PDF), and run the Stage 10 check list on every screen. Specs are in docs/design-order-dec28.md in the repo.

Still open from the saved feature list: SMS/WhatsApp ticket and reminder (template only, no sending), operator cancel or delay with automatic refund or next-bus offer, ETA at the rider's stop and owner alerts for late start, off-route, overspeed and GPS offline, class label and luggage allowance in results, document-expiry alerts, occupancy % reports, rider refund lookup, rating after the trip, driver manifest to check off and print. Remove car-hire options from bus and coaster forms, amenities set twice, seat-preference dropdown after a seat is picked, and the "پوری گاڑی کا کل کرایہ" column for per-seat routes.

## Part F. Urdu wording (apply everywhere in transport screens)

Rules: write what a counter clerk says; keep loanwords people use; one word per meaning; digits in Inter, ₨ before amounts, 12-hour time with صبح، دوپہر، شام، رات; بس and گاڑی are feminine; no bracket plurals; براہ کرم at most once per screen; no em dashes. Check every alert, toast, confirm sheet and notification against this too (wording, size on phone, correct name, seat, amount, time and help number).

| Avoid | Use |
| --- | --- |
| یک طرفہ، دو طرفہ | ایک طرفہ، آنا جانا |
| نشست، نشستیں، نشست(یں) | سیٹ، سیٹیں (1 سیٹ، 3 سیٹیں) |
| نشستیں بک کریں | سیٹ بک کریں |
| تصدیق شدہ | کنفرم |
| ادائیگی باقی / ادائیگی کی تصدیق زیر التوا | پیسے ابھی جمع نہیں ہوئے |
| ادائیگی مکمل | پیسے مل گئے |
| منسوخ کریں / بکنگ منسوخ کریں | ٹکٹ کینسل کریں |
| منسوخ شدہ | کینسل ہو گیا |
| رقم کی بازادائیگی | پیسے واپس، ریفنڈ |
| دستیاب بسیں / دستیاب نشستیں | بسیں، 4 سیٹیں باقی |
| تاخیر کا شکار، تاخیر | لیٹ ہے، نیا وقت 3:30 |
| روانہ ہو گیا، روانہ شدہ | بس نکل گئی |
| شروع نہیں ہوا، سفر نہیں ہوا | بس ابھی نہیں نکلی |
| مخصوص برائے خواتین | لیڈیز سیٹ |
| مقامِ سواری / مقامِ اترائی | کہاں سے بیٹھیں گے / کہاں اتریں گے |
| فروخت گاہ | کاؤنٹر |
| منیفیسٹ | مسافروں کی لسٹ |
| رابطہ برائے معاونت | ہیلپ لائن |
| کیش سیٹلمنٹ، نقد حوالگی | کیش جمع کروائیں |
| وصول نقدی | پاس کیش |
| اخراجات کا اندراج | خرچہ لکھیں |
| معائنۂ گاڑی | گاڑی کی چیکنگ |
| ڈرائیور کا تبادلہ | ڈرائیور بدلیں |
| دعوت نامہ ارسال کریں | اسٹاف شامل کریں |
| توثیق کریں، مسترد | منظور کریں، رد کریں |
| کوئی ترجیح نہیں | کوئی بھی |
| ابتدائی اسٹاپ | پہلا اسٹاپ |
| نشستوں کا اشغال | کتنی سیٹیں بکیں (%) |
| سفر کی شراکت | ٹرپ کا منافع |
| فی سواری، فی نشست | ایک سواری کا، ایک سیٹ کا |
| بذریعہ، انتخاب کریں، مطلوبہ، ارسال کریں، موصول ہوا | کے راستے، چنیں، جو چاہیے، بھیجیں، مل گیا |
| یومیہ، تاحال، قبل از روانگی، بعد ازاں، ہمراہ | روزانہ، ابھی تک، روانگی سے پہلے، بعد میں، ساتھ |
| کامیابی کے ساتھ | (drop it) |

Add a test that fails if a Urdu-mode string in transport pages contains Latin letters other than codes, plates and brand names, or contains "نشست(یں)" style brackets.

---

## Verified live on Dec 29 (no work needed)
/transport default date and times without seconds; owner profit matches reports (-₨7,190 everywhere); chalan "0 / 4 اسٹاپ بند" and feminine "ابھی روانہ نہیں ہوئی"; driver home decluttered and start gate disabled until 2 h before; staff lean menu and raised sell button; manager blocked from cash and staff pages; staff invite forces a role pick; company profile page with Urdu name, logo and labelled help numbers; rider 2 now gets sign-in codes; neutral "سائن ان کریں" title after logout; terminal page lists today's departures.

Not checked live (please cover with tests): routes sold on off days, start without vehicle check (trip was 12 h away), retire/workshop bus with swap and cancel-and-refund (confirm not pressed), ladies-seat warning (no seat map), 1331 route group join, admin chalan and admin counts (admin got no code), Android text-zoom lock (needs a phone).
