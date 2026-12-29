# Round 6 live check — Dec 29, 2026 (~16:46–17:00 UTC), commit ad4361da (migrations 1375–1377)
Asked: driver return trip shows the outbound late time; round 5 items A–L; admin "ٹیسٹ" label (1375); every role's tabs — data accurate? rows open details?
Accounts used (existing QA only): qadrivercoaster3, qastaffpeshawar, qafleetowner2026, qastaffrawalpindi (manager), qalahoreaccountant, qatestrider. All signed out, window closed. Nothing booked, changed or deleted.

## 1. Return trip (واپسی) shows the outbound late time — CONFIRMED, cause found
- Live: driver trip tab, QA-COA-03. "جانے کا رخ" shows "7 گھنٹے 45 منٹ کی تاخیر", "دوسرا ڈرائیور چاہیے", start disabled. "واپسی" tab shows exactly the same delay and the same stop desk ("پہلا اسٹاپ · پشاور") although no return runs today (return is Mon/Wed/Fri 3 PM; today is Tue). Screenshots page-2026-12-29T16-47-22-809Z.png (outbound) and page-2026-12-29T16-47-32-942Z.png (return).
- Cause (code, src/app/portal/(dashboard)/drive/page.tsx ~1197-1211 and 2492-2520): the late badge comes from fleet_vehicle_schedule, which returns ONE row per bus. The page matches it by route_id only and never by direction; the effect does not re-run when the driver switches tab. So the return tab reuses the outbound row's delay_minutes / not_run state.
- In the RPC (1318_retest_1_3_fleet_schedule_return_days.sql) the delay row is joined with direction = outbound unless a return run already started, and state/delay are per bus, not per leg.
- The driver page never reads return_departure_time or return_days_of_week at all.
- Same bug on driver home: "میرا جاب کیلنڈر" lists 14 days in a row as "پشاور → کراچی · دوپہر 2:00" — it merges the return days (Mon/Wed/Fri) in as outbound trips. The owner roster shows them correctly as "کراچی → پشاور · دوپہر 3:00" on Wed/Fri/Mon.
- Departures board also has one row per bus, labelled outbound; seats booked count is not split by direction.
- Fix needed: per-direction lateness (fleet_vehicle_schedule rows per leg, or a direction param), driver page filter by direction and re-fetch on tab change, return tab uses return_departure_time and shows "آج واپسی نہیں" when not scheduled; driver calendar shows each leg with its own direction and time.
- Also: QA-BUS-02 overview says return Mon/Wed/Fri but the roster shows no return legs for it.
- **Fixed this round** via migration 1381 (`route_direction_lateness()`) and 1382 (`has_run_today` on `routes_running_now`) — see commit 47c3413c.

## 2. Round 5 items A–L live
| Item | Result |
| --- | --- |
| A Board-at dropdown oversized/clipped | Looks fixed on phone (text fits), page-2026-12-29T16-59-27-937Z.png |
| B Counter vs board on late buses | FAIL: counter and rider list say "روانہ ہو چکی" (departed); board, overview and driver say "دیر — روانہ نہیں ہوا". Sell button removed from board (part) |
| C English desktop Action column cut | PASS (column now empty, not clipped) |
| D Numbers on wrong side in Urdu | PASS on board table, seat counts, driver; phone board delay chip still wraps with "13/7" at line end |
| E Mixed language | PART: board terminal name now Urdu; cash pages, driver list, driver cash dropdown, terminal names still English |
| F Invisible inactive language button | PASS on desktop |
| G Rs vs ₨ | FAIL: route panel header "Rs3,500", driver cash "Rs0", counter "3,500₨" |
| H Company name not driver | PASS: "کیو اے پشاور کراچی کوچز" |
| I نشستیں / singular-plural | PART: step bar now "سیٹیں"; counter still "1 سیٹیں" |
| J Step 2 label | not rechecked (no booking made this round) |
| K Floating button covers heading | not rechecked this round |
| L Trip tab label | PASS: "سفر" in both |
| 1375 admin "ٹیسٹ" label | not checked live: no QA admin account username known to me; migration file exists in commit 1aa473e |

Items B, D (delay-chip wrap), E (Urdu terminal names), G (₨ formatting) fixed this round — see commit 47c3413c for the full list.

## 3. Per-role tabs: data and tap-to-open
| Role | Tab | Data | Opens details |
| --- | --- | --- | --- |
| Driver | Duty home | Calendar wrong (return days shown as outbound); home still offers "سفر شروع کریں" while trip tab blocks start | Calendar rows are plain text, nothing opens |
| Driver | Trip | Return tab wrong (above) | Stats not tappable |
| Driver | Cash | Shows ₨0 / ₨0, but owner and accountant show QA-COA-03 driver holding ₨1,000 | Not tappable |
| Driver | Pay | Not counted (being fixed) | — |
| Terminal staff | Departures | OK except status disagreement (B) | Rows not tappable, no action left |
| Terminal staff | Bookings | Count OK (4 on Dec 31); status "روانہ ہو چکی" wrong | Rows don't open; actions inline (board, reprint, date change) |
| Terminal staff | Chalan | PAGE CRASHES: "This page couldn't load" every time, also for manager; screenshot page-2026-12-29T16-50-26-625Z.png | — |
| Terminal staff | Cash | Balance −₨5,400 (deposited ₨60,000 vs received ₨54,600); staff history lists only 2 deposits (₨40,000) while total counts 4 (two owner-entered test remittances) | Rows not tappable |
| Terminal staff | Schedule | QA-COA-03 shows Sun/Tue/Thu/Sat only; no times, no return days | Rows not tappable |
| Manager | Overview | Matches owner | Stat cards not tappable |
| Manager | Driver list | "یہاں فارغ" says Karachi for drivers whose buses never left; profile says home Peshawar. QA-922-TEST row lists Coaster Three on a Bus, no profile link | Profile link opens (OK) |
| Manager | Chalan | Crashes (same as staff) | — |
| Accountant | Cash | Same numbers as owner (consistent) | Rows not tappable |
| Owner | Overview | Matches manager; "اس ماہ کا منافع ₨-10,690" shown in green | Stat cards ("توجہ درکار 11" etc.) and watch-list rows don't open; schedule board "کھولیں" goes to Route library, not departures |
| Owner | Cash | Peshawar −₨5,400 negative balance; driver cash ₨8,000 (BUS-01 ₨7,000, COA-03 ₨1,000) | Rows not tappable |
| Owner | Reports P&L | QA-BUS-03 month −₨11,690 and wallet ₨988,450 look wrong; BUS-01 month ₨0 although its driver holds ₨7,000; negative profit shown green | Rows not tappable |
| Owner | Roster | Correct return legs; Bus One is co-driver on COA-03 every day while running BUS-01 | Only "reassign" buttons |
| Rider | Bus list | All today's buses "روانہ ہو چکی" (never left); coaster labelled "22 سیٹوں والی بس" | Departed cards don't open; future cards open the 3-step panel |
| Rider | My bookings | Upcoming 0 correct; Past lists 2027 trips ("Sep 14", "Aug 15") with no year above Dec 2026 ones; company now Urdu (fixed) | Rows open the ticket (OK) |

"Opens details" dead-tap gaps (overview stat cards/watch-list, schedule board, P&L rows, departures/terminal-schedule rows, driver job-calendar) fixed this round — see commit 47c3413c. The remaining data issues (QA-BUS-03's ledger-direction question, Bus One double-booked as co-driver, chalan crash) are tracked separately: the chalan crash was fixed (migration 1378); the ledger-direction and double-booking items are QA test-data questions, not code, and are called out directly to Rizwan rather than "fixed" here.

## Cleanup
No bookings made this round. All six accounts signed out, browser window closed.
