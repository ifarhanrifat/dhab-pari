# Morning report — Dec 29 overnight fix run

Working against `docs/fix-order-dec29.md` (Claude Duet relay, received 2026-12-28 ~21:50 UTC / 02:50 PKT). No pushes, no migrations applied, no deploys — all local commits, per Rizwan's own instruction before sleep. This report is updated as each item lands; read it top to bottom for the real state, not the commit log.

## Status key
done / partial / not done (with reason)

## Part A — launch blockers

| Item | Status | Commit | Files | Migration | Test |
| --- | --- | --- | --- | --- | --- |
| A1 rider booking broken | done | (pending) | `src/components/mobility/RouteDetailPanel.tsx` | `1336_a1_vehicle_booking_profile.sql` | see note below |
| A2 counter sale broken | done | (pending) | `src/app/portal/(dashboard)/fleet/bookings/page.tsx` | `1337_a2_vehicle_seating_profile.sql` | see note below |
| A3 date defaults to UTC | not started | | | | |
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

## Open / not done, with reason
(filled in as the run progresses)
