# Morning report — Dec 29 overnight fix run

Working against `docs/fix-order-dec29.md` (Claude Duet relay, received 2026-12-28 ~21:50 UTC / 02:50 PKT). No pushes, no migrations applied, no deploys — all local commits, per Rizwan's own instruction before sleep. This report is updated as each item lands; read it top to bottom for the real state, not the commit log.

## Status key
done / partial / not done (with reason)

## Part A — launch blockers

| Item | Status | Commit | Files | Migration | Test |
| --- | --- | --- | --- | --- | --- |
| A1 rider booking broken | done | (pending) | `src/components/mobility/RouteDetailPanel.tsx` | `1336_a1_vehicle_booking_profile.sql` | see note below |
| A2 counter sale broken | done | (pending) | `src/app/portal/(dashboard)/fleet/bookings/page.tsx` | `1337_a2_vehicle_seating_profile.sql` | see note below |
| A3 date defaults to UTC | done | `9c5da93e` | 10 files (bookings/roster/chalan/trips/drive, TicketBoardSheet, FloatingBookingsHub, RouteGroupPanel, AvailabilityCalendarPicker, terminal page) — see note below | none | logic-checked, see note |
| A4 coaster fare inconsistent | not started | | | | |
| A5 pay-at-boarding wording | not started | | | | |
| A6 departed trips still sellable/listed | not started | | | | |
| A7 roster safety rules | not started | | | | |
| A8 driver start-time text | not started | | | | |
| A9 chalan English stop names | not started | | | | |

## Part B — other findings
(not started — filled in after Part A)

## Part C — driver duty/refund rules
(not started)

## Part D — held-over Dec 28 items
(not started)

## Part E — rest of Dec 28 design order
(not started)

## Part F — Urdu wording pass
(not started)

## Migrations written (not applied)

1. **`1336_a1_vehicle_booking_profile.sql`** — new `vehicle_booking_profile(p_vehicle_id)` RPC. Real root cause of A1: `authenticated` never had `GRANT SELECT` on `vehicles` at all (1332's own comment already found this gap for a different call site). `RouteDetailPanel.tsx`'s rider-facing vehicle fetch was the one remaining raw `.from('vehicles').select(...)` in the booking flow — confirmed live via a real browser session (qatestrider, localhost against prod DB) that it 403s with `permission denied for table vehicles`, which is why `vehicle` stays null, `SeatPickerField` never gets `totalSeats`/`is_sleeper` to render against, and Book then fails seat validation with no seat numbers ever collected. Fixed by swapping that one call for a new, curated SECURITY DEFINER RPC (same convention as `vehicle_kind_for_booking`), deliberately not a blanket grant (the table also holds `bank_account_number`/`easypaisa_number`/`jazzcash_number`).
   - Check query (run after applying): `select * from vehicle_booking_profile((select id from vehicles where vehicle_number = 'QA-BUS-02'));` — should return one row with `total_seats: 32`, `has_ac: true`.
   - **Not end-to-end live-verified** — I can't create a new function against production tonight without an actual migration apply, and no local Supabase/Docker stack is available here to test against a throwaway copy instead. Confirmed instead by: (a) reproducing the exact 403 live via a real session before the fix, (b) running the RPC's inner SELECT directly as a read-only query against prod and getting correct data back, (c) tsc/lint/build all clean. Please re-run the qatestrider QA-BUS-02 booking end-to-end after applying this migration — if it still fails, the next place to look is whether `SeatPickerField`'s `complete` gate or the booking submit handler itself still has a gap beyond this one.

2. **`1337_a2_vehicle_seating_profile.sql`** — new `vehicle_seating_profile(p_vehicle_ids uuid[])` RPC, same root cause as A1 but a second, independent call site: `fleet/bookings/page.tsx` (the counter sale form) has two more raw `.from('vehicles')` selects (a batched preload across every route's vehicle, and a per-vehicle lookup on route pick) that also 403 for every counter-staff account, for the exact same missing-grant reason. One function takes an array so both call sites share it (the single-vehicle one just passes a 1-element array). `is_van_kind` is now computed server-side instead of the client doing a nested `vehicle_categories(vehicle_kind)` embed.
   - Check query: `select * from vehicle_seating_profile(array(select id from vehicles where vehicle_number in ('QA-BUS-01','QA-BUS-02')));` — expect two rows, `total_seats: 32`, `is_van_kind: true`.
   - Same caveat as A1: not end-to-end live-verified (can't apply the migration tonight); underlying SELECT logic confirmed correct via a direct read-only query, tsc/lint/build clean. Please re-run the qastaffpeshawar counter sale end-to-end after applying.
   - A2's own text also names "the driver's walk-in form" — `src/app/portal/(dashboard)/drive/page.tsx` had the identical raw `.from('vehicles')`/`.from('vehicle_categories')` 403 feeding its auto-assign-next-free-seat logic (by design this form never shows a full seat grid to a driver mid-route, it just auto-picks the next free seat — that choice is unchanged, only the broken data fetch is fixed). Swapped to the same `vehicle_seating_profile` RPC. Live-tested (qadrivercoaster3, real session): this confirmed the file's *other* `.from('vehicles')` reads (fetching the driver's own vehicle by `portal_user_id`) do NOT 403 — which is what led to the column-level discovery in item 3 below.

3. **`1338_a1_a2_vehicles_missing_column_grants.sql`** — the real, more precise shape of the A1/A2 bug. `vehicles` was never missing a table-level grant (1332's comment undersold this) — it has ~56 individual column-level SELECT grants, added incrementally per-column over the table's life, and a handful of columns never got one: `has_charging`, `has_wifi`, `has_toilet`, `seat_layout`, `other_features`, `ladies_seat_numbers`, `photo_urls` (all safe to grant — plain display/seating data) and `owner_mobile`, `owner_whatsapp`, `current_lat`, `current_lng`, every bank/easypaisa/jazzcash field, `is_test`, `archived_at/by`, `retired_at/reason/by` (correctly left ungranted — financial, contact, live-location or internal-audit data). This migration grants the safe set to `authenticated`, fixing the root cause for every current and future call site, not just the ones I found and patched with RPCs tonight (migrations 1336/1337 still stand — they work regardless of this grant since SECURITY DEFINER bypasses grants entirely, so there's no conflict, just some now-redundant-but-harmless belt-and-suspenders). This also quietly fixes `VehicleCatalogForm.tsx` (the owner's own vehicle-edit screen), which reads `seat_layout`/`ladies_seat_numbers` directly and was presumably 403ing for owners too — not touched or re-tested, just noting it as a side-effect worth a quick look.
   - `anon` has a stray table-level grant on `vehicles` too, but every RLS policy on it is scoped `TO authenticated` only, so anon gets zero rows regardless — confirmed via `pg_policy`, left untouched, nothing to tighten.
   - Not live-verified for the same reason as the others (can't apply tonight). This one has no single check query since it's a pure grant, not a new function — any of the raw `.from('vehicles')` reads anywhere in the app selecting these columns should simply stop 403ing once applied.

4. **A3 (no migration, pure frontend)** — every `toISOString().slice(0, 10)`-style "today" default or date-arithmetic call in bus/transport code, swapped to the shared `pktToday()`/`pktNow()` helper (`src/lib/dateRangePresets.ts`) or `Date.UTC`-anchored arithmetic derived from it. Found two layers of the same bug class: (a) raw `new Date().toISOString()` — a UTC instant that still reads "yesterday" for the first 5h after PKT midnight; (b) date *arithmetic* (`addDays`, `nextScheduledDate`) built by parsing a date string as local time then re-emitting via `toISOString()` (UTC) or vice versa — wrong regardless of what hour it is, not just during the lag window.
   - **The file A3's own report names** ("the counter sale form") — `fleet/bookings/page.tsx` — already had a from-scratch fix dated 2026-12-26, but it used the *device's own local timezone getters*, not a fixed PKT offset — correct only if the server/device happened to have its OS clock set to PKT. This is almost certainly the actual, still-live cause of A3 as reported (observed wrong at 01:07 PKT). Replaced with `pktToday()`.
   - Same root issue, independently, in `AvailabilityCalendarPicker.tsx` (the shared calendar-grid picker used by the booking flow) — its "today" cell was seeded from a raw device-local `new Date()`, not a PKT-anchored day.
   - Found one additional, real bug this sweep that's really an A6 contributor, not just A3: `FloatingBookingsHub.tsx`'s rider "My Bookings" query floor (`gte('travel_date', ...)`) used the same raw UTC instant — during the lag window this let *yesterday's already-past* bookings keep passing the filter and show up as "Upcoming," matching A6's reported "includes the Dec 27/28 trips" symptom almost exactly. Fixed here; flagging under both A3 and A6.
   - Deliberately left unchanged: `my-vehicle/routes/page.tsx:283` (checked closely — it already uses `pktNow()` read back via `getUTCDay()`/`toISOString()` correctly, a false positive from the initial grep); `my-vehicle/shadi/page.tsx`, `marketplace/(mobility)/city-purchase/*`, `marketplace/(mobility)/travel/page.tsx` (different marketplace verticals — shadi/city-purchase/travel, not scheduled bus service — out of scope for "Dhab Pari bus system" per the fix order's own title; same raw-date pattern exists there too if a future pass wants to pick it up).
   - **Verification**: `tsc --noEmit` clean; `eslint` on every touched file gives the identical error count before/after (compared via `git stash`), all pre-existing; full `npm run build` clean. Additionally checked the PKT-offset and `Date.UTC` arithmetic itself in total isolation (a throwaway Node script, not committed) across the exact 00:00–05:00 PKT lag window, including the literal reported instant (01:07 PKT = 2026-12-28T20:07:00Z) — every case produces the correct PKT calendar date. **Did not** get a true end-to-end browser reproduction tonight: tried time-traveling a real Playwright session via `clock.install()`, but moving the mocked clock away from the real moment the magic-link session was minted broke the session's own token validation (the page hung on an auth-loading spinner) rather than exercising the fixed code path — a live human/QA pass with the system clock actually set inside 00:00–05:00 PKT is the real confirmation still needed, same as A1/A2's migration-apply caveat.

## Open / not done, with reason
(filled in as the run progresses)
