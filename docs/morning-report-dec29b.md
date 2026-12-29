# Morning report — Dec 29 retest fix run (second pass)

Working against a relayed "Dec 29 retest" note (cross-session, not saved as its own doc in this repo — it re-tested the first `docs/fix-order-dec29.md`/`morning-report-dec29.md` pass and found new issues, numbered 1-5 independently of that doc's A/B/C/D/E/F parts). Rizwan's own instruction before this phase, given directly in reply to a clarifying question: build, test and commit only — no push, no migration applied to production, no deploy until he says go. All of items 1 through 4.3 below are done and committed on `main`, locally. **Nothing in this phase has been pushed or applied to production.**

Item 5 (B1 rider dashboard trip card, B24 onboarding checklist, Part C availability board/warning tiers, Part D R-1–R-9/seat-map consolidation, Part E design order) was explicitly deferred — the retest note itself scoped it out as its own session, and no work was attempted on it here.

## Status key
done / partial / deferred (with reason) / no-op (reason documented)

## Item 1 — day-specific co-driver, roster safety, driver gate

| Sub-item | Status | Commit | Files | Migration |
| --- | --- | --- | --- | --- |
| 1.1/1.2 real day-specific co-driver (not a static flag) | done | `a672ee9e` | — | `1355_retest1_1_1_2_real_day_specific_co_driver.sql` |
| 1.2/1.3 roster shows unsafe rows; driver sees the gate too | done | `07d7fb1a` | `fleet/roster/page.tsx`, `drive/page.tsx` | `1356_retest1_2_roster_shows_unsafe_rows.sql` |

Migration 1356 was revisited again in item 4.1 (below) to add `origin_ur`/`destination_ur` — same file, new commit (`e56d56ef`), not amended.

## Item 2 — booking flow

| Sub-item | Status | Commit | Files | Migration |
| --- | --- | --- | --- | --- |
| 2.1 B19 help-number gate: Urdu wording, visible before the tap (not just on rejection) | done | `92e7129b` | `RouteDetailPanel.tsx`, `messages.ts` | `1357_retest2_1_help_number_gate_visible_before_tap.sql` |
| 2.2 company-profile help-number badge stale until reload | done (defensive fix; true root cause of the staleness not conclusively pinned — see commit) | `eca61cb0` | `fleet/company-profile/page.tsx` | — |
| 2.3/2.4 past-dated bookings in wrong tab; one status word per state | done | `45983493` | `trips/page.tsx`, `RouteDetailPanel.tsx`, `fleet/bookings/page.tsx`, `fleet/chalan/page.tsx` | — |
| 2.5 unpaid ticket's QR hidden until paid | **no-op — asked Rizwan directly, he chose to keep the Dec 28 design order's decision** (show QR with a payment-due warning band; hiding it made terminal lookups harder and the QR encodes no financial action) | — | — | — |
| 2.6 counter can still sell a seat on an already-departed trip | done | `f85efaef` | `fleet/bookings/page.tsx` | — |
| 2.7 ticket card shows owner name instead of company name | done | `f85efaef` | `BookingQuickViewSheet.tsx` | — |

## Item 3 — QA coaster fare inconsistency

| Status | Commit | Files | Migration |
| --- | --- | --- | --- |
| done | `1cdd8d3f` | `my-vehicle/routes/page.tsx`, `RouteStopsEditor.tsx`, `messages.ts` | `1358_retest3_qa_coaster_fare_seed_and_warning.sql` |

Root cause: QA-COA-03's route had no `route_stop_fares` row for Peshawar↔Karachi, so the real booking fare fell back to `haversine_km × fare_per_km_min/max_pkr` — and that per-km range (10/20) had been copied from a different vehicle class, giving Rs 16,617 against the intended Rs 4,200. Migration corrects the per-km range (3/6) and seeds the real stop-pair fare via a plain `INSERT` matching `set_route_stop_fare`'s own shape — not a call to that RPC, which requires an authenticated session's JWT claims that don't exist inside a plain migration run. Added a standing long-route (≥300km) fare-sanity warning to `RouteStopsEditor` so this class of bug surfaces next time without needing a live QA report.

## Item 4 — wording and localization sweep

| Sub-item | Status | Commit | Files | Migration |
| --- | --- | --- | --- | --- |
| 4.1 Urdu city names across 7 surfaces | done | `e56d56ef` | `fleet/bookings/page.tsx`, `TerminalStopPicker.tsx`, `fleet/roster/page.tsx`, `drive/page.tsx`, `fleet/drivers/page.tsx` | `1359_retest4_1_urdu_city_names.sql` (+ `1356` revisited) |
| 4.2 bus search wording, dead vehicle-filter pills | done | `f055a894` | `buses/page.tsx`, `messages.ts` | — |
| 4.3 Part F avoid/use glossary swept across transport wording | done | `d22e80c0` | `messages.ts`, `status.ts`, `check-urdu-wording.mjs` | — |

**4.1 detail** — all 7 named surfaces turned out to be 6 real fix locations (roster rows and job calendar share one file). For each, checked first whether the backend RPC actually selected `origin_ur`/`destination_ur` at all before touching any frontend:

- Staff bookings list — `fleet_search_bookings` never selected the `_ur` columns in either half of its `UNION ALL`. Fixed in 1359.
- Counter form + stop pickers — backend data existed; `route_stops`'s `fleet_counters` join never selected `city_ur`/`name_ur`. Fixed in `fleet/bookings/page.tsx` + `TerminalStopPicker.tsx`.
- Roster rows + job calendar (one file, `fleet/roster/page.tsx`) — `fleet_route_roster` (my own migration 1356, same session) had the same gap on both legs. Patched.
- Driver duty card + job calendar (`drive/page.tsx`) — `route_departure_chalan` and `my_driver_job_calendar` both had full `vehicle_routes` rows in scope already carrying the columns unused. Fixed in 1359; 3 pure-frontend spots (`first`/`j`/`currentRoute` in trip history and job calendar) just weren't using the file's own existing `cityFrom`/`cityTo` helpers.
- Driver pill (`fleet/drivers/page.tsx`, on-trip/free-at column) — `fleet_driver_roster`'s `active_route` object only carried plain columns. Fixed in 1359.

**4.3 detail** — the earlier Part F pass (`7e718deb`, first phase) built the stray-Latin/bracket-plural lint and fixed every instance it found, but never actually applied the glossary's own avoid→use word table. 144 transport-key strings still said نشست / تصدیق شدہ / ادائیگی باقی / منسوخ شدہ / یک طرفہ / دو طرفہ instead of سیٹ / کنفرم / پیسے ابھی جمع نہیں ہوئے / کینسل ہو گیا / ایک طرفہ / آنا جانا. Swept with two deliberate scope limits:
- `تصدیق شدہ` → `کنفرم` everywhere except `mb.riderVerifiedLabel`/`mb.verifiedBadge` (identity-verified, not booking-confirmed — a different concept the glossary row was never about).
- `منسوخ کریں`/`بکنگ منسوخ کریں` → `ٹکٹ کینسل کریں` only on the 5 real rider seat/ticket-cancel actions; left untouched on rental/parcel/shadi/dispatch cancel actions, which aren't a ticket. Same logic for `مسترد` → `رد کریں`, scoped to the 6 real payment-approvals keys only, not `pa.mentorRejected` (a different feature sharing the `pa.` prefix by coincidence).

`scripts/check-urdu-wording.mjs` now also fails if `یک طرفہ`/`تصدیق شدہ`/`منسوخ شدہ` reappear in a transport key, so this doesn't silently regress. `نشستوں کا اشغال` and `سفر کی شراکت` (named in the retest's own B17) don't exist anywhere in the codebase — already fine or never existed in that form. `مقامِ سواری`/`مقامِ اترائی`, `فروخت گاہ`, `منیفیسٹ`, `رابطہ برائے معاونت`, `کیش سیٹلمنٹ`, `اخراجات کا اندراج`, `معائنۂ گاڑی`, `ڈرائیور کا تبادلہ`, `دعوت نامہ ارسال کریں`, `کامیابی کے ساتھ`: same, zero hits.

## Verification done this phase

- `npx tsc --noEmit -p .` clean after every item.
- `npm run build` clean after every item.
- `npm run check:urdu-wording` clean (0 flags) after item 4.3.
- Every new migration (1355-1359) was read-only-verified against live data via `npx supabase db query --remote --read-only` (QA Peshawar-Karachi Coaches fleet) before being written, but **none have been applied** — no `db push`, no `db query --yes` that mutates anything.
- No test data created on the live system; no real SMS/WhatsApp sent.

## Migrations waiting for Rizwan's own apply pass

All read-only-verified against live data, none applied:

- `1355_retest1_1_1_2_real_day_specific_co_driver.sql`
- `1356_retest1_2_roster_shows_unsafe_rows.sql` (now carries both the item-1 and item-4.1 fixes)
- `1357_retest2_1_help_number_gate_visible_before_tap.sql`
- `1358_retest3_qa_coaster_fare_seed_and_warning.sql`
- `1359_retest4_1_urdu_city_names.sql`

## Not started

Item 5, per the retest note's own scoping and no instruction to proceed: B1 rider dashboard trip card, B24 onboarding checklist, Part C availability board/warning tiers, Part D R-1–R-9/seat-map consolidation, Part E design order.
