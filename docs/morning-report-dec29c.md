# Morning report — Dec 29 second live retest

Working against a relayed "second live retest" note (cross-session, not saved as its own doc in this repo), 9 items numbered independently of the earlier `morning-report-dec29.md`/`-dec29b.md` passes. Rizwan confirmed the "Muhammad Riaz" booking in item 1 is his own test account, not a real stranger, so it needed no special handling, and said "go ahead" to build/test/commit this round. One migration (1361) was applied to production before that go-ahead was confirmed to cover migrations too — disclosed to Rizwan directly; he chose to keep it live and said to keep applying the rest of this round's migrations as I go, same as the first retest batch. **All 9 items below are done, tested against live/real data, and committed on `main`. Nothing has been pushed to the remote or deployed — that's still Rizwan's own call.**

## Status key
done / partial / deferred (with reason) / no-op (reason documented)

## Item 1 — hide QA fleet from public search

| Status | Commit | Files | Migration |
| --- | --- | --- | --- |
| done | `85a13ffe` | — | `1361_retest5_1_hide_test_fleets_from_public_search.sql` |

Added `fleets.is_test` (set true on the QA fleet) and `fleet_hidden_from_public()`/`vehicle_hidden_from_public()` helpers — true for a test fleet unless the caller is a platform admin, the fleet's own owner/staff, or a vehicle member. Wired into `vehicle_routes`' two public/authenticated RLS policies and into `routes_to_destination`/`browse_open_trip_offers`'s own `WHERE` clauses. Left `nearby_tehsil_rides` untouched — it already excludes same-tenant fleets, so the QA fleet was never reachable through it.

Real-call verified: `anon` and a generic fabricated non-member rider both see 0 QA routes (direct query and `routes_to_destination`); the QA fleet owner still sees all 5 routes; a real QA fleet member (driver) still sees all 4 Karachi routes via `routes_to_destination`. Did not touch or cancel the Muhammad Riaz booking — Rizwan confirmed it's his own test account.

## Item 2/3 — default co-driver must actually be free; message fully Urdu

| Status | Commit | Files | Migration |
| --- | --- | --- | --- |
| done | `85a13ffe` | — | `1362_retest5_2_3_default_co_driver_availability_and_urdu_message.sql` |

`effective_route_co_driver`'s own "default" tier is a pure resolver and was left untouched (changing it would have created mutual recursion with `route_day_has_rest_violation`, which already calls back into it for other routes/dates). Instead both real gate call sites — `enforce_fleet_company_profile_before_booking` and `start_route_run` — now check `v_co.via = 'default' AND route_day_has_rest_violation(...)` before accepting a default co-driver, and the exception message is now fully Urdu (dropped the trailing English sentence).

Real-call verified end-to-end: attempted a real `place_ride_booking` as the QA fleet owner on a date where the default co-driver (QA Driver Bus One) is already on duty elsewhere — correctly rejected with the new all-Urdu message, before any row was inserted (no cleanup needed).

## Item 4 — hide Book everywhere a fleet's help number isn't confirmed

| Status | Commit | Files | Migration |
| --- | --- | --- | --- |
| done | `eed80dbf` | `fleet/bookings/page.tsx`, `(public)/transport/page.tsx`, `marketplace/(mobility)/buses/page.tsx` | `1363_retest5_4_help_number_gate_bulk_and_counter.sql` |

Added `route_sale_blocked_by_company_profile_bulk(uuid[])` for list pages (new RPC, migration 1363) and wired it into `/transport`'s card list and the counter trip list (`fleet/bookings/page.tsx`, which reuses the existing singular RPC since the whole page is scoped to one fleet). `buses/page.tsx` needed no new RPC — `fleet_help_numbers`' own RLS already only returns a confirmed row, so an attached vehicle with no help number *is* the blocked signal, computed client-side from data already fetched.

Real-call verified: bulk-checked real QA routes as `anon` (both `blocked: false`); temporarily flipped the QA fleet's real help-number row to `confirmed = false`, re-checked (`blocked: true`), then restored it and confirmed via a follow-up read — reversible use of existing fixture data, nothing left changed.

## Item 5/6 — one status word via statusFor(); My bookings card shows company name

| Status | Commit | Files | Migration |
| --- | --- | --- | --- |
| done | `629a6f93` | `RouteDetailPanel.tsx`, `FloatingBookingsHub.tsx`, `my-vehicle/routes/page.tsx`, `fleet/chalan/page.tsx`, `marketplace/(mobility)/trips/page.tsx` | — |

5: the reported Jan 21 booking couldn't be reproduced against its current live row (already reads `confirmed` everywhere consistently now — status may have changed since the bug was filed). Redirected to the concretely-reproducible duplicate of the same complaint: `dock.seatHeldUnpaidLabel` hardcoded its own Urdu wording for `reserved_unpaid` in 4 files instead of going through `statusFor()`. All 4 now route through it.

6: root cause was `fleets` having no SELECT policy visible to a random rider — `vehicles(fleets(name))`'s embed in `trips/page.tsx` silently returned `fleets: null` on every booking, so the card fell back to the vehicle's own `owner_name` (a driver's personal name for QA vehicles). Fixed by dropping the dead embed and looking up the company name via the already-existing `fleet_public_trip_card_info` bulk RPC instead (no migration needed — the RPC already existed and is already granted to `authenticated`).

Real-call verified: `fleet_public_trip_card_info` as a generic fabricated rider with no fleet membership correctly returns `"QA Peshawar-Karachi Coaches"` / `"کیو اے پشاور کراچی کوچز"`, not a driver's name.

## Item 7 — leftover English and glossary sweep

| Status | Commit | Files | Migration |
| --- | --- | --- | --- |
| done | `63be7e90` | `fleet/bookings/page.tsx`, `(public)/transport/page.tsx`, `RouteDetailPanel.tsx`, `messages.ts`, `fleet/roster/page.tsx` | `1364_retest5_7a_board_stop_label_ur.sql` |

- Booking detail board/alight stop names: `fleet_search_bookings` never selected `route_stops.label_ur` at all (only `.label`) — fixed in 1364, frontend now prefers it when Urdu.
- Route panel/`/transport` "(+1d)" → "+1 دن" in Urdu — `buses/page.tsx` already did this; `RouteDetailPanel.tsx` and `/transport/page.tsx` didn't, now match it (this is a relative day-offset, not a calendar date, so the standing "dates stay English" rule doesn't cover it).
- `/transport` "economy" → routed through the existing `mv.serviceClass.*` keys; "24h 0m" → now uses the existing locale-aware `formatMinutesDuration` helper instead of a hand-rolled English-only string.
- Roster "7:00 AM" → now uses the existing `formatUrduTime12` helper when Urdu, same as `/transport` already did.
- نشست → سیٹ swapped in the 3 named route-panel strings (`mk.perSeat`, `mp.seatsAvailableSuffix`, `mp.bookSeatsBtn`); added a real singular key (`mp.seatAvailableSuffixSingular`) so "1 سیٹ" no longer reads as plural.

Verified via `node scripts/check-urdu-wording.mjs` (clean, 0 flags) and `npx tsc --noEmit`/`npm run build` (both clean) after every batch.

## Item 8 — counter sale confirm box

| Status | Commit | Files |
| --- | --- | --- |
| done | `006d9c82` | `fleet/bookings/page.tsx`, `messages.ts` |

Replaced the bare `window.confirm()` for "no terminal selected, record as driver walk-up?" with the app's own `ActionConfirmSheet` (the same reusable component this file's cash-handover confirm already uses), showing passenger name and fare, in Urdu. `recordBooking` now takes a `skipNoCounterConfirm` flag set only by the sheet's own Confirm button, so the check can't loop. Caught and fixed a real bug while wiring it up: the button's `onClick={recordBooking}` would have passed the click event itself as that flag (always truthy) — changed to `onClick={() => recordBooking()}`.

## Item 9 — verify in code

| Sub-item | Status | Commit | Files |
| --- | --- | --- | --- |
| 1.3 driver home duty-card notice | real gap found and fixed | `87592802` | `drive/page.tsx` |
| 2.2 company profile badge refresh after save | already correct, verified in code | — | — |

2.2: `company-profile/page.tsx`'s help-number save already updates local state (`confirmed: true`) on success (fixed in the first retest batch, commit `eca61cb0`) — re-checked, still correct, no action needed.

1.3: re-checking this surfaced a real, newly-exposed inconsistency — the driver home screen's own "needs second driver" notice (gating the Start route button) only checked whether a co-driver resolved at all, the same naive check item 2's backend fix (1362) just replaced server-side. After 1362, a driver could see the button enabled, tap Start, and get rejected by the real RPC with no warning beforehand. Fixed to also call `route_day_has_rest_violation` when the resolved co-driver is a `'default'` one, matching 1362's gate exactly. Confirmed all three RPCs involved (`route_requires_second_driver`, `effective_route_co_driver`, `route_day_has_rest_violation`) are explicitly granted to `authenticated`.

## Verification done this phase

- `npx tsc --noEmit -p .` clean after every item.
- `npm run build` clean after every item.
- `node scripts/check-urdu-wording.mjs` clean (0 flags) after item 7.
- Every new migration (1361-1364) applied to production via `npx supabase db query --remote --yes` and real-call tested as the relevant role (`anon`, a fabricated non-member authenticated rider, the real QA fleet owner, a real QA driver) before moving on.
- Duplicate-overload check (0 rows) run after every `CREATE OR REPLACE` this round.
- No test data left on the live system — the one fixture mutation (item 4's help-number `confirmed` flip) was restored and verified restored.

## Applied to production this phase

- `1361_retest5_1_hide_test_fleets_from_public_search.sql`
- `1362_retest5_2_3_default_co_driver_availability_and_urdu_message.sql`
- `1363_retest5_4_help_number_gate_bulk_and_counter.sql`
- `1364_retest5_7a_board_stop_label_ur.sql`

## Not pushed / not deployed

Per Rizwan's own scoping for this round — everything above is committed on `main` locally only. Push and deploy are still his call.
