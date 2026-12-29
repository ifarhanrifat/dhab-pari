# Morning report — Dec 29 third live retest (round 4)

Working against a relayed "round 4" note (cross-session, from the third live retest, 15:35-15:55 PKT against commit `24182b24`), 6 fix items plus one QA-only seed item, scoped by the sending session's own note: build, test and commit only — write migrations as files (after 1364, with check queries) but don't apply them, and don't push or deploy until Rizwan says go. The relayed note's own "Yes" had no verifiable message-chain link back to its question, so per the notification's own validation rules it couldn't be treated as authorization on its own — asked Rizwan directly in this session, he said "go ahead" to this exact scope (build/test/commit, migrations written-not-applied). He then separately said "go ahead" again to applying this round's migrations. **All 6 items plus the QA seed are done, committed on `main`, and all 4 migrations (1365-1368, see item 7's note on 1368) are now applied to production and real-call verified. Nothing has been pushed to the remote or deployed.**

## Status key
done / partial / deferred (with reason) / no-op (reason documented)

## Item 1/2 — QA fleet visibility gaps

| Status | Commit | Files | Migration |
| --- | --- | --- | --- |
| done, applied | `2d348a1b` | — | `1365_retest6_1_2_qa_allowlist_visibility_and_second_fleet.sql` |

1: `fleet_hidden_from_public` (1361, true-latest) only exempted a fleet's owner/staff/vehicle-members/platform-admins — a QA rider account (qatestrider/qatestrider2) has none of those roles, so it saw no QA bus either, same as a real stranger. Added an exemption for any `portal_user` listed in `qa_otp_allowlist` (1212's real list of QA test accounts across every role, riders included).

2: confirmed live that "QA Lahore-Multan Express" (`9bfa65e1-...`) was never flagged `is_test` by 1361 — it still showed to signed-out visitors with a live Book button. Flagged it, plus "QA Standalone Machinery Fleet" (`6443702f-...`, 0 routes, not reachable via any transport search surface today but QA-named) per the note's own "any other QA-named fleet." Neither fleet deleted.

Applied and real-call verified: `qatestrider`, using their real `auth_user_id` (not their `portal_users.id` — a mixup that first made the test look like it failed), now sees both QA fleets (`fleet_hidden_from_public` returns `false` for both); a generic non-allowlisted authenticated rider still sees both as hidden (`true`). Duplicate-overload check: 0 rows.

## Item 3 — status word split (My bookings vs. floating pill)

| Status | Commit | Files | Migration |
| --- | --- | --- | --- |
| done | `28936b9a` | `status.ts`, `trips/page.tsx`, `FloatingBookingsHub.tsx` | — |

Root cause: My bookings derives `tripStatusCode` from `status`/`seat_accepted_at`/`boarded_at`/`dropped_off_at` together; the floating pill derived its own label from `boarded_at`/`seat_accepted_at` only, with a single special case for `reserved_unpaid` — any booking that's `status='confirmed'` but never got its own `seat_accepted_at` (true of every `pay_at_boarding` booking, confirmed immediately by `place_ride_booking`) fell through to the generic "payment pending" wording. Confirmed against the real reported booking (`7719f4c8-...`, rider 1's Jan 21/2027 booking): `status='confirmed'`, `seat_accepted_at=null`, `boarded_at=null` — exactly the failure case. Extracted one shared `rideBookingStatusCode()` in `status.ts`; both screens now call it.

## Item 4 — roster must match 1362's co-driver gate

| Status | Commit | Files | Migration |
| --- | --- | --- | --- |
| done, applied | `97878a05` | `fleet/roster/page.tsx` | `1366_retest6_4_roster_co_driver_unavailable_chip.sql` |

`fleet_route_roster` already computed `route_day_has_rest_violation` for the co-driver as half of its own `rest_violation` OR — just never exposed that half on its own, so the roster only ever showed a generic, unattributed "rest violation" badge, never the dedicated red "دوسرا ڈرائیور چاہیے" chip the note asked for. Exposed it as `co_driver_rest_violation` (no new RPC call — it's the same sub-expression the function already ran); the roster's needs-second-driver chip now also fires when the resolved co-driver is `'default'` and that flag is true. Applied and real-call verified: `co_driver_rest_violation` reads `true` for QA-BUS-02 and QA-COA-03 on Dec 30/31 right now, matching the bug report exactly. Duplicate-overload check: 0 rows.

## Item 5 — counter lists trips on days they don't run

| Status | Commit | Files |
| --- | --- | --- |
| done | `aebe4d10` | `fleet/bookings/page.tsx`, `errors.ts` |

The counter's route list (`filteredRoutes`) never checked `days_of_week` against the chosen travel date at all. Confirmed live: QA-COA-03's `days_of_week = [0,2,4,6]` (Sun/Tue/Thu/Sat) and Dec 30, 2026 is a Wednesday (`dow=3`) — exactly the reported "shows on a day it doesn't run" case. Added `days_of_week` to the route query and filtered the list by it (same `getDay()` convention `buses/page.tsx` already uses). Separately: the raw `RAISE EXCEPTION 'This route does not run on that day.'` text (878 and every booking RPC since) was never in `friendlyError()`'s translation table at all — added both that and its return-leg counterpart, so this is now fixed everywhere this error can fire, not just the counter.

## Item 6 — counter fare carries over when switching trip

| Status | Commit | Files |
| --- | --- | --- |
| done | `aebe4d10` | `fleet/bookings/page.tsx` |

Root cause found precisely: the `[routeId]`-keyed effect that resets `boardStopId`/`alightStopId`/`fareOverrideReason` on every route switch already reset `lastAutoFareRef.current` to `null` too — but never cleared the typed `amount` itself. The auto-fare effect's own guard (`amount !== '' && amount !== lastAutoFareRef.current`) then read the mismatch between the old route's leftover fare and the freshly-nulled ref as "staff typed their own number," so it silently stopped auto-filling — which is also exactly why it then demanded a fare-override reason. Added `setAmount('')` to that same reset effect.

## Item 7 — QA seed: a free, rested co-driver for Dec 30/31

| Status | Commit | Migration |
| --- | --- | --- |
| done, applied (QA data only) | `2523bdef`, `4a7624c8` | `1367_retest6_7_qa_seed_free_co_driver.sql`, `1368_retest6_7b_qa_seed_second_driver_for_dec31.sql` |

Confirmed live: all 5 existing QA drivers are already committed elsewhere on Dec 30/31 — QA-BUS-01 resolves no co-driver at all, and QA-BUS-02/QA-COA-03's own "default" co-drivers both now fail 1362's rest-gap check (each is already driving a different QA bus that day). No existing driver is genuinely free. Added one new QA-only driver ("QA Driver Rawalpindi Three," no login of its own — `auth_user_id` left null, since this fixture only needs to exist for roster/duty-gate purposes) and day-specifically assigned them as QA-BUS-01's co-driver for Dec 30 and Dec 31, via a direct `route_day_assignments` insert (the same row `set_route_day_co_driver` itself writes to — that RPC needs a real session's JWT claims that don't exist inside a plain migration run, same reason 1358 seeded a fare row directly). Touches no real fleet, no real driver.

**Real bug found applying 1367, fixed in 1368**: QA-BUS-01's own `route_duration_min` is 1440 (a deliberate ~48h "monster route" in the QA fixture, confirmed via `route_busy_window`) — assigning the *same* co-driver on both Dec 30 and Dec 31 made those two occurrences of their own duty overlap each other with no 10h rest between them (`route_day_has_rest_violation` for Dec 30 came back `true`, with Dec 31's own assignment as the conflicting "other duty"). 1368 adds a second QA-only driver ("QA Driver Rawalpindi Four") for Dec 31 specifically, so each date gets its own dedicated co-driver. Real-call verified after 1368: `route_day_has_rest_violation` is `false` for both dates against their respective new driver, and `effective_route_co_driver` for QA-BUS-01 on Dec 30 now resolves `via: 'roster_override'` (not `'default'`) — meaning 1362's busy-check never even applies to an explicit override.

## Verification done this phase

- `npx tsc --noEmit -p .` clean after every item.
- `npm run build` clean after the full round.
- `node scripts/check-urdu-wording.mjs` clean (0 flags).
- Every fact behind items 1-6 (allowlist rows, both QA fleets' `is_test` state, the exact Jan 21/2027 booking row, QA-BUS-02/QA-COA-03's live `rest_violation`, QA-COA-03's `days_of_week` vs. Dec 30's weekday, all 5 QA drivers' existing commitments) was confirmed against real production data via read-only or `--yes` real-call queries before being treated as the root cause.
- Rizwan said "go ahead" a second time to apply this round's migrations. All 4 (1365-1368) are now live, each real-call verified and duplicate-overload-checked (0 rows) immediately after applying. 1367's own real-call check is what caught the Dec 30/31 self-overlap bug fixed by 1368 — found and fixed before reporting this item done, not after. No real fleet or real driver touched — only the two new QA-only driver records this item itself created.

## Migrations applied this round

- `1365_retest6_1_2_qa_allowlist_visibility_and_second_fleet.sql`
- `1366_retest6_4_roster_co_driver_unavailable_chip.sql`
- `1367_retest6_7_qa_seed_free_co_driver.sql` (QA-only seed, not a product fix)
- `1368_retest6_7b_qa_seed_second_driver_for_dec31.sql` (QA-only, fixes a bug 1367's own real-call check surfaced)

## Not pushed / not deployed

Per this round's own scope — everything above is committed on `main` locally only.
