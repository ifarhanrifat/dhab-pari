# Overnight report — Dec 28/29

Per the standing order (`docs/overnight-order-dec28.md`): **no migration was applied, nothing was pushed.** Everything below is committed locally on `main` only. Full commit messages have the real detail — this is the index.

## How to apply in the morning

1. Review each commit below (in order — `git log --oneline` from the bottom of this list up).
2. Apply the migrations **in the exact numeric order** listed under "Migrations," via your normal `supabase db push` / migration-apply flow.
3. Push to remote once you're satisfied.

---

## Part G — items G1–G10

All done. Commits `75931163`, `fb5f3af7`, `e6430594`. Covers: terminal-staff visibility fix, P&L labeling, zero-amount claims + badge count, fleet-manager chrome/link leaks, signed-in Book redirect losing its `next` param, real sales-cutoff window, help-number edit flow, a bus-type mislabel, donations wording, one data fix. No items skipped. See those three commits for full detail.

**Caught and fixed mid-session:** `387329b3` — migration 1304 (G6) had been built on a *stale* copy of `place_ride_booking` (from 1283), which would have silently reverted two other features from this same session (the A1 pay-at-boarding hold, and B6's ladies-seat warning) the moment it was applied. Rebuilt from the true-latest body (1299) with only the G6 change layered on. This is exactly the kind of mistake the "grep every redefinition, take the highest migration number" discipline exists to catch — worth remembering why that check matters.

## Part H — items H1–H9

All done. One item each, one commit each:

| Item | Commit | Status |
|---|---|---|
| H1 — `reserved_unpaid` visibility everywhere | `b01b6b5d` | done |
| H2 — ticket lookup by own mobile | `2d0c4dec` | done |
| H3 — confirm sheet before money/approval actions | `4de2bf37` | done |
| H4 — lock down driver roster/profile | `927b4694` | done |
| H5 — Start gate, per-direction roster, Urdu toasts, 3 unforced defaults | `c16d1478` | done, one judgment call (below) |
| H6 — admin cash figure matches fleet owner's own number | `16a58c1e` | done |
| H7 — booking panel dead-end Book, lost date, ticket gaps | `a5701b49` | done, two items deferred (below) |
| H8 — manual barcode entry, handover receipts, stop desk, stop-count bug | `ee5d441f` | done, two items deferred (below) |
| H9 — translate doc-type/direction labels, label bare date boxes | `ba1c201c` | done, two items not found (below) |

### Flagged from Part H — needs your eyes, not mine

- **H5**: the pre-trip checklist's 5 items are a 2-state toggle (checked / not-yet-checked, never silently "pass"), not a true 3-state pass/fail — would need a schema change to the inspection table's plain booleans. Left as the safer reading; tell me if you actually meant a real Fail button.
- **H7**: "driver's name missing from header" — only the vehicle owner/company name shows today; showing the actual driver would need a new RLS-safe RPC (raw joins against `portal_users` return null for anyone but that user). Didn't want to unilaterally decide how much driver info a not-yet-booked rider should see. Also: the reported "31 left vs 32 free" seats-left mismatch — both screens already call the same canonical `route_seats_available` RPC; couldn't reproduce a duplicate computation by reading code alone. Needs your own repro steps.
- **H8**: "chalan offers only QA-COA-03" — the route picker is already correctly scoped by a real `route_stops` query; most likely this is just a QA-fixture-data fact (one route happens to stop there), not a bug. Couldn't fully rule it out without a live account. Also deferred: an optional CNIC field on counter-staff bookings — would mean hand-editing `record_manual_booking`/`record_manual_return_booking` (100+ line functions, real commission/seat-lock logic) with no way to test live tonight. Needs a daytime pass.
- **H9**: "driver names not phone numbers" and "a dismissed banner should stay dismissed" — couldn't find either screen within the transport-admin scope searched (vehicles, trip-history, payments-payouts, terminal-schedule, chalan). Every driver identifier I found already shows a name, and no dismiss-and-persist pattern exists anywhere in that scope at all. Possibly a different, unrelated admin module — point me at the exact screen.

## Part I — removal list

Done. Commit `7a1e09ca`. Amenities moved off routes onto the bus itself (real schema change, migration 1305 — see below); the other 5 items in the list were already satisfied by earlier sessions' work, confirmed by reading the code rather than guessing (wedding/hourly/night/electric/luxury toggles, generic portal menu for drivers, seat-preference dropdown, fleet-owner `/portal/my-vehicle` pages).

**Found and fixed along the way (not on the checklist, but a real bug):** `route_fare_quote`'s `stop_pair` fare mode had no fallback for a plain "sell the whole route" counter ticket with no stops picked — confirmed live-reproducible on `PK_ROUTE_PESHAWAR_KHI`. Fixed with the same fallback the `terminal_zone` branch already has. The `L2` security test will keep failing against the live DB until this migration is applied tomorrow — expected, not a new regression.

**Flagged:**
- "Remove the whole-vehicle total fare column" — couldn't find a removable instance; the only candidates feed real, live fare computation for both `fixed` and `flex` fare modes. Point me at the exact screen.
- Two of the seven old route-level amenity values (`meal`, `tv`, `water`) have no equivalent in the bus's own newer feature checklist and were deliberately **not** force-mapped — low-stakes, display-only, an owner can just re-tick the closest equivalent.
- Non-fleet owners still have no UI at all to edit the new vehicle-level amenity fields (only the fleet-side Bus Management screen has this editor) — a pre-existing gap from an earlier session's migration (1206), not something tonight's fleet-scoped work was asked to fix.

## Part J — new features

All 8 sub-items done — 2 were genuinely new builds, 2 turned out to already exist end-to-end from an earlier session, 4 were new additions on top of existing infrastructure.

| Item | Commit | Status |
|---|---|---|
| Bus class/sleeper/luggage badges in search results | `c577bec0` | built |
| Driver passenger manifest (checkable, printable) | `c577bec0` | built |
| Maintenance-due joins the existing doc-expiry alert | `d1ef4727` | built |
| Off-route + overspeed owner alerts, ETA on proximity alert | `4c097766` | built |
| Real seat-occupancy report | `ed8f7d60` | built |
| Rider refund-status lookup | `ed8f7d60` | **already shipped** (F2, Dec 27) — confirmed, nothing added |
| Operator cancel/delay → auto-refund or move-to-next-departure | — | **already shipped** (migration 1186, Dec 24 review) — found while checking this item, nothing added |
| Post-trip rating | — | **already shipped** (migration 1186, Dec 24 review) — same discovery |
| SMS/WhatsApp ticket + reminder, behind a provider setting, no real sends | `c4ef7ff4` | built |

**On the SMS/WhatsApp item specifically** — no SMS/WhatsApp Business API account exists anywhere in this project, and "no real sends" was explicit in your own order text, so this is a real, durable log of what *would* be sent (`notification_dispatch_log`), gated by an unseeded `sms_whatsapp_notifications_enabled` site_setting that defaults off. No code path anywhere makes an outbound network call, with the setting on or off — that's intentional, not a half-finished stub. Once you have a real provider account, a worker that reads `queued` rows from that table and actually calls the API is the next step; not attempted tonight since there's nothing real to test it against.

**Near-miss caught mid-build:** while writing the SMS/WhatsApp migration, I almost rebuilt `place_ride_booking` from a stale, earlier-session copy of its body (missing two params added since) — caught by re-running the "grep every redefinition, take the highest migration number" check before writing anything, the same habit that caught the G6 regression above. This is the second time tonight that exact check mattered; flagging only because it's worth remembering *why* it's a standing habit, not a one-off.

**Occupancy report note:** `fleet/reports/page.tsx` had an explicit prior comment saying occupancy was skipped because "no real fleet-wide aggregate exists." It does now — reuses the same booked-seat counting `route_seats_available` already established, nothing invented.

---

## Migration files — apply in this exact order

```
1288_a1_place_ride_booking_reserved_unpaid.sql
1289_a1_book_standalone_return_seat_reserved_unpaid.sql
1290_a1_mark_fare_collected_confirms_booking.sql
1291_a1_unpaid_hold_release_sweep.sql
1294_a5_geocode_rate_limit.sql
1295_a2_unguessable_ticket_no.sql
1296_a2_revoke_ticket_lookup_grants.sql
1297_b1_block_sales_on_completed_run.sql
1298_b6_ladies_seats.sql
1299_b6_ladies_seats_warn_not_block.sql
1300_c3_ghost_delay_wording_and_call_driver.sql
1301_c4_late_start_reason_and_owner_notify.sql
1302_g1_terminal_staff_see_app_bookings.sql
1303_g3_zero_amount_claims_and_badge_count.sql
1304_g6_sales_cutoff_window.sql
1305_h1_reserved_unpaid_visibility.sql   -- large: H1/H2/H4/H8/Part I content, incl. the route_fare_quote fix
1306_j5_maintenance_due_alerts.sql
1307_j3_offroute_and_overspeed_alerts.sql
1308_j6_occupancy_report.sql
1309_j1_sms_whatsapp_dispatch_log.sql
```

(1288–1304 predate this report's own session segment but are still unapplied from earlier tonight — included here so the full apply order is in one place. If any of these are already applied, skip them and start from the first one that isn't.)

## Local commits, in order

```
9b1b2052  Dec 27 deep retest Part A
b14b0bf3  Restore 1159's anon-execute revoke on 4 functions
64162711  Dec 27 fix order Part 5
e62307bc  Dec 27 fix order Part 4 features
9501ed68  Dec 27 fix order batch 4
062c09aa  Part B: booking flow fixes
2d25fa0a  Part C: role access and owner pages
95d7fb19  Part D: add-new-bus form overhaul (partial)
8e2c29f0  Part D addendum
3920a3b1  Part E (partial)
0d4cd30b  Part F (partial)
75931163  Part G (G1-G4)
fb5f3af7  Part G (G5-G6)
e6430594  Part G (G7-G10)
387329b3  Fix regression in migration 1304
b01b6b5d  Part H (H1)
2d0c4dec  Part H (H2)
4de2bf37  Part H (H3)
927b4694  Part H (H4)
c16d1478  Part H (H5)
16a58c1e  Part H (H6)
a5701b49  Part H (H7)
ee5d441f  Part H (H8)
ba1c201c  Part H (H9)
7a1e09ca  Part I
c577bec0  Part J (1/8)
d1ef4727  Part J (2/8)
4c097766  Part J (3/8)
ed8f7d60  Part J (4/8)
c4ef7ff4  Part J (5/8, final)
```

## Tests written but not yet run

None. All verification tonight ran against existing `tests/roles/*.spec.ts` files via scoped `--grep` slices — no new spec files were added this session. Every slice that exists for an area I touched was run and is reported in its own commit message; a few newer areas (proximity/GPS alerts, fleet reports) have no existing test coverage at all — noted in the relevant commits as a real coverage gap, not something I tried to paper over.

## Other loose ends, carried from earlier in the night (not re-touched this segment)

1. A stale QA fixture row in `vehicle_registration_requests` (`dc11405e-a10c-48d9-b2f8-9c85c171f5d2`) is blocked from deletion — needs your attention, left untouched per the no-test-data-deletion-without-verification caution.
2. A duplicate `fleet_staff` membership row for "QA Lahore Accountant" in "QA Peshawar-Karachi Coaches" — not removed.
3. A leftover "TEST Fleet Claude" fleet still exists — listed only, not deleted, per your standing instruction not to delete test data without confirming first.

Everything above is local-only. `npx tsc --noEmit` and `npm run build` were run clean after every part. Good morning.
