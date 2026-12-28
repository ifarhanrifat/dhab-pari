# Dhab Pari bus system: design order for Claude Code (Dec 28)

Written as a product designer's build spec. Goal: the bus and transport side looks and feels like a finished product at the level of Daewoo Express or Bookme, phone first, Urdu first.

How to work:
- Build in stages, in order. Order updated Dec 28 09:30 UTC to fit what is already live (table below). Each item: **where / now / expected / verify**. Stage 0 and 1 come first, because every later screen uses them.
- This is a design order. It should need no database migration except the few fields marked **(data)**. Migrations, pushes and deploys still wait for Rizwan's go in the session.
- Keep every fix from parts A–H working. Where this order and an earlier fix order disagree on looks, this order wins; on rules (money, access, statuses), the earlier order wins.
- After each stage: screenshots at 360, 390 and 412 px wide (Android app and Chrome) and 1366 px desktop, Urdu and English, light and dark, and run the design check list in Stage 10. Run `npm run test:roles` before reporting.
- Decided, not optional: Urdu stays in Nastaliq (his choice); digits and Latin stay in Inter; brand green stays the accent.

### Already built before this order (live Dec 28, 09:13 UTC: migrations 1310–1314, push 6f288b6b)

The "now" lines below come from the Dec 24–27 tests. Several of those behaviours were fixed overnight and this morning. Before each item, check the current code and screen: keep what already works, restyle it to this spec, and build only what is missing. Don't add a second component where one exists.

| Already built | Commit / migration | What this order still asks |
| --- | --- | --- |
| Ladies seats per bus | Dec 27–28 overnight work | Restyle in the seat map (D1.15): pink marks, male/female on taken seats, warn-not-block sheet. No new data. |
| Required seat layout `vehicles.seat_layout` (2+2, 2+1, sleeper) | cf9c44d5, 1310 | Use it for the seat map and bus wizard step 2. No new column; a coaster uses 2+1. |
| Tracker certificate document + 15-day reminder | cf9c44d5, 1310 | Show it in the bus page Documents tab (O-3) with the expiry pill. |
| Urdu names in terminal, stop and driver displays (`portal_users.full_name_ur`, 1311 functions) | b2652f88, 1311 | D0.7 uses these fields; add Urdu names only where a screen still shows English (check cities). |
| Three-state pre-trip check (pass / fail / not_checked) | 0cbb8579, 1312 | DR-2 is the look for it: "ٹھیک / مسئلہ" buttons, nothing pre-set. No new data. |
| Departures table button no longer clipped | 33834c1a | D4.1 still restyles the board; keep the fix. |
| Confirm dialogs on instant-action dropdowns (H3) | verified | D1.8 folds them into one ConfirmSheet component; no second dialog. |
| Rider menu "Bus Tickets" entry | 713829a4 | D2.3 rider bottom nav still applies. |
| Per-seat fare labels on bus/coaster routes | a2bfd90d | No design change; keep. |
| Signed-in visitors skip the extra sign-in on /transport | d027ac3e | D3.1 is adjusted to this. |
| Smaller floating booking card; one ticket view with Track (parts B4, B5) | overnight work | D1.12 and D9.1 restyle those existing components; no new ones. |
| Amenity keys: `meal` added; water = `water_bottle`, TV = `entertainment_screen` | a2bfd90d | The icon map in 2.4 covers these keys. |

Not design, still open from Claude Code's Dec 28 report: the route_fare_quote data gap on the Peshawar–Karachi QA route (L2), a leftover test invite code (S14), and old QA test data.


## Part 2. Design system

### 2.1 Colour tokens

Put them in one file (`src/styles/tokens.css`) as CSS variables and map them into the Tailwind theme if Tailwind is used. No hex codes anywhere else in components.

| Token | Light | Dark | Use |
| --- | --- | --- | --- |
| `--brand-700` | #005A36 | #3FB27F | primary buttons, active nav, links, selected seat |
| `--brand-800` | #00432A | #2E9467 | pressed state, rider header |
| `--brand-100` | #D6EBDF | #173327 | selected chip fill, active nav pill |
| `--brand-50` | #EEF6F1 | #12241C | soft panels, focused row |
| `--gold-500` | #C9A227 | #D9B648 | logo only, rating star, "best value" tag (max one per list) |
| `--bg` | #F5F7F6 | #0B1210 | page |
| `--surface` | #FFFFFF | #121B17 | cards, sheets, bars |
| `--surface-2` | #F0F3F1 | #18241F | inputs, table header, skeleton |
| `--border` | #E2E7E4 | #26342D | card and input borders, dividers |
| `--ink` | #101814 | #E8EEEA | main text |
| `--ink-2` | #4A5751 | #AEBBB4 | labels, secondary text |
| `--ink-3` | #6E7A74 | #84918A | hints, captions (never for anything a person must read to act) |

Status colours (soft pill: text colour on its tint, always with an icon and a word, never colour alone):

| State | Text | Tint (light) | Tint (dark) | Icon | Urdu word |
| --- | --- | --- | --- | --- | --- |
| success | #15803D | #DCFCE7 | #10301E | `circle-check` | وقت پر / تصدیق شدہ / ادا شدہ / سوار |
| warning | #B45309 | #FEF3C7 | #33260E | `clock-alert` | ادائیگی باقی / جلد / زیر التوا |
| danger | #B91C1C | #FEE2E2 | #3A1414 | `circle-alert` | تاخیر / منسوخ / مسترد / ختم شدہ |
| info | #1D4ED8 | #DBEAFE | #13213F | `navigation` | روانہ / سفر جاری |
| neutral | #374151 | #EEF0F2 | #1F2724 | `circle-dashed` | شروع نہیں ہوا / بند |
| ladies | #BE185D | #FCE7F3 | #3A1428 | `venus` (or user-round) | خواتین |

Dark-safe text on status tints in dark mode: use the light-theme tint as the text colour (for example success text #86EFAC on #10301E).

Booking and trip status map (one source, `src/lib/status.ts`, used by every screen):

| Code | Pill | Word |
| --- | --- | --- |
| reserved_unpaid | warning | ادائیگی باقی |
| pending_transfer | warning | ادائیگی زیر جائزہ |
| confirmed | success | تصدیق شدہ |
| boarded | success | سوار ہو گئے |
| completed | neutral | سفر مکمل |
| cancelled | danger | منسوخ |
| no_show | danger | نہیں آئے |
| trip scheduled | neutral | شروع نہیں ہوا |
| trip boarding | info | سواری جاری |
| trip departed / on_route | info | روانہ |
| trip late (started, behind) | danger | تاخیر · 25 منٹ |
| trip not started after time | danger | شروع نہیں ہوا · 40 منٹ |
| trip arrived | success | پہنچ گئی |
| trip cancelled | danger | سفر منسوخ |

### 2.2 Type

- Urdu: **Noto Nastaliq Urdu** (400, 600, 700). Latin and all digits: **Inter** (400, 500, 600, 700) with `font-variant-numeric: tabular-nums`.
- Digits must never render in Nastaliq. Do it once in CSS: an `@font-face` named `DPNum` that points at the same self-hosted Inter file (next/font) with `unicode-range: U+0030-0039, U+002B-002F, U+003A, U+0025, U+20A8, U+00D7`; the Urdu stack is `font-family: DPNum, "Noto Nastaliq Urdu", serif`. Ticket codes, plates and phone numbers get `dir="ltr"` and `.num` (Inter 600).
- Nastaliq needs room: body line-height 2.0, titles 1.7, buttons and inputs a fixed height with `line-height: 1.9` and `padding-block: 0` so the tails don't clip.

Scale (Urdu Nastaliq / English Inter, px):

| Token | Urdu | English | Weight | Use |
| --- | --- | --- | --- | --- |
| `display` | 28 | 28 | 700 (Inter digits) | KPI numbers, fare on ticket |
| `title-1` | 22 | 22 | 600 | page title |
| `title-2` | 18 | 18 | 600 | section, sheet title |
| `title-3` | 16 | 16 | 600 | card title, trip route |
| `body` | 15 | 15 | 400 | text, inputs, buttons |
| `label` | 13 | 13 | 500 | field labels, meta lines |
| `caption` | 13 | 12 | 400 | timestamps, legends (Urdu never below 13) |

Formatters (`src/lib/format.ts`), used everywhere, no other formatting in components:
- Date: `29/12/2026`; with day: `پیر، 29/12/2026`; relative in lists: `آج`, `کل`, `پرسوں`, else the date.
- Time Urdu: `صبح 7:00`, `دوپہر 2:00`, `شام 5:30`, `رات 9:00` (5–11 صبح, 12–3 دوپہر, 4–6 شام, 7–4 رات). English: `9:00 PM`. Never seconds, never 24 h.
- Duration: `24 گھنٹے 10 منٹ`, under an hour `40 منٹ`; English `24h 10m`. Countdown over 48 h shows days: `2 دن 4 گھنٹے`.
- Money: `₨3,500` (no decimals for fares; two decimals only in accounting exports).
- Overnight arrival: `دوپہر 2:00 · +1 دن`.

### 2.3 Spacing, radius, elevation

- 4 px grid. Tokens: 4, 8, 12, 16, 20, 24, 32, 40, 56.
- Phone side gutter 16; card padding 16 (desktop 20); gap between cards 12; between sections 24.
- Radius: `sm` 8 (chips inside cards, seat tiles), `md` 12 (buttons, inputs, small cards), `lg` 16 (cards, ticket), `xl` 24 (top corners of bottom sheets), `pill` 999.
- Elevation: cards use a 1 px `--border` and no shadow. Only three things cast a shadow: bottom sheets and dialogs `0 -8px 32px rgb(0 0 0 / .14)`, the booking pill `0 6px 18px rgb(0 0 0 / .18)`, and menus/popovers `0 8px 24px rgb(0 0 0 / .12)`.

### 2.4 Icons

- Lucide only, outline, stroke 1.75. 20 px in text and buttons, 24 px in nav bars and driver buttons, 16 px inside pills.
- Mirror direction icons in RTL (`arrow-right`, `chevron-right`, `undo`): use a `.flip-rtl` class. Never mirror the bus, clock, QR or brand icons.
- Fixed icon per meaning: bus `bus-front`, coaster `bus`, seat `armchair`, berth `bed-single`, terminal `building-2`, stop `map-pin`, ticket `ticket`, QR `qr-code`, scan `scan-line`, cash `banknote`, transfer `landmark`, wallet `wallet`, driver `steering-wheel`, track `navigation`, call `phone`, WhatsApp help `message-circle`, AC `snowflake`, Wi-Fi `wifi`, charging `plug-zap`, snacks `cookie`, meal (`meal` key) `utensils`, water (`water_bottle` key) `glass-water`, TV (`entertainment_screen` key) `tv`, toilet `bath`, luggage `luggage`, ladies `venus`.
- No emoji anywhere in the UI or in notifications.

### 2.5 Components

Build these once in `src/components/ui/` and show them all on an internal page `/dev/design` (phone and desktop widths, Urdu and English, light and dark).

**Buttons** (height 48 phone, 40 desktop tables; radius 12; body text 15; icon 20 before the word in reading order)
- Primary: `--brand-700` fill, white text. One per screen area. Pressed `--brand-800`. Loading: spinner replaces the icon, label stays, button disabled.
- Secondary: surface fill, 1 px `--brand-700` at 40% border, brand text.
- Tertiary (text): brand text, no border, 44 px tap area.
- Danger: only inside a confirm sheet, `#B91C1C` fill. Outside a sheet a destructive action is a tertiary red-text button ("بکنگ منسوخ کریں").
- Icon button: 44×44 round, `--surface-2` on hover/press, needs an `aria-label` in Urdu.
- Disabled: never grey out the main action of a form. Keep it brand colour; on tap, scroll to and outline the first missing field with its message. Use disabled only while saving.
- Sticky action bar (phone): surface, top border, padding 12/16 plus safe area, holds one primary (full width) or primary + secondary (2/3 + 1/3).

**Inputs**
- Label above (label 13, `--ink-2`), field 48 high, radius 12, `--surface-2` fill, 1 px border, 15 px text. Placeholder is an example, never the label. Helper or error text below (13). Error: red border, `circle-alert` icon, Urdu message ("موبائل نمبر 11 ہندسوں کا ہونا چاہیے").
- Phone, seats, cash and fare boxes: `inputmode="numeric"`, Inter digits, `dir="ltr"`, phone shown as `03XX XXXXXXX` (space after the first four digits).
- **No native `<select>` on phone.** A select opens a picker sheet: title, search box if more than 8 items, list rows 52 high with an optional sub-line (city → terminal address), check mark on the chosen one. Desktop may show a popover list with the same rows.
- Date: a row of three chips (آج، کل، پرسوں) plus a "تاریخ" chip that opens a month calendar sheet (week starts Monday, past days disabled, days with buses get a dot). Shows `29/12/2026`.
- Stepper for counts: − and + as 44 px icon buttons around an Inter number.
- Segmented control for 2–3 options (یک طرفہ / آنا جانا, نقد / جاز کیش / بینک): 44 high, selected segment surface with brand text.
- Search field: 44 high, `search` icon at reading start, clear button.

**Chips**: 36 high, pill, 13–15 text. Filter chip: border; selected = `--brand-100` fill, brand text, `check` icon. Chips in a row scroll sideways with no visible bar; never wrap into 3 lines.

**Status pill**: 24 high, pill, 13 text, 16 icon, tint + text from 2.1. One status pill per card or row.

**Badge (count)**: 18 high, min 18 wide, red fill `#B91C1C` only for things that need action today; neutral grey otherwise; max "9+". Lifetime or "new item" counts are not badges.

**Cards**: surface, 1 px border, radius 16, padding 16. Card header: title-3 + optional trailing tertiary link ("سب دیکھیں"). A card is tappable as a whole only when it opens one thing; then it shows a `chevron-left` (RTL) at reading end.

**KPI card**: label (13, ink-2), value (display, Inter), one context line ("کل سے +12%", green arrow up / red arrow down, or "8 میں سے 5"). Phone: 2×2 grid; desktop: one row of 4. Only one KPI card per row may use the brand fill (white text). No empty KPI card: show `₨0` with "آج ابھی کوئی وصولی نہیں".

**Row card (tables on phone)**: line 1 title-3 (time + route, or passenger name + seat), status pill at reading end; line 2 meta (13, ink-2: bus plate · seats · driver); optional line 3 money or warning; one trailing action button (secondary, 40 high) or a chevron. 72–88 px tall, 12 gap.

**Data table (desktop ≥ 1024)**: header row `--surface-2`, 13 label text, sticky; rows 52 high, divider lines only; numbers aligned to the reading end with Inter; status column uses pills; last column holds one action button and a `more-vertical` menu; table scrolls inside its card, never cuts a button; pagination 25 rows; empty and loading states inside the table.

**Bottom sheet** (phone) / **dialog** (desktop 480 wide, centred): handle bar, title-2, body, sticky actions. Replaces every `confirm()`, `prompt()` and `alert()`.
- Confirm sheet layout: icon in a 48 tint circle, title as a question ("یہ بکنگ منسوخ کریں؟"), a fact box (passenger · seat · trip · amount back), optional reason field (required for cancel by staff, decline, fare override), primary action named by its result ("منسوخ کریں اور ₨3,150 واپس کریں"), secondary "واپس". Cancel is the default focus.
- Money actions (approve, receive hand-over, deposit, refund) always use this sheet and then a toast with "واپس لیں" for 30 seconds where the server allows undo; otherwise the card shows "منظور کیا: نام · وقت".

**Toast**: bottom, above the nav and sticky bar, 48 high, radius 12, ink fill with white text (dark: surface-2), icon + one line ("محفوظ ہو گیا", "بکنگ منسوخ ہو گئی"), optional one action. 4 seconds. Errors stay until closed and say what to do ("محفوظ نہیں ہوا۔ انٹرنیٹ چیک کر کے دوبارہ کوشش کریں").

**Empty state**: centred in its card: 56 icon circle (`--brand-50`, brand icon), title-3 line, one ink-2 line, one button. Examples: "ابھی کوئی بکنگ نہیں" + "بس تلاش کریں"; "آج اس ٹرمینل سے کوئی روانگی نہیں" + "کل کی روانگیاں".

**Skeleton**: `--surface-2` blocks in the exact shape of the content (row cards, KPI tiles), 1.2 s soft pulse, off under reduced motion. Keep last loaded data on screen when refreshing. Offline banner under the top bar: `wifi-off` "انٹرنیٹ نہیں ہے۔ آخری معلومات دکھائی جا رہی ہیں۔"

**Route component**: origin (reading start) · dotted line with bus icon and duration above it · destination. Times under each city. Never a typed arrow between Latin words. Small form for lists: "پشاور  ←  کراچی" using the component, not text.

**Booking pill** (the only floating element): 44 high, pill, brand-800 fill, white text: `bus-front` icon + "منگل 29/12 · رات 9:00" + countdown ("2 دن"/"5 گھنٹے"/"40 منٹ"); warning tint when unpaid ("ادائیگی باقی"). Sits at the reading-end bottom corner, 12 above the bottom nav and safe area, never over a sticky action bar (hide while a sheet or the booking flow is open). Tap opens the ticket. Two or more upcoming trips: "2 سفر" opens a small list sheet. Hidden when none.

**Map card**: Leaflet with the existing trip-replay style, fitted to the fleet's routes and terminals; buses as round markers with the plate label (green moving, blue at terminal, grey offline with "آخری بار 2 گھنٹے پہلے"); terminals as square `building-2` markers; a legend chip row under the map, not on it. With no data: route lines and terminals still drawn, never a blank country map.

**Logo**
- Product mark: "ڈھاب پڑی سفر" (Dhab Pari Safar). A rounded square (radius 28%) in `--brand-700` with a gold road that curves up from the bottom to a dot near the top (the road to the village on the hill). Wordmark beside it: "ڈھاب پڑی" in Nastaliq 600 + "سفر" in gold. English lock-up "Dhab Pari Safar" in Inter 600.
- Versions: full colour on light, white mark with gold road on green, one-colour black for thermal print and stamps, app icon 1024 (mark only), favicon 32 (mark only). Clear space = ¼ of the mark height. Minimum mark size 24 px.
- Header use: mark 32 + wordmark on rider pages; mark 28 alone in work shells next to the fleet's own logo.
- **Operator logo slot (data)**: each fleet uploads a square logo (PNG/SVG, at least 256 px) and optionally a black version for printing. Shown in a radius-12 square: 40 px on result cards and lists, 56 px on the ticket screen, 64 px on A5. If no black version is uploaded, make one by threshold at upload time. No logo: monogram of the first Urdu letter(s) of the company name on one of 8 fixed tints chosen by a hash of the fleet id.

### 2.6 RTL, touch and phone rules

- `<html dir="rtl" lang="ur">` in Urdu, `dir="ltr" lang="en"` in English; layout only with logical properties (`margin-inline-start`, `inset-inline-end`, `text-align: start`). Drawer and sidebar open from the right in Urdu.
- Numbers, plates, codes and phone numbers inside Urdu text are wrapped in `<bdi>` so they don't flip.
- Progress bars and steppers fill from the reading start (right in Urdu).
- Touch targets ≥ 48 px high (44 for icon buttons), 8 px apart. Primary actions at the bottom within thumb reach.
- Respect `env(safe-area-inset-*)`. Nothing scrolls sideways at 360 px except chip rows and seat maps of wide buses.
- Pull to refresh only as the native gesture; no refresh bars.
- Every action gives feedback within 100 ms (pressed state) and ends with a toast, a sheet or a screen change.
- Dark mode follows the phone setting; every screen must read in both.

## Part 3. Screens by role (390 px phone first)

Shells:
- **Rider shell**: top bar 56 high, `--brand-800`, logo lock-up at reading start, language toggle "EN" and bell at reading end. Bottom nav 64 + safe area, surface with top border, 5 items: سفر (search, `bus-front`), بکنگز (`ticket`), ٹریک (`navigation`), اطلاعات (`bell`), اکاؤنٹ (`user-round`). Village features (donations, water) sit under اکاؤنٹ → "ڈھاب پڑی پورٹل".
- **Work shell** (staff, driver, owner, manager, accountant, admin): top bar 56, surface (white), fleet logo + page title at reading start, bell and avatar at reading end. Phone: bottom nav per role (below) and a drawer from the right for the full menu (not for driver and terminal staff). Desktop ≥ 1024: sidebar 264 wide on the reading-start side (right in Urdu), surface with border, grouped sections with 12 px labels, active item = `--brand-100` pill with brand text and icon, user card at the bottom (name, role, fleet). Content max 1200 wide.
- Every page header: title-1 + optional one-line subtitle + at most one primary action at reading end ("+ بس شامل کریں"). Spacing: 16 below the top bar, 16 below the header. No banners between.

Widening rule for all screens: up to 599 one column; 600–1023 two columns where cards are independent; ≥ 1024 sidebar + content, tables replace row cards, sheets become dialogs, sticky action bars become a right-aligned button row at the end of the form.

### 3.1 Rider

**R-1 Search (/transport)**
- Top: title-1 "بس ٹکٹ بک کریں", no banner image.
- Search card (radius 16, padding 16): "کہاں سے" and "کہاں تک" fields stacked, each 56 high with `map-pin` icon, city in title-3 and the terminal count under it ("3 ٹرمینل"); a 44 round swap button between them on the reading-end edge. Date chips row (آج، کل، پرسوں، تاریخ). Passengers stepper row ("مسافر 1"). Primary "بسیں تلاش کریں" full width. "آنا جانا" as a text toggle under the button that adds a return date chip row.
- Pickers: city sheet with search, recent cities first, then all cities with Urdu names only; cities with no routes are not listed.
- Below the card: "آپ کا اگلا سفر" (if any: small ticket row with Track), then "مقبول روٹس" as 2-column chips (پشاور ← کراچی · ₨3,500 سے), then "بس کمپنیاں" logos row, then help strip ("مدد: 0333-5008575", WhatsApp).
- States: cities loading = skeleton fields; same city both sides = inline error under "کہاں تک": "منزل روانگی سے مختلف ہونی چاہیے".
- Desktop: search card becomes one row (from, swap, to, date, passengers, button) on a 240 px brand band; content below in a 1200 grid.

**R-2 Results**
- Sticky summary bar under the top bar (56): "پشاور ← کراچی" + "منگل 29/12 · 1 مسافر" + `pencil` edit icon that reopens the search as a sheet. Under it a date strip: 7 day chips with the lowest fare under each date.
- Sort and filter chips row: "سب سے پہلے", "سب سے سستا", "سب سے تیز", "اے سی", "سلیپر", "کمپنی".
- **Trip card** (row, radius 16, padding 16, 12 gap):
  - Line 1: operator logo 40 + company name (title-3) + bus class pill ("ایگزیکٹو", neutral) at reading end.
  - Line 2: route component: departure time (title-2 Inter) and terminal name under it · line with duration ("24 گھنٹے") · arrival time with "+1 دن" and terminal.
  - Line 3: amenity icons (max 5, 16 px, ink-2) · "سامان 20 کلو".
  - Line 4 (divider above): fare (title-2, brand, "₨3,500") + "فی نشست" · seats left ("12 نشستیں باقی"; under 5 in warning colour) · primary small button "نشست منتخب کریں".
  - Late or departed trips are not listed. A trip within the rider cutoff shows "بکنگ بند" pill and no button.
- No "best choice" stars. At most one tag in the whole list: "سب سے سستا" or "سب سے پہلے", gold.
- States: skeleton of 3 cards; empty = "اس دن کوئی بس نہیں" + "اگلی بس: بدھ 30/12" button; error = retry card.
- Desktop: filters become a 280 side panel at reading end; cards widen to one row.

**R-3 Trip detail (sheet over results, full height on phone)**
- Header: operator logo 56, company, bus plate + class, rating if any.
- Photo strip (16:9, swipe, dots) from the bus photos (1206); none = no strip.
- Stops timeline: vertical line, each stop = time (Inter) + Urdu stop name + terminal; boarding and drop-off chosen here with radio rows ("یہاں سے سوار", "یہاں اتریں"); fare updates live from the fare policy. "+1 دن" on next-day times. No return-time column.
- Amenities grid (icon + word, 3 columns), luggage rule, reporting time "روانگی سے 30 منٹ پہلے ٹرمینل پہنچیں".
- Boarding terminal card: name, address, map thumbnail (tap opens Google Maps), phone, "ٹرمینل کی معلومات".
- Policy card: refund tiers from the fleet in plain lines ("روانگی سے 3 گھنٹے پہلے تک: مکمل رقم واپس", ...).
- Sticky bar: fare + "نشست منتخب کریں".

**R-4 Seat map (step 1 of 3)**
- Step header: "1 · نشستیں   2 · مسافر   3 · ادائیگی" progress, back icon.
- Hold timer line appears after the first seat is picked: `timer` "نشستیں آپ کے لیے روکی گئی ہیں · 09:45" (warning under 2 min).
- Bus drawing: rounded outline, front at the top; **driver seat at top right** (right-hand drive) with `steering-wheel`; **door at top left** (and rear door if the layout has one); window side marked by a thin line on both outer edges; aisle gap. Layout from the bus seat template (2+2, 2+1, 1+1 sleeper upper/lower decks as two tabs "نیچے · اوپر").
- Seat tile 44×48, radius 8, Inter seat number: free = surface + border; selected = brand fill, white number, check; taken by a man = `#CBD5E1` fill; taken by a woman = ladies tint fill with `venus` mark; ladies-only seat (owner set) = pink border + small `venus`; blocked/driver use = hatched. Legend under the map in one chip row with the same tiles.
- Picking a ladies seat as a male passenger later shows a warning sheet in step 2 ("یہ نشست خواتین کے لیے ہے۔ کیا آپ دوسری نشست لینا چاہیں گے؟"), warn not block. A male seat next to a booked woman shows a small dot and the same gentle warning.
- Limit 4 seats per booking (A1): the fifth tap shows a toast.
- Sticky bar: "نشستیں: 7، 8" + fare total + "جاری رکھیں". No seat preference dropdown.

**R-5 Passenger details (step 2)**
- One card per seat: "نشست 7", name (prefilled for the first seat from the profile), gender segmented (مرد / خاتون), optional CNIC for operators that need it. First card also has mobile (prefilled, required) for the ticket and SMS.
- "اپنے لیے" / "کسی اور کے لیے" segmented at the top only changes the prefill.
- Sticky bar: total + "ادائیگی کی طرف".

**R-6 Payment (step 3)**
- Summary card at the top: company, route, date, time, seats, passengers, fare lines (کرایہ ×2, رعایت, کل).
- Method list as large radio rows (64 high) with logos/icons: JazzCash (when live), Easypaisa, بینک ٹرانسفر, سوار ہوتے وقت ادائیگی (only if the fleet allows it; shows "نشست روانگی سے 30 منٹ پہلے تک روکی جائے گی"). Unavailable methods are hidden, not disabled.
- Transfer: shows the fleet account (title, number with copy button), then proof upload field (image), then "ادائیگی کا ثبوت بھیجیں". Wording: owner or accountant confirms, never "driver".
- Primary named by the method: "₨7,000 جاز کیش سے ادا کریں", "نشست روکیں، سوار ہوتے وقت ادا کریں".
- Success: full-screen success state with `circle-check` and the ticket (R-7) right under it; confetti not allowed.

**R-7 Ticket screen** (see Part 4, digital ticket).

**R-8 My bookings (/bookings)**
- Tabs: "آنے والے" / "گزشتہ". Card per booking: operator logo, company, route component small, date + time, seats, status pill, payment line ("ادائیگی باقی · روانگی سے 30 منٹ پہلے تک") and two buttons: "ٹکٹ دیکھیں" (secondary), "ٹریک کریں" (tertiary, only from 30 min before departure).
- Cancel lives on the ticket, in a confirm sheet with reason chips and the refund amount from the policy ("آپ کو ₨3,150 واپس ملیں گے" or "کچھ رقم واپس نہیں ہوگی کیونکہ ادائیگی نہیں ہوئی").
- Empty: "ابھی کوئی بکنگ نہیں" + "بس تلاش کریں". List refreshes right after a cancel.

**R-9 Track and find booking (/transport/track)**
- Linked from the rider bottom nav "ٹریک" and from the search page footer.
- Signed out: ticket code + mobile fields, "بکنگ تلاش کریں". Not found: inline Urdu "اس ٹکٹ نمبر اور موبائل سے کوئی بکنگ نہیں ملی".
- Found and trip running: map card (bus marker, route line, my boarding stop pin), ETA card "آپ کے اسٹاپ تک: 1 گھنٹہ 20 منٹ", stop timeline with passed stops ticked, driver/bus line with "ٹرمینل کو کال کریں". Not started: neutral state "یہ سفر ابھی شروع نہیں ہوا · روانگی رات 9:00".

**R-10 Notifications**: grouped by trip ("پشاور ← کراچی · 29/12") with the newest line shown and a count; each row icon + one Urdu line + time; tap opens the ticket. Filters: سب / سفر / ادائیگی. Test and older-than-30-days items not shown.

**R-11 Terminal page (/transport/terminal/[id])**: header with operator logo + terminal name; address card with map thumbnail and "راستہ دیکھیں"; phones as call rows; opening hours; "آج کی روانگیاں" list (time, destination, seats left, "بک کریں"); amenities (waiting room, prayer area, parking).

### 3.2 Terminal staff (bottom nav: روانگیاں · بکنگز · [ٹکٹ بیچیں] · سوار کریں · نقدی; the middle item is a raised 56 round brand button)

**S-1 Departures board (home)**
- Header: "روانگیاں" + subtitle "پشاور · جی ٹی روڈ ٹرمینل" (Urdu display name) + date chip "آج".
- Counter cash strip (one line card): "آج کاؤنٹر پر نقدی ₨34,600" + "حوالگی" link.
- Departure row card: time (title-2 Inter) at reading start; route small; bus plate · driver; seats bar "18/32 بک · 6 سوار" with a thin progress bar; one status pill; actions "ٹکٹ بیچیں" (primary small) and "سوار کریں" (secondary small). Past the sales cutoff the sell button is replaced by "فروخت بند" text and the row moves to a collapsed "گزر چکی روانگیاں" group.
- Not started after time: danger pill "شروع نہیں ہوا · 40 منٹ" and a "ڈرائیور کو کال" tertiary action.
- Desktop counter PC: a table with columns وقت، روٹ، بس، ڈرائیور، نشستیں، سوار، حالت، عمل; the action column is 220 wide and never clipped; auto-refresh every 60 s with "آخری تازہ کاری: رات 8:14" in the header.

**S-2 Sell ticket (sheet, 3 steps)**
- Step 1 "سفر": trip (preselected from the row, else a picker of today's trips from this counter), boarding fixed to this counter (text, not a select), drop-off picker, seat count stepper, seat map (same component as R-4, compact).
- Step 2 "مسافر": mobile (required, numeric), name, gender per seat, CNIC optional.
- Step 3 "ادائیگی": fare from the fare policy shown large; "کرایہ تبدیل کریں" opens an override field with required reason; discount as a chip ("رعایت") that opens amount + reason; payment segmented نقد / جاز کیش / ایزی پیسہ; received amount with change due ("واپس کریں ₨500").
- Sticky bar: total + "ٹکٹ جاری کریں". Success: ticket preview + "پرنٹ کریں" (primary) + "واٹس ایپ پر بھیجیں" + "نیا ٹکٹ". No email button.
- No count tiles above the form; counts live on the board.

**S-3 سوار کریں (board)**
- Full-screen camera with a square frame and the line "ٹکٹ کا QR فریم میں رکھیں"; below it a ticket-code box with "تلاش" and a toggle for the flashlight.
- Result sheet: big status: success "سوار کریں" with passenger, seats, drop-off; warning "ادائیگی باقی · ₨3,500 وصول کریں" with buttons "نقد وصول کر کے سوار کریں" and "واپس"; danger "یہ ٹکٹ اس بس کا نہیں" / "منسوخ ٹکٹ" / "پہلے سے سوار (رات 8:02)". Vibration + sound on result.
- After boarding, toast "احمد · نشست 7 سوار ہو گئے" with "واپس لیں" for 30 s.
- Manifest tab: list by stop with a check per passenger, counts at the top.

**S-4 Chalan (روانگی چالان)**: one card per trip from this terminal: bus, driver, departure; passenger count by stop (correct stop count); cash collected; "چالان پرنٹ کریں" (A5 or 80 mm) and "بس روانہ کریں" (confirm sheet listing unboarded passengers).

**S-5 Cash hand-over (نقد حوالگی)**: KPI pair "آج وصول ₨54,600" / "حوالے کیا ₨20,000", balance card "آپ کے پاس ₨34,600"; history list; "حوالگی درج کریں" sheet: amount (labelled), to whom (owner/accountant picker), note, then receipt preview with number and "پرنٹ کریں". Status of each hand-over: زیر التوا / وصول ہو گیا (by whom, when).

### 3.3 Driver (bottom nav: ڈیوٹی · مسافر · نقدی · تنخواہ; SOS as a red pill button in the top bar)

**DR-1 Duty home**
- Duty card at the top, full width, radius 16: route component, bus plate, departure time with countdown ("1 گھنٹہ 10 منٹ میں"), passengers "18 بک · 0 سوار", and one big state button (56 high) that follows the trip state:
  1. "ڈیوٹی شروع کریں" (check-in at terminal) →
  2. "گاڑی چیک کریں" →
  3. "سفر شروع کریں" (enabled from 30 min before departure; after 30 min late it asks for a reason in a sheet and notifies the owner) →
  4. on the road: "اگلا اسٹاپ: لاہور · شام 6:30" + "اسٹاپ پر پہنچ گئے" →
  5. "سفر ختم کریں" (sheet shows boarded count and cash to hand over).
- Under it: next stops timeline (current stop highlighted), map card only when GPS is on (no "—" boxes), contact row (ٹرمینل، مالک).
- No shortcut tiles grid; everything is in the bottom nav.

**DR-2 Vehicle check**: list of items (ٹائر، بریک، لائٹس، شیشے، کاغذات، ایندھن) each with two 48 buttons "ٹھیک" / "مسئلہ"; "مسئلہ" opens note + photo; fuel as a 5-step chip row with no default; submit only when every item is marked; any "مسئلہ" on brakes or tyres blocks start and alerts the owner.

**DR-3 Passengers**: grouped by stop; each row seat (Inter), name, status pill, payment line; "سکین کریں" button at the top (same scanner as S-3); walk-in "مسافر شامل کریں" sheet with mobile, seat picker, drop-off and fare from policy.

**DR-4 Cash**: "آپ کے پاس ₨8,000" card, list by trip, "ٹرمینل کو حوالے کریں" sheet with receipt number shown after staff confirm.

**DR-5 Salary**: month card, payslip rows, "سوال بھیجیں".

### 3.4 Owner and fleet manager (bottom nav: جائزہ · روانگیاں · بسیں · نقدی · مزید; manager sees no profit, payouts or bank details)

Desktop sidebar groups (Urdu): **آج**: جائزہ، روانگیاں، لائیو نقشہ، ڈسپیچ · **بکنگ**: بکنگز، ٹرمینل، کرایے · **بیڑا**: بسیں، روٹس، روسٹر، ڈرائیور، مرمت · **پیسہ** (owner): نقدی، منظوری، اخراجات، رپورٹس · **ترتیبات**: کمپنی پروفائل، عملہ، ادائیگی کی تفصیلات.

**O-1 Overview**
- Header: "جائزہ" + date chip (آج / یہ ہفتہ / یہ مہینہ). No greeting line.
- Needs attention card (only when a count > 0): rows with icon, count, label and chevron: "2 روانگیاں شروع نہیں ہوئیں", "1 بس کا فٹنس 6 دن میں ختم", "3 ادائیگیاں منظوری کی منتظر", "₨14,500 کاؤنٹر نقدی جمع نہیں".
- KPI 2×2: آج کی بکنگز, آج کی وصولی, سڑک پر بسیں (3 میں سے 5), نشستیں بھری (68%). Owner also "آج کا منافع" in a fifth row card.
- Today's departures list (row cards, top 5) + "سب دیکھیں".
- Map card (live/last positions).
- Week chart (owner): income vs expenses bars per day, legend chips under it.

**O-2 Buses list**
- Search + filter chips (سب، سڑک پر، ٹرمینل پر، مرمت میں، کاغذات ختم).
- Bus card: photo thumbnail 64 (or bus icon on tint), plate (title-3 Inter), model · class · seats, driver line, today's trip line, status pill. Tap opens the bus page. No inline dropdowns.
- Header primary "+ بس شامل کریں".

**O-3 Bus page (/portal/fleet/bus/[id])**
- Hero: photo carousel 16:9 (or "تصویر شامل کریں" empty state), plate, model, class, seats, status pill.
- Tabs: خلاصہ · سفر · کاغذات · مرمت · آمدنی.
- خلاصہ: today's trip card, driver card (photo, name, phone call button, licence expiry), live position map, seat layout preview, amenities.
- کاغذات: rows per document (روٹ پرمٹ، فٹنس، انشورنس، ٹوکن ٹیکس، ٹریکر) with expiry date and a pill (درست / 15 دن میں ختم / ختم); "اپ لوڈ کریں".
- Actions at the top: "ترمیم کریں" (secondary), `more-vertical` menu with "ڈرائیور تبدیل کریں" (sheet), "مرمت میں بھیجیں", "بس ہٹائیں" (danger, confirm sheet typed plate).

**O-4 Add / edit bus wizard** (full-screen sheet, 5 steps, progress on top, sticky "اگلا"):
1. بنیادی: registration number (required), make/model, year, class (عام / ایگزیکٹو / بزنس / سلیپر), colour.
2. نشستیں: layout cards with a small drawing for the three `seat_layout` values (2+2، 2+1، سلیپر; a coaster uses 2+1), seat count, ladies seat numbers (tap seats on the drawing, saved to the existing ladies-seat data).
3. سہولیات: amenity toggles as icon chips, luggage allowance.
4. تصاویر: up to 6 photos (outside, inside, seats), first = cover.
5. کاغذات: documents with expiry dates.
Review screen, then "بس محفوظ کریں". No wedding, hourly, rental, luxury import or electric options for bus and coaster.

**O-5 Routes**: route card with route component, stops count, days chips (پیر بدھ جمعہ), departure time, bus, fare from/to; route page with stops editor (drag handle rows, time offsets, "+ اسٹاپ"), fare table by stop pair, return route link.

**O-6 Roster**: week grid on desktop (rows = buses, columns = days, cell = trip time + driver avatar; clash cells danger outline with "تبدیلی درکار"); phone = day chips + list of trips with driver; tapping a trip opens an assign sheet that lists free drivers with rest hours ("آرام: 10 گھنٹے").

**O-7 Terminals and counters**: list cards with map thumbnail, address, phones, staff; add/edit sheet with a map pin picker (drag pin, search address), never raw lat/long boxes.

**O-8 Company profile**: logo upload with live preview of a ticket header and a result card; company name Urdu + English; help numbers list (label + number + main radio); terminals link; change history list. Urdu labels only.

**O-9 Staff**: person cards (avatar, name, role pill, counter); edit in a sheet with Save; invite sheet that forces a role pick.

### 3.5 Accountant (bottom nav: نقدی · منظوری · اخراجات · رپورٹس)

**AC-1 Cash**: period chip row; KPI 2×2 کاؤنٹروں پر نقدی, ڈرائیوروں کے پاس, آج جمع ہوا, اس ماہ اخراجات, each with its scope line ("8 کاؤنٹر · آج"); lists "کاؤنٹر" and "ڈرائیور" with وصول / حوالے / باقی columns as three labelled numbers per row card, and "وصول کریں" (confirm sheet).
**AC-2 Approvals**: tabs زیر التوا (count) / منظور شدہ / مسترد. Claim card: passenger, booking, method logo, amount (large), proof image thumbnail (tap enlarges), "منظور کریں" (primary) and "مسترد کریں" (tertiary red) → confirm sheets; ₨0 or mismatched amount shows a warning and needs a reason. History rows show "منظور کیا: نام · وقت".
**AC-3 Reports**: report list cards (آمدنی و خرچ، روٹ کے لحاظ سے بکنگ، نشستیں بھری %، نقدی ملاپ، رقم کی واپسی) each opening a page with period, chart, table, and "ایکسل" and "PDF" buttons. Every total shows how it's made: "₨66,900 = کاؤنٹر ₨59,900 + ڈرائیور ₨7,000".

### 3.6 Admin (desktop first; phone drawer)

- Admin menu group **ٹرانسپورٹ** near the top: جائزہ، لائیو نقشہ، فلیٹ، بسیں، بکنگز، کاغذات، تنازعات، کرایہ پالیسی، ادائیگیاں.
- **AD-1 Overview**: KPI row (فلیٹ، بسیں، سڑک پر، وقت کی پابندی %، آج بکنگز، آج کرایہ، آج کمیشن); needs attention (disputes, refunds waiting, documents expiring, unpaid payouts, trips not started) with date + time; map card; fleets table with open issues per fleet that match the top count.
- **AD-2 Buses**: table with photo, plate, fleet, kind filter (bus/coaster only by default), driver, last GPS, documents pill, status; row menu: دیکھیں، بلاک کریں (confirm sheet with reason). Delete only in the bus page's menu with typed plate.
- **AD-3 Bookings**: table with Urdu status pills (from 2.1) and payment method names, passenger, date filter default "آج", pagination 25.
- **AD-4 Documents**: Urdu names (روٹ پرمٹ، فٹنس سرٹیفکیٹ، انشورنس، ڈرائیونگ لائسنس), expiry, fleet, scan preview.
- One map page only: "لائیو نقشہ" (merge marketplace-overview and fleet-map into it).

## Part 4. Tickets

One ticket data object (`TicketView`) feeds all four outputs: screen, 80 mm, 58 mm and A5/PDF. Fields: operator logo (and black logo), company name Urdu + English, main help number, ticket code (DP-XXXXXXX), booking date-time, trip date (29/12/2026, with weekday), departure time, arrival time (+1 دن), route (origin and destination city), boarding terminal (name, address), drop-off stop, bus plate and class, seats, passengers (name, gender, seat), fare lines and total, payment method and status, reporting time, refund policy line, QR (encodes the ticket code and a check value only, not personal data), track link text "dhabpari.com/track", issued by (counter name or "آن لائن"), footer "ڈھاب پڑی سفر".

### 4.1 Digital ticket (screen, sheet and /ticket/[code])
- A ticket-stub card (radius 16, notches cut on both sides at the tear line, dashed tear line).
- Top band (status colour tint): status pill + one line ("روانگی سے 30 منٹ پہلے ٹرمینل پہنچیں" or "ادائیگی باقی · سوار ہوتے وقت ₨3,500 ادا کریں").
- Upper half: operator logo 56 + company name (title-3) + class; route component large with times (title-2 Inter), "+1 دن"; date line "منگل، 29/12/2026"; boarding terminal name + address + "راستہ" link.
- Grid 2×3 (label 13 / value 15): مسافر, نشستیں, بس, ٹکٹ نمبر (Inter, copy icon), ادائیگی, کل کرایہ.
- Lower half after the tear line: QR 200 px centred on white (white box even in dark mode), code under it; for reserved_unpaid the QR has a warning band under it "ادائیگی باقی"; QR hidden only for cancelled (shows "منسوخ" stamp).
- Action row (icon buttons with labels): بس ٹریک کریں · شیئر کریں (WhatsApp image) · PDF · کال کریں. Under it a tertiary red "بکنگ منسوخ کریں" (confirm sheet).
- Help line at the bottom: "مدد: {کمپنی کا مرکزی نمبر}" from the fleet main number, site number only as fallback.

### 4.2 Thermal 80 mm (counter print)
- Print stylesheet: `@page { size: 80mm auto; margin: 0 }`, body width 72 mm printable, black only, no backgrounds, no shadows, Urdu body 13 pt Nastaliq 600, numbers Inter 700. Hide everything else on the page.
- For the Android app's Bluetooth printers (ESC/POS can't shape Urdu): render the same ticket element to a 576 px wide 1-bit PNG (canvas, threshold 160) and send as a raster image (GS v 0). Same layout.
- Layout top to bottom, centred:
  1. Black logo 20 mm tall; company name Urdu (16 pt 700) and English (9 pt).
  2. "بس ٹکٹ" + ticket code large (Inter 14 pt 700) + issued "29/12/2026 · شام 7:12 · کاؤنٹر: پشاور جی ٹی روڈ".
  3. Solid rule. Route: origin city (18 pt) · arrow drawn as a line · destination city (18 pt), each with its time under it ("رات 9:00" / "رات 9:10 · +1 دن").
  4. Two-column lines (label start, value end): تاریخ 29/12/2026 (منگل) · بس QA-BUS-02 (ایگزیکٹو) · سوار ہونے کا مقام · اترنے کا مقام · نشستیں 7، 8 · مسافر نام (مرد/خاتون) per seat.
  5. Dashed rule. Fare lines: کرایہ 2 × ₨3,500 · رعایت · **کل ₨7,000**; ادائیگی: نقد · **ادا شدہ** (or a boxed "ادائیگی باقی").
  6. QR 32 mm square + code under it.
  7. "روانگی سے 30 منٹ پہلے پہنچیں"; policy line from the fleet (max 2 lines); help numbers (main + terminal).
  8. Footer small: "ڈھاب پڑی سفر · dhabpari.com/track" and a cut line space of 15 mm.

### 4.3 Thermal 58 mm
- Same order, printable width 48 mm (384 px raster). Logo 14 mm, route cities 15 pt, QR 26 mm, passenger list one line per seat ("7 · احمد علی"), policy one line; drop the English company line.

### 4.4 A5 / PDF (rider download and owner chalan style)
- A5 portrait, 12 mm margins, colour allowed, prints well in black.
- Header band 28 mm: operator logo 18 mm at reading start, company Urdu (title 20 pt) + English (10 pt), help numbers at reading end; thin brand rule under it.
- Title row: "ای ٹکٹ" + ticket code + status stamp (rounded box, green "تصدیق شدہ" / amber "ادائیگی باقی" / red "منسوخ").
- Journey block: large route component with times and dates, duration, boarding terminal (name, address, small static map image if available) and drop-off.
- Details table: بس، کلاس، نشستیں، رپورٹنگ ٹائم.
- Passengers table: نشست، نام، جنس.
- Payment table: fare lines, total, method, paid at.
- QR block 40 mm with "بس ٹریک کریں: dhabpari.com/track" and the code.
- Policy box: refund tiers, luggage rule, ID rule.
- Footer: "یہ ٹکٹ ڈھاب پڑی سفر کے ذریعے جاری ہوا" + issue date-time.

## Part 5. Design order (stages)

### Stage 0 — foundations

**D0.1 Tokens file**
- Where: new `src/styles/tokens.css`, `tailwind.config` (or the CSS variables file the app uses), `src/app/layout.tsx`.
- Now: colours hard-coded per page; rider green #005A36, driver #00372C, staff sidebar dark green; status colours vary.
- Expected: tokens from 2.1 and 2.3 (light + dark via `prefers-color-scheme` and a `data-theme` attribute); all components read only tokens.
- Verify: `grep -rE "#[0-9a-fA-F]{6}" src/components src/app` finds hex codes only in tokens.css (and the logo SVG); dark mode screenshots of 6 screens read well.

**D0.2 Status map**
- Where: new `src/lib/status.ts`; every place that prints a booking or trip state (ticket, My bookings, staff list, chalan, admin bookings, floating pill, notifications).
- Now: same state shown as انتظار, waiting for driver, awaiting payment, confirmed in different places; raw codes in admin.
- Expected: the table in 2.1 (code → tone, icon, Urdu word, English word); `<StatusPill code=… />` everywhere.
- Verify: one QA booking walked through reserved_unpaid → confirmed → boarded shows the same word on every screen; admin shows no raw code.

**D0.3 Fonts and type scale**
- Where: font loading in `layout.tsx`, global CSS.
- Now: Nastaliq used for digits in places; selects and inputs at random sizes and clipping.
- Expected: Noto Nastaliq Urdu + Inter, `DPNum` unicode-range face for digits, scale from 2.2, line-heights for Nastaliq; `.num` utility; English mode uses Inter for everything.
- Verify: a page with "₨3,500 · 29/12/2026 · DP-32W19ZQ" shows Inter digits in Urdu mode; no clipped text in any input or button at 360 px.

**D0.4 Spacing and radius** — tokens from 2.3 applied to cards, buttons, inputs; remove ad-hoc paddings in the transport pages. Verify by the Stage 10 check list.

**D0.5 Icons** — Lucide set from 2.4 (`src/components/ui/Icon.tsx` with the fixed meaning map); remove every emoji from transport pages and notification texts. Verify: `grep -rP "[\x{1F300}-\x{1FAFF}\x{2600}-\x{27BF}]" src` returns nothing in transport code and notification templates.

**D0.6 Formatters** — `src/lib/format.ts` with date, time, duration, countdown, money, overnight from 2.2; replace every `toLocaleDateString`, `toISOString().slice`, raw `HH:mm:ss` in transport pages. Verify: no `21:00:00`, `2026-12-26` or `12/29/2026` on any rider, staff, driver or owner screen.

**D0.7 Urdu text and display names**
- Where: fleets, terminals/counters, stops, cities, profiles; i18n strings.
- Now: "Peshawar · GT Road Terminal", English driver and stop names, English notification and status strings.
- Expected: use the Urdu name fields that exist now (fleet display name, 1311 terminal/stop/driver names, `portal_users.full_name_ur`); add `name_ur` only where a screen still shows English (likely cities) **(data, only if missing)**; UI picks by language; a test that fails if a Urdu-mode string in transport pages contains Latin letters except codes, plates and brand names.
- Verify: staff board header reads "پشاور · جی ٹی روڈ ٹرمینل"; driver status texts and rider notifications are Urdu.

### Stage 1 — shared components (all on /dev/design)

- **D1.1 Button** (primary, secondary, tertiary, danger, icon, loading) — 2.5.
- **D1.2 Form rule**: main actions never grey; tap shows the first missing field. Verify on /transport search and the seat step.
- **D1.3 Input, phone input, numeric input, textarea, search field** — 2.5.
- **D1.4 Picker sheet** replacing native `<select>` on phone (with search, sub-lines); desktop popover. Replace every select in transport pages. Verify: no `<select>` rendered on phone in transport pages.
- **D1.5 Date chips + calendar sheet; stepper; segmented control; chips.**
- **D1.6 StatusPill, Badge.**
- **D1.7 Badge rule**: menu badges count only open items for this person; remove lifetime/"new" counts. Verify: rider menu shows no badge after reading; owner approvals badge equals pending claims.
- **D1.8 Bottom sheet / dialog + ConfirmSheet** with fact box, reason field, named action; replace every `confirm()`, `prompt()`, `alert()` in the app, and put every money, role, driver-assignment and delete action behind it. Verify: `grep -rn "confirm(\|prompt(\|alert(" src` is empty; Approve on a QA claim opens the sheet and Cancel changes nothing.
- **D1.9 Toast** (with "واپس لیں" where undo exists), **EmptyState**, **Skeleton**, **OfflineBanner**.
- **D1.10 RouteLine component** (2.5). Replace typed arrows in tickets, cards, lists. Verify the counter ticket reads پشاور then کراچی in reading order.
- **D1.11 Card, KPI card, RowCard, DataTable** (with stacking on phone and a sticky header on desktop).
- **D1.12 BookingPill** replacing FloatingBookingsHub's big card (`src/components/mobility/FloatingBookingsHub.tsx`). Verify: 44 px, never over the sticky bar, label matches status, hidden when no upcoming booking.
- **D1.13 MapCard** (fit to routes/terminals, last-known positions, legend row). Reuse the trip-replay map. Verify: with no GPS the owner and admin map shows the fleet's routes over Pakistan, not Iran.
- **D1.14 Logo**: SVG mark + wordmark lock-ups (Urdu, English, white, black) in `public/brand/`, app icon and favicon; `<OperatorLogo fleet=… size=…/>` with monogram fallback. (data) black logo field for fleets.
- **D1.15 Seat map** component (layout from `vehicles.seat_layout`, driver right, door left, sleeper decks, ladies marks from the existing ladies-seat data, gender of taken seats, hold timer slot) used by rider, counter and driver walk-in. Restyle the existing seat map; no new data.

### Stage 2 — shells and navigation

- **D2.1 Work shell**: white top bar, right-hand sidebar in Urdu (left in English) with groups from 3.4 per role, drawer on phone, bottom nav per role from Part 3. Remove the empty green top bar and any floating WhatsApp/refresh bubbles. Verify at 1366 Urdu: sidebar on the right; at 390 the bottom nav is full width and the list scrolls above it.
- **D2.2 PageHeader** component and spacing (no blank bands). Verify: My bookings heading starts 16 px under the top bar.
- **D2.3 Role menus**: rider bottom nav (سفر، بکنگز، ٹریک، اطلاعات، اکاؤنٹ); driver menu only driver items; staff 5 items; owner grouped; manager without money items; accountant 4 items; same items on phone and desktop. Verify per role with the role test accounts.
- **D2.4 Sign-in page**: "ڈھاب پڑی میں سائن ان کریں", logo, no donor wording; fleet staff see a "فلیٹ لاگ ان" variant.

### Stage 3 — rider flow

- **D3.1 Search** (R-1): one shared search → results → seat flow component, rendered at /transport for visitors and at the portal bus page for signed-in riders (keep d027ac3e's no-second-sign-in fix). marketplace/travel keeps no bus list of its own. Verify: signed out and in, at 360/390/412 and 1366, both entry points look and behave the same.
- **D3.2 Results + trip card** (R-2). Verify: QA Peshawar–Karachi shows company, logo, times with +1 دن, duration, seats left, one fare.
- **D3.3 Trip detail sheet** (R-3). Verify: stop timeline times are right for the 24 h trip; terminal card with map.
- **D3.4 Seat step** (R-4) with hold timer. Verify: 5th seat refused with toast; ladies warning shows for male passenger.
- **D3.5 Passenger step** (R-5).
- **D3.6 Payment step** (R-6), methods shown only when the fleet supports them; wording never says the driver confirms.
- **D3.7 Success + ticket** (Part 4.1).
- **D3.8 My bookings** (R-8) + cancel sheet with refund amount.
- **D3.9 Track / find booking** (R-9), linked from nav and search footer.
- **D3.10 Notifications** (R-10), Urdu templates, grouped.
- **D3.11 Terminal page** (R-11).

### Stage 4 — terminal staff
- **D4.1 Departures board** (S-1) phone + desktop table. Verify: no clipped button at 1366 and 1024; late trip row shows one pill.
- **D4.2 Sell ticket sheet** (S-2). Verify: a QA walk-up sale takes under 30 seconds with 3 steps; fare from policy; mobile required.
- **D4.3 سوار کریں scanner + code box + result sheet + manifest** (S-3).
- **D4.4 Chalan** (S-4).
- **D4.5 Cash hand-over** (S-5) with receipt print.

### Stage 5 — driver
- **D5.1 Duty home** state machine (DR-1). Verify for a past-due QA trip: home, trip tab and ride panel show the same state.
- **D5.2 Vehicle check** (DR-2). **D5.3 Passengers + scan + walk-in** (DR-3). **D5.4 Cash** (DR-4). **D5.5 Salary** (DR-5).

### Stage 6 — owner and fleet manager
- **D6.1 Overview** (O-1). **D6.2 Buses list** (O-2). **D6.3 Bus page** (O-3). **D6.4 Bus wizard** (O-4). **D6.5 Routes** (O-5). **D6.6 Roster** (O-6). **D6.7 Terminals with map picker** (O-7). **D6.8 Company profile with ticket preview** (O-8). **D6.9 Staff** (O-9).
- Verify each as qafleetowner2026 and as the fleet manager; manager sees no money group.

### Stage 7 — accountant
- **D7.1 Cash** (AC-1). **D7.2 Approvals** (AC-2). **D7.3 Reports** (AC-3) with "how it's made" lines and Excel export.

### Stage 8 — admin
- **D8.1 Transport menu group and overview** (AD-1); merge the three map pages into لائیو نقشہ. **D8.2 Buses table** (AD-2). **D8.3 Bookings** (AD-3). **D8.4 Documents** (AD-4).

### Stage 9 — tickets
- **D9.1 TicketView + digital ticket** (4.1) used by rider sheet, /ticket/[code], counter success and staff reprint. One component only.
- **D9.2 80 mm print** (4.2) via print CSS, and the raster path for Bluetooth printers in the Android app.
- **D9.3 58 mm print** (4.3).
- **D9.4 A5 PDF** (4.4) for "PDF" on the ticket and for WhatsApp share as an image.
- Verify: print the QA ticket on 80 mm and 58 mm (or print preview at those widths) and A5; QR scans with the staff scanner; Urdu shapes correctly in the raster image; company logo, terminal, help number and status show.

### Stage 10 — design check list (run on every screen before reporting)
1. 360, 390, 412 px: nothing cut, nothing scrolls sideways, no clipped Nastaliq in inputs or buttons.
2. 1366 Urdu: menu on the right; tables don't clip actions.
3. No emoji; no English in Urdu mode except codes, plates, brand names.
4. Every date 29/12/2026 style, time with صبح/دوپہر/شام/رات, money ₨3,500, digits in Inter.
5. Only one floating element (booking pill); bottom nav part of the layout.
6. Every action gives a toast, sheet or screen change; no `confirm()`.
7. Loading shows skeletons; empty shows an empty state with one button; errors say what to do.
8. Touch targets ≥ 48 (icon 44); primary action at the bottom on phone.
9. Light and dark both readable; status never by colour alone.
10. One status word per state across rider, staff, driver, owner and admin.

Report after each stage with the list of screens done and their screenshots, so they can be checked on the live site.


## Appendix. Part 1 flaw list (for reference)


Taken from the Dec 24 review, the Dec 27 deep retest and full crawl, and their screenshots. Each line: what's wrong, then the fix. Item codes in brackets point to the design order (Part 5).

### Every screen (all roles)

- **Three different apps in one product.** Rider pages have a full green header with a gold bus coin; staff and owner desktop pages have a dark green sidebar; the driver app uses a darker green (#00372C) card header. Fix: one set of tokens and two shells only: the rider shell and the work shell (D0, D2).
- **Sidebar sits on the left in Urdu.** RTL desktop pages put the menu on the left and the content on the right. Fix: menu on the right in Urdu, on the left in English (D2.1).
- **Nastaliq clips inside form controls.** Native selects render at a far bigger size than their labels and cut the words ("وئی ترجیح نہیں"); input heights vary between 40 and 60 px. Fix: one input scale and a custom picker sheet in place of native selects (D0.3, D1.4).
- **Numbers and codes drawn in Nastaliq or in three formats.** Dates show as 12/29/2026, 2026-12-26 and Dec 26; times as 14:00, 21:00:00 and 2:00 PM on one ticket. Fix: digits always in Inter with tabular figures, one formatter: 29/12/2026 and دوپہر 2:00 (D0.3, D0.6).
- **Emoji used as icons.** 🚐 van on a 42-seat bus, 🚌 trip chip, ⭐ on almost every card, ↩️ beside stops. Fix: Lucide outline icons only (D0.5).
- **Badges that mean nothing.** "99+" and "612 new" on every rider menu item, owner approvals "45 new" with 1 pending, sidebar total 61. Fix: a badge counts only open items that need this person; max "9+" (D1.7).
- **English inside Urdu screens.** "Peshawar · GT Road Terminal", driver names, toasts ("No booking found"), notifications ("Seat confirmed — pay at boarding"), raw codes in admin (cancelled, pay_at_boarding, fitness_certificate). Fix: Urdu display-name fields for terminals, stops, fleets and people, and a lint that fails on Latin text in Urdu strings (D0.7).
- **Browser confirm() and one-tap money actions.** Cancel uses the browser box; Approve, driver assignment and staff role change act on one tap. Fix: confirm sheet that names the person, booking or bus, the amount and the result; Save for dropdowns (D1.8).
- **Empty bands and empty bars.** About 250 px of blank space above "My bookings"; an empty green top bar on desktop pages; huge white area under a 3-row departures table. Fix: page header component with fixed spacing; no decorative bars (D2.2).
- **Things float over content.** A 150×100 px booking card bottom-left, a bottom tab bar that isn't full width and covers the list, a WhatsApp bubble, a refresh bar. Fix: only one floating element (the booking pill, 44 px) and a bottom nav that is part of the layout (D1.12, D2.1).
- **Grey primary buttons with no reason.** "بسیں تلاش کریں" and "نشستیں بک کریں" sit disabled in grey with no hint of what's missing. Fix: buttons stay brand colour; on tap, the missing field is highlighted with an Urdu message (D1.2).
- **A paragraph under every heading.** Bus management has two lines of explanation; every card has a subtitle. Fix: page title plus at most one short subtitle; help lives behind a "?" (D2.2).
- **Routes read backwards.** On the counter ticket, Latin "Karachi → Peshawar" inside an RTL block reads as Peshawar to Karachi. Fix: a route component with origin on the reading-start side, a line, and destination; never a typed arrow (D1.10).
- **People's names where the bus or company should be.** Result cards show the driver's name; the bus settings dialog is titled with the driver's name; admin bus detail is titled with the owner's name. Fix: company name + bus plate everywhere; people only in a "driver" line (D3.3, D6.3, D8.2).
- **Maps open on Iran, Kandahar or Quetta** when no bus is sending GPS. Fix: fit the map to the fleet's routes and terminals, show parked buses at their last position (D1.13).
- **One status, four words.** "انتظار" on a confirmed booking, "waiting for driver" on the list while the ticket says "awaiting payment". Fix: one status map with one word, one colour and one icon per state (D0.2, D1.6).
- **Login page says "عطیہ دہندہ و صارف پورٹل"** for riders, drivers and fleets. Fix: role-neutral sign-in, "ڈھاب پڑی میں سائن ان کریں" (D2.4).

### Rider

- **Search home.** A banner with a clipped bus image takes the first 100 px; "فی سواری / ماہانہ پاس" tabs; one-way/return as two big buttons; a disabled return-date box always visible; car, rickshaw and bike filter chips on a bus search; fare rules accordion. Fix: one compact search card with from, to, date chips and passengers, then popular routes and upcoming trip (D3.1).
- **No way in.** No "بس" item in the menu; the bus list sits under Marketplace behind a tab called "شیئرنگ"; three entry points that disagree. Fix: one flow at /transport, "بس ٹکٹ" in the menu and bottom nav (D2.3, D3.1).
- **Result cards.** No company or logo, no arrival time or duration, raw "14:00:00", driver's name, van icon, mixed Urdu/English city names, seats left missing. Fix: trip card spec (D3.2).
- **Route detail.** Stop times wrong for a 24 h trip, "↩️ 3:00" beside each stop, amenities as plain text chips, no terminal address or reporting time, map on Iran. Fix: timeline with "+1 دن", amenity icons, terminal card with map pin (D3.3).
- **Booking form is one long page.** Date (US format), boarding select with oversized clipped font, seats stepper, seat button, "booking for someone else", a seat-preference dropdown that repeats the seat pick, total, a yellow note, fare rules, and a grey "نشستیں بک کریں". Fix: three steps (seats, passengers, payment) with a sticky summary bar (D3.4 to D3.6).
- **Seat map.** Driver drawn on the left (Pakistan buses are right-hand drive), no door, no window/aisle marks, no ladies seats, no male/female marks on taken seats, no hold timer, tiny legend, sleeper bus shown as seats. Fix: seat map spec (D3.4).
- **Ticket popup.** A large locked placeholder instead of the QR, date 2026-12-26 and time 14:00, help number in grey small type, no company logo, bus number, terminal or passenger, no Track button, Cancel as big as Close, status shown twice (green box and pill). Fix: one ticket component (D9.1).
- **My bookings.** Blank band at top, card label "روٹس", no seat, time or plate, cancel by browser box, list not refreshed after cancel. Fix: booking card + cancel sheet (D3.8).
- **Floating booking card** covers content and says "انتظار" for a confirmed booking, with English "42h 38m". Fix: 44 px pill (D1.12).
- **Notifications** in English, not grouped by trip, no tap-through, 13-day-old test items. Fix: grouped Urdu list (D3.10).
- **Terminal page** shows a name and an empty white card. Fix: terminal page spec (D3.11).
- **Track / find booking** has no link from /transport and shows an English toast. Fix: D3.9.

### Terminal staff

- **Departures board (desktop).** "فروخت / سوار کریں" button cut off at the table edge, "تاخیر" said twice (time pill and status pill), black "سفر نہیں ہوا" pill, seats as "بک / 32 نشست(یں) 0", driver names in English, English terminal header, empty half page. Fix: board spec (D4.1).
- **Counter sale form.** Four count tiles push the form down; 15+ fields on one screen (booking place select, stop mode toggle, boarding, drop-off, name, optional mobile, emergency contact, seats, payment, received fare, discount %/روپے, seat row, passenger details, one-way toggle). Fix: three-step sale sheet with fare from the fare policy (D4.2).
- **Printed counter ticket.** Route reads backwards, no logo, small QR, an "ای میل" button nobody uses at a counter. Fix: D9.2.
- **Boarding by QR** has no code box when the camera fails; boarded/unpaid states aren't shown clearly. Fix: سوار کریں scanner (D4.3).
- **Cash page.** Column "وصول نقدی" shows the balance; hand-over amount box has no label; no receipt. Fix: D4.5.
- **Chalan** shows "0/4 اسٹاپ" for a 3-stop route and contradicting statuses. Fix: D4.4.

### Driver

- **Home** offers "سفر شروع کریں" 9 hours after departure; "فوری اقدامات" and six shortcut tiles repeat the bottom nav; no passenger count or countdown on the trip card. Fix: one big duty card that follows the trip state (D5.1).
- **Vehicle check** starts pre-ticked with fuel at 100%. Fix: each item pass/fail, nothing pre-set (D5.2).
- **Passengers tab** has counts only, no list by stop and no scan. Fix: D5.3.
- **Menu** is the village portal menu (donations, community, classifieds). Fix: driver-only nav (D2.3).
- **Status text in English** ("No driver activity within 6.0 hours…"). Fix: Urdu state strings (D0.7).

### Owner and fleet manager

- **Overview.** Greeting "شام بخیر، QA", KPI cards with small numbers in big empty boxes, "فلیٹ 0/5" and "روٹ تاخیر کا شکار 4" squeezed in one card, map of Kandahar, "گھنٹے 35 منٹ تاخیر 4" for trips that never started. Fix: overview spec (D6.1).
- **Bus management.** Explanation paragraph, 4 KPI tiles, every bus card has an inline driver dropdown that saves at once, unexplained "درج نہیں" chip, no photo, Settings and Routes equal weight. Fix: bus list + single bus page (D6.2, D6.3).
- **Add bus form** offers wedding, hourly, luxury import and electric options for a coach. Fix: bus wizard (D6.4).
- **Menu** of 22–25 flat items on the left with stale badges. Fix: grouped right-hand menu (D2.1).
- **Counters** ask for raw latitude and longitude. Fix: map pin picker (D6.7).
- **Company profile** label "bookings" in English; no logo preview on a ticket. Fix: D6.8.

### Accountant

- **Money pages disagree** and labels hide meaning ("وصول نقدی" shows a balance, "والیٹ" unexplained, P&L −₨4,620 from 0 − 0). Fix: one money card pattern with period and scope on every card (D7.1).
- **Approve and Reject act on one tap,** ₨0 claims can be approved, no history. Fix: approval card + confirm sheet + history tab (D7.2).

### Admin

- **Transport is item 30** of about 40 in the admin menu; three overlapping map pages; flat list of 40 vehicles of every kind with an inline "بلاک کریں"; hard "حذف کریں" next to Edit; raw English codes in bookings and document alerts. Fix: Transport group with overview, live map, fleets, buses, bookings, documents (D8).
