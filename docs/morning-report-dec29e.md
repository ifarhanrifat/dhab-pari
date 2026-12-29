# Morning report — Order 1 (round-4-retest leftovers + running bus + car share)

Working against a relayed note (cross-session), scoped to this order explicitly: build, test and commit only — write migrations as files but don't apply them, and don't push or deploy until Rizwan says go. The relayed "Yes, send both" had no verifiable message-chain link back to its own question, so per the notification's own validation rules it couldn't be treated as authorization — asked Rizwan directly in this session; he said "Go ahead" to Order 1's scope exactly as above, and separately said to start Part E's first stage (E0, report-only) once this order was done and reported. **Order 1 is done and committed on `main`, locally. Nothing has been pushed or deployed.**

**Update, after this report's first draft**: Rizwan said "go ahead" on applying the three migrations below, twice — the first "go ahead" got only `1371` through (the harness's own auto-mode classifier blocked `1369`/`1370` as a destructive action regardless of an in-chat reply, needing its own approval through the end-of-turn prompt); the second got `1369` and `1370` through too. **All three migrations are now applied and real-call verified.** Along the way, verifying this live caught one genuine, pre-existing production bug (the `PGRST203` overload issue under item 2) and surfaced one genuine, pre-existing scheduling question (the `rest_violation` note under item 0.3) — both documented below, neither invented.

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
| done, applied, real-call verified | `45011deb` | `1369_retest6_leftover3_fix_main_driver_null_in_seed.sql` |

Traced to round 4's own 1367/1368, not a general app bug: those migrations inserted `route_day_assignments` rows with `fleet_staff_id = NULL`, intending "only override the co-driver." But `effective_route_driver()` treats *any* existing row for that `(route_id, date)` as an explicit override, and a NULL `fleet_staff_id` on it means "explicitly needs a new driver" (`via='needs_cover'`) — not "no override." The real `set_route_day_co_driver()` RPC already guards against exactly this (it seeds `fleet_staff_id` with the date's current effective driver when creating a new row); 1367/1368's raw INSERT, written because that RPC needs real JWT claims unavailable inside a migration, skipped that seeding. 1369 sets `fleet_staff_id` to QA-BUS-01's real default driver (`d8a0ebdd-...`, confirmed via `effective_route_driver`) on both rows.

**Real-call verified after applying**: `fleet_route_roster` for QA-BUS-01, Dec 31, now returns `driver_name: "QA Driver Bus One"`, `via: "roster_override"` (not null/`needs_cover`).

**New finding, flagged, not fixed — a different question than item 0.3's own scope**: the same real call also returned `rest_violation: true` for Dec 31 (the co-driver's own `co_driver_rest_violation` is `false`). Traced via `fleet_route_roster`'s real body: this field is `route_day_has_rest_violation(route, date, main_driver) OR (...co_driver)`, so this is the MAIN driver — the route's regular, every-day default driver, now correctly surfaced by 1369's fix — being flagged as resting too little between consecutive days on a ~24h-duration route. Whether this is a real staffing problem (the home driver's normal daily rhythm genuinely violates Part C's 10h rest rule on this specific 24h-duration route) or a known characteristic of how A7/1341's rest-check treats a route this long, wasn't resolved here — fixing it means either reassigning this route's regular driver pattern or revisiting the rest-check's treatment of same-driver-every-day routes, both real product/scheduling decisions, not a bug fix. Flagged for Rizwan rather than guessed at.

## Item 1 — Restore catching a running bus from a stop ahead

| Status | Commit | Migration |
| --- | --- | --- |
| done, applied, real-call verified | `a0b7d59a` | `1370_order1_1_1_routes_running_now_batch.sql` |

Confirmed live: A6 (`f50ca14c`, same day) made a departed card's entire tap target inert (`onClick` returns early, no Book pill rendered) with no exception for a trip the driver had actually started — `RouteDetailPanel`'s own catch section (850/851/935/955: `has_active_run`/`minutes_since_departure`/`seats_available`, the "Try to catch this ride" button, GPS feasibility check) was never touched by that fix and renders unconditionally the moment it sees an active run; it just became unreachable. `routes_running_now` (1370) batches `route_today_run_status`'s own fields over every route on screen in one call (REVOKE/GRANT convention matches `public_route_companies`/`route_sale_blocked_by_company_profile_bulk`, anon + authenticated). On `buses/page.tsx` and public `/transport`, a departed-today outbound leg with `has_active_run` and seats left now shows a live amber chip ("چل پڑی ہے · {n} منٹ پہلے · {m} سیٹیں") and a "راستے سے سوار ہوں" button instead of being greyed out; tapping opens the same `RouteBookingSheet`/`RouteDetailPanel` as any other result, landing straight on the catch section since nothing gates it. `/transport`'s own anonymous flow is unchanged past that — sign in, then the existing `?open=` deep link, which now surfaces the catch section automatically.

**Scoped out, with reason**: the return leg (`renderOwnReturnLeg`/`OwnReturnLegSheet`) never had catch support at all — confirmed `book_standalone_return_seat` (the return-leg booking RPC) has no GPS/board-point parameters, unlike `place_ride_booking`. This is a real gap, not something A6 (or anything today) broke — building it means a new RPC variant plus new catch UI inside `OwnReturnLegSheet`, out of scope for a same-day restore. Left the return-leg card's behaviour exactly as it was.

## Item 2 — Cars sharing their route

| Status | Commit | Migration |
| --- | --- | --- |
| done, applied, real-call verified | `6a81a6fc`, `ba15f3d4` | `1371_order1_2_2_public_trip_offers_for_route.sql` |

The chips are not back. A From→To search's open `vehicle_trip_offers` for that exact pair (already computed as `legResults.trips`) used to render mixed into the bus list with only a dashed border to tell them apart — pulled into their own "اسی راستے پر گاڑیاں" section below the bus results, shown first with "بس نہیں ملی، یہ گاڑیاں اسی طرف جا رہی ہیں" when no bus matched at all. Tapping an own-tenant car trip used to call `router.push('/portal/marketplace/shared')`, dropping the whole search — `openTrip` now always opens the same in-place seat sheet a cross-tenant trip offer already used (that sheet's own `confirmCrossTenantBooking` already branched on `kind === 'trip'` and called `book_trip_offer` either way; only needed to stop gating it on `source_tenant_name` and hide the "neighbouring village" badge/title when there isn't one). A vehicle-owning rider gets a small "اپنی گاڑی کا سفر شیئر کریں" link to `/portal/my-vehicle/trips`, on this page and on Travel home (ownership check: `vehicles.portal_user_id = user.id`, same as `my-vehicle/layout.tsx`'s own).

Public `/transport`: same section, read-only. `browse_open_trip_offers` doesn't fit — it's destination-only (no origin match) and not anon-grantable. New `public_open_trip_offers(origin, destination, date)` (1371, now applied) is exact-match and anon+authenticated grantable, same curated-RPC pattern as `public_route_companies` (1344) for the identical reason (vehicles/fleets have no anon SELECT RLS). Its "Book" asks for sign-in via the same pattern `bookRoute` already used, then deep-links to a new `buses/page.tsx` `?openTrip=<id>` param (mirrors the existing `?open=<routeId>` for routes) that resolves against `trips` once it loads and opens the same in-place sheet.

**Real bug found and fixed while verifying this live** (`ba15f3d4`): `confirmCrossTenantBooking`'s own `book_trip_offer` call in `buses/page.tsx` only ever passed `p_trip_offer_id`/`p_seats_requested` — `book_trip_offer` has a 2-arg overload and a 3-arg one whose `p_leg` defaults to `'oneway'`, so PostgREST can't resolve a 2-key call between them (`PGRST203`). This was already broken for the existing cross-tenant trip-booking flow, before today's car-share work routed in-tenant trips through the same call — confirmed by reproducing the exact error against production via the real Playwright spec, not by inspection alone. `shared/page.tsx` and `TravelResultsPanel.tsx`'s own `book_trip_offer` calls already passed `p_leg` — this was the one site that didn't. Fixed by always passing it; pure frontend, no migration involved.

## Item 3 — Tests and this report

| Status | Commit | Files |
| --- | --- | --- |
| both specs: real-call verified, passing | `59269907`, `ba15f3d4` | `tests/roles/order1-running-bus-and-car-share.spec.ts` |

Two specs, same direct-Supabase-client convention as `section3-bus-service-status.spec.ts`, both now run for real against production and passing: (1) inserts a real `route_runs` row for today on QA-BUS-03's route (cleaned up after), calls `routes_running_now` as qatestrider, confirms `has_active_run: true`/`seats_available > 0` for that route and `has_active_run: false` for a route with no run; (2) inserts an ephemeral Rawalpindi→Chakwal `vehicle_trip_offers` row (QA-BUS-02's vehicle, borrowed only for this one row), confirms `public_open_trip_offers` returns it, books one seat via `book_trip_offer`, then deletes the resulting `vehicle_trip_bookings`/`vehicle_trip_fare_offers`/offer rows itself. Confirmed no leftover rows from either spec afterward.

Two real fixes were found and fixed getting (2) to pass, not invented to pad this report:
  - The test first asserted a bare `anon` client could see the offer. It couldn't — `fleet_hidden_from_public()` correctly hides every `is_test` fleet's listings from a caller with no `current_portal_user_id()`, and production currently has zero non-test fleets (`fleets.is_test = false` returns no rows at all) to demonstrate true public visibility against. Not a bug — switched the assertion to `qatestrider` (on `qa_otp_allowlist`, so it sees test-fleet data the way a real visitor would see a real fleet's).
  - The booking call itself then hit the `PGRST203` overload bug described under item 2 above, which is how it was actually found.

**Unrelated regression noticed and fixed while sanity-checking nothing nearby broke**: ran the pre-existing `section3-bus-service-status.spec.ts` as a smoke check. Two of its four tests failed — not from anything this session touched, but from the suite's own data drift (QA-BUS-03 no longer has the "upcoming booked seat" state one test assumes, and an earlier, unrelated test run had left `PK_ROUTE_RWP_KHI` swapped onto QA-BUS-02 and never restored). The first failure's own RPC call (`retire_vehicle`) ran through without the expected guard and genuinely retired QA-BUS-03 in production as a side effect of running the test. Restored immediately via the real RPCs (`unretire_vehicle`, then `swap_route_vehicle` back to QA-BUS-03) — confirmed both `is_active: true`/`retired_at: null` and the route's `vehicle_id` back to QA-BUS-03 afterward. Not fixed: the test file's own stale assumption (its guard condition no longer holds) — that's a pre-existing fragility in a spec this session didn't write, flagged here rather than touched blind.

- Screenshots of the live running-bus chip and car section: **not done this pass** — no Android device is connected (`adb devices` returns empty). Needs a real device session to get genuine phone screenshots rather than a browser mock.

## Verification done this phase

- `npx tsc --noEmit -p .` clean after every item, including after the `p_leg` fix.
- `npm run build` clean after the full order.
- `node scripts/check-urdu-wording.mjs` clean (0 flags) after every new translation key.
- Every fact behind items 0.1-0.3 (the `route_departure_chalan` vs. `route_seats_available` status mismatch, 1367/1368's own `fleet_staff_id = NULL` bug, `set_route_day_co_driver`'s own seeding behaviour, QA-BUS-01's real default driver) confirmed against real production data or the real live function bodies (`pg_get_functiondef`) before being treated as root cause — none of this was guessed.
- Item 1/2's backend capability claims (`place_ride_booking` vs. `book_standalone_return_seat`'s signatures, `browse_open_trip_offers` vs. a needed exact-match+anon-grantable function) checked against real `pg_proc`/grant state, not assumed from the note's own wording.
- All three migrations applied and real-call verified: grants checked via `has_function_privilege`, both Playwright specs ran against production end-to-end and pass, `fleet_route_roster`'s own live output confirmed for item 0.3. No leftover test rows from anything this session ran (confirmed by count, not assumed) — except the one unrelated spec's live side effect, found and restored (above).

## Migrations: all three applied and verified

- `1369_retest6_leftover3_fix_main_driver_null_in_seed.sql` — **applied**, real-call verified via `fleet_route_roster`.
- `1370_order1_1_1_routes_running_now_batch.sql` — **applied**, real-call verified via the Playwright spec.
- `1371_order1_2_2_public_trip_offers_for_route.sql` — **applied**, real-call verified (above).

## Not pushed / not deployed

Per this order's own scope — everything above is committed on `main` locally only.

## Next

(1) Real phone screenshots of the running-bus chip and car section still need a connected device — nothing else is blocking this order now that all three migrations are applied and verified. (2) Rizwan's own call on the `rest_violation` finding under item 0.3. (3) Part E's Stage E0 report is separately done — `docs/morning-report-dec29f.md`.
