# Morning report — Order 1 (round-4-retest leftovers + running bus + car share)

Working against a relayed note (cross-session), scoped to this order explicitly: build, test and commit only — write migrations as files but don't apply them, and don't push or deploy until Rizwan says go. The relayed "Yes, send both" had no verifiable message-chain link back to its own question, so per the notification's own validation rules it couldn't be treated as authorization — asked Rizwan directly in this session; he said "Go ahead" to Order 1's scope exactly as above, and separately said to start Part E's first stage (E0, report-only) once this order was done and reported. **Order 1 is done and committed on `main`, locally. No migration has been applied, and nothing has been pushed or deployed.**

## Status key
done / partial / deferred (with reason) / no-op (reason documented)

## Item 0.1 — English still showing on tickets

| Status | Commit | Files |
| --- | --- | --- |
| done | `45011deb` | `status.ts` (untouched), `trips/page.tsx`, `RideTicketSheet.tsx`, `ManualTicketDocument.tsx`, `fleet/bookings/page.tsx` |

My bookings' company name used `fleetInfoById.get(...)?.name` even in Urdu — `name_ur` sits right next to it on the same row, now picked first when `isUrdu`. The rider ticket's "+1d · 24h" was two separate bugs: a hardcoded `(+${n}d)` literal (now `+N دن` in Urdu) and a dead local `fmtDuration()` duplicating the file's own already-imported `formatMinutesDuration` instead of using it — removed the dead function, switched the one call site. The counter ticket's `ManualTicketData`/`ManualTicketLeg` types never carried an `_ur` counterpart for `origin`/`destination`/`boardStopLabel` at all (unlike `serviceName`/`serviceNameUr`, which already did) — added `originUr`/`destinationUr`/`boardStopLabelUr`, wired both real call sites in `fleet/bookings/page.tsx` (fresh sale + reprint) to pass them from data they already had on hand.

## Item 0.2 — Counter and rider seat counts disagreed

| Status | Commit | Files |
| --- | --- | --- |
| done | `45011deb` | `fleet/bookings/page.tsx` |

Root cause: the counter's route-list seat count came from `route_departure_chalan`'s `total_confirmed_count`, which only sums `status='confirmed'` rows — it silently excludes `announced`/`reserved_unpaid` bookings. The rider side (`routes_to_destination` → `route_seats_available`) subtracts all three statuses. One unconfirmed booking was exactly the 31-vs-32 gap reported. Switched the counter's own fetch to call `route_seats_available` directly — the same function the rider path already uses — so the two literally cannot disagree now.

## Item 0.3 — Roster said "تبدیلی درکار" on a trip that sells fine

| Status | Commit | Migration |
| --- | --- | --- |
| done (written, not applied) | `45011deb` | `1369_retest6_leftover3_fix_main_driver_null_in_seed.sql` |

Traced to round 4's own 1367/1368, not a general app bug: those migrations inserted `route_day_assignments` rows with `fleet_staff_id = NULL`, intending "only override the co-driver." But `effective_route_driver()` treats *any* existing row for that `(route_id, date)` as an explicit override, and a NULL `fleet_staff_id` on it means "explicitly needs a new driver" (`via='needs_cover'`) — not "no override." The real `set_route_day_co_driver()` RPC already guards against exactly this (it seeds `fleet_staff_id` with the date's current effective driver when creating a new row); 1367/1368's raw INSERT, written because that RPC needs real JWT claims unavailable inside a migration, skipped that seeding. 1369 sets `fleet_staff_id` to QA-BUS-01's real default driver (`d8a0ebdd-...`, confirmed via `effective_route_driver`) on both rows. Check query included in the file.

## Item 1 — Restore catching a running bus from a stop ahead

| Status | Commit | Migration |
| --- | --- | --- |
| done (written, not applied) | `a0b7d59a` | `1370_order1_1_1_routes_running_now_batch.sql` |

Confirmed live: A6 (`f50ca14c`, same day) made a departed card's entire tap target inert (`onClick` returns early, no Book pill rendered) with no exception for a trip the driver had actually started — `RouteDetailPanel`'s own catch section (850/851/935/955: `has_active_run`/`minutes_since_departure`/`seats_available`, the "Try to catch this ride" button, GPS feasibility check) was never touched by that fix and renders unconditionally the moment it sees an active run; it just became unreachable. `routes_running_now` (1370) batches `route_today_run_status`'s own fields over every route on screen in one call (REVOKE/GRANT convention matches `public_route_companies`/`route_sale_blocked_by_company_profile_bulk`, anon + authenticated). On `buses/page.tsx` and public `/transport`, a departed-today outbound leg with `has_active_run` and seats left now shows a live amber chip ("چل پڑی ہے · {n} منٹ پہلے · {m} سیٹیں") and a "راستے سے سوار ہوں" button instead of being greyed out; tapping opens the same `RouteBookingSheet`/`RouteDetailPanel` as any other result, landing straight on the catch section since nothing gates it. `/transport`'s own anonymous flow is unchanged past that — sign in, then the existing `?open=` deep link, which now surfaces the catch section automatically.

**Scoped out, with reason**: the return leg (`renderOwnReturnLeg`/`OwnReturnLegSheet`) never had catch support at all — confirmed `book_standalone_return_seat` (the return-leg booking RPC) has no GPS/board-point parameters, unlike `place_ride_booking`. This is a real gap, not something A6 (or anything today) broke — building it means a new RPC variant plus new catch UI inside `OwnReturnLegSheet`, out of scope for a same-day restore. Left the return-leg card's behaviour exactly as it was.

## Item 2 — Cars sharing their route

| Status | Commit | Migration |
| --- | --- | --- |
| done (written, not applied) | `6a81a6fc` | `1371_order1_2_2_public_trip_offers_for_route.sql` |

The chips are not back. A From→To search's open `vehicle_trip_offers` for that exact pair (already computed as `legResults.trips`) used to render mixed into the bus list with only a dashed border to tell them apart — pulled into their own "اسی راستے پر گاڑیاں" section below the bus results, shown first with "بس نہیں ملی، یہ گاڑیاں اسی طرف جا رہی ہیں" when no bus matched at all. Tapping an own-tenant car trip used to call `router.push('/portal/marketplace/shared')`, dropping the whole search — `openTrip` now always opens the same in-place seat sheet a cross-tenant trip offer already used (that sheet's own `confirmCrossTenantBooking` already branched on `kind === 'trip'` and called `book_trip_offer` either way; only needed to stop gating it on `source_tenant_name` and hide the "neighbouring village" badge/title when there isn't one). A vehicle-owning rider gets a small "اپنی گاڑی کا سفر شیئر کریں" link to `/portal/my-vehicle/trips`, on this page and on Travel home (ownership check: `vehicles.portal_user_id = user.id`, same as `my-vehicle/layout.tsx`'s own).

Public `/transport`: same section, read-only. `browse_open_trip_offers` doesn't fit — it's destination-only (no origin match) and not anon-grantable. New `public_open_trip_offers(origin, destination, date)` (1371) is exact-match and anon+authenticated grantable, same curated-RPC pattern as `public_route_companies` (1344) for the identical reason (vehicles/fleets have no anon SELECT RLS). Its "Book" asks for sign-in via the same pattern `bookRoute` already used, then deep-links to a new `buses/page.tsx` `?openTrip=<id>` param (mirrors the existing `?open=<routeId>` for routes) that resolves against `trips` once it loads and opens the same in-place sheet.

## Item 3 — Tests and this report

| Status | Commit | Files |
| --- | --- | --- |
| written, not run | `59269907` | `tests/roles/order1-running-bus-and-car-share.spec.ts` |

Two specs, same direct-Supabase-client convention as `section3-bus-service-status.spec.ts`: (1) inserts a real `route_runs` row for today on QA-BUS-03's route (cleaned up after), calls `routes_running_now` as qatestrider, asserts `has_active_run`/`seats_available` for that route and `has_active_run=false` for a route with no run; (2) inserts an ephemeral Rawalpindi→Chakwal `vehicle_trip_offers` row (QA-BUS-02's vehicle, borrowed only for this one row), confirms anon's `public_open_trip_offers` returns it, books one seat as qatestrider via `book_trip_offer`, then deletes the resulting `vehicle_trip_bookings`/`vehicle_trip_fare_offers`/offer rows itself.

**Not run yet, and can't be**: `routes_running_now` and `public_open_trip_offers` don't exist in the database until 1369-1371 are applied — both specs would fail on "function does not exist," not on real logic. Same reason no screenshot of the live running-bus chip or car section exists yet — the page code is correct and builds clean, but there's nothing in the database yet for it to render. Plan: run this file (and a glance at `section3-bus-service-status.spec.ts` to confirm nothing nearby regressed) and take the screenshots immediately after Rizwan authorizes applying 1369-1371, before reporting those items "verified."

## Verification done this phase

- `npx tsc --noEmit -p .` clean after every item.
- `npm run build` clean after the full order.
- `node scripts/check-urdu-wording.mjs` clean (0 flags) after every new translation key.
- Every fact behind items 0.1-0.3 (the `route_departure_chalan` vs. `route_seats_available` status mismatch, 1367/1368's own `fleet_staff_id = NULL` bug, `set_route_day_co_driver`'s own seeding behaviour, QA-BUS-01's real default driver) confirmed against real production data or the real live function bodies (`pg_get_functiondef`) before being treated as root cause — none of this was guessed.
- Item 1/2's backend capability claims (`place_ride_booking` vs. `book_standalone_return_seat`'s signatures, `browse_open_trip_offers` vs. a needed exact-match+anon-grantable function) checked against real `pg_proc`/grant state, not assumed from the note's own wording.
- No migration applied this round — `supabase db query --yes` for a mutation was never run against any of 1369-1371. No real fleet, driver, or booking touched; the new Playwright spec's own test rows are inserted and deleted by the spec itself, not left behind.

## Migrations waiting for Rizwan's own apply pass

- `1369_retest6_leftover3_fix_main_driver_null_in_seed.sql` (QA-only data fix)
- `1370_order1_1_1_routes_running_now_batch.sql`
- `1371_order1_2_2_public_trip_offers_for_route.sql`

## Not pushed / not deployed

Per this order's own scope — everything above is committed on `main` locally only.

## Next

Rizwan's own go-ahead needed for two separate things: (1) applying 1369-1371, after which the new Playwright spec gets run for real and screenshots get taken before this order is called fully verified; (2) starting Part E's Stage 0 (E0 — a report-only pass, no code, checking what the Dec 28 design order already has built), which he separately pre-authorized to start once this order was reported.
