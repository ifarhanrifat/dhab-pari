# Round 7 progress — Dec 30

Owner-account full crawl (Rizwan, relayed Dec 29). Work order: finish Round 6 (done,
see `round6-live-check-dec29.md`), then this round, then Part E Stages E2–E10 one at a
time. Build/test/commit only — no push, no migration applied until Rizwan's go in this
chat (per his message overnight: "skip that part if you want my go ahead, keep working
on the other remainings, i will push and allow you in the morning").

**Dec 30, morning: Rizwan's go-ahead given.** Pushed to `origin` (ifarhanrifat/dhab-pari,
the repo local `main` tracks) — confirmed Vercel deploy succeeded (commit status
`success`, live site returns 200, this round's own 404/login-title fixes confirmed live
via curl). Then applied migrations 1386–1397 one at a time directly via
`supabase db query -f <file> --linked` (never `db push`), checking each one's live
function definition and making a real RPC call against QA data after every apply.
All 12 applied and verified cleanly, with one exception worth flagging: migration 1394's
first apply silently did not take effect (returned success, but the live function body
was unchanged) — the cause wasn't identified; a second identical apply landed correctly,
confirmed by re-pulling the live function definition before re-testing. No other
migration showed this behavior. Two real test bookings were placed (QA Test Rider,
route `e3a42546…`) to verify `place_ride_booking`'s ₨-formatting and
`reschedule_ride_booking`'s new Urdu text, then both cancelled immediately after to
leave no lingering test data; a commission-set call on QA Driver Coaster Three
(idempotent, 50→50) left one real `portal_notifications` row and two `fleet_audit_log`
rows as an artifact of verification — not fabricated data, just a true record of the
real (no-op) call made to confirm the fix, left as-is since there's no delete path for
either table from the app side.

## Part A: broken features — DONE (commits `7ea5b064`, `8cfbfc04`, `22b538c4`, `44a8f2e1`, `43765a13`, `4925cbb1`, `ee044c26`)

1. **Duty shift bugs** — fixed. Wrong alert → `mv.fillDutyShiftError`. Added vehicle/
   route/start/end labels, a route select, edit (`edit_duty_shift`, newly wired to a
   real Edit button + bottom sheet) and delete (`delete_duty_shift`). Roster refresh
   added. `on_duty_since`/`on_duty_shift_id` restored on `my_fleet_staff` (932 had
   silently dropped them) and now shown as "On duty since HH:MM" on the staff card.
   Migrations 1386, 1392.
2. **Schedule permission did nothing** — fixed. `my_fleet_staff_context` now computes
   a real `schedule_unlocked` flag; `/portal/my-vehicle/routes` reads it. Restored
   `set_fleet_role_permission`'s audit logging (dropped three times across 887→926→
   945→1138 — a recurring stale-base-regression pattern this engagement kept finding).
   Added a success toast. Migration 1387.
3. **Co-driver leave ignored** — fixed. `fleet_route_roster` now runs the same
   `driver_leave` lookup for the co-driver it already ran for the primary driver;
   roster UI shows the on-leave badge and conflict message for either. Migration 1388.
4. **New bus driver not shown** — fixed. `fleet_bus_detail`'s driver-name fallback and
   `fleet_driver_roster`'s missing `driver_name` field both traced to the vehicle's own
   static `portal_user_id`, previously skipped straight to the stale owner name.
   Migration 1389.
5. **Counters can't be deleted/deactivated** — fixed. New `is_active` column,
   `set_fleet_counter_active`, `delete_fleet_counter` (blocks when genuinely in use
   across all 7 referencing tables). Also fixed a live regression this engagement
   introduced in Round 6 (migration 1384 dropped `address`/`phone`/`opening_hours`
   from `my_fleet_counters` — restored). Migration 1390.
6. **Stale screens after save** — partially fixed. Driver sidebar's Salary/Trips/Cash
   links didn't switch tabs on a same-route client navigation — fixed with a
   URL-synced `useEffect`. Payroll settings and help-numbers saves were re-checked
   against current code and already update local state / call `load()` correctly —
   no reproducible bug found by reading the code; flagged for a live device-test pass
   instead of further guessing.
7. **Salary/overtime/payment/commission** — fixed. New `fleet_staff_payroll_history`
   (list + balance owed, same shape the driver already sees about themselves via
   `my_driver_payroll`), `delete_staff_overtime_entry`/`delete_staff_salary_payment`
   (undo), `record_staff_overtime` gets a `p_note` reason field. Current commission
   rate now shown as a plain read-only line, not just inside its own edit box. Fixed
   `recordPayment` missing a `load()` call (same stale-screen class as item 6).
   Migration 1391.

## Part B: driver readiness and scheduling — DONE (commits `7f739e37`, `36e78bd0`,
`a3085ab5`, `25bd0a03`, `0eac5c54`, `5bb0158f`)

8. **Readiness view** — new. `fleet_departure_readiness`/`driver_readiness_snapshot`
   (migration 1395): every departure in the next 24h, both drivers' current city
   (checked-in > last trip's destination > home terminal), rest hours left, ready/not
   ready — reusing `route_day_has_rest_violation` (1356) for the authoritative call
   rather than re-deriving the conflict math. New panel on the roster page.
9. **Replacement suggestions** — fixed. Reassign/co-driver dropdowns now sorted by
   item 8's own snapshot RPC: at the departure terminal and rested first, then rested,
   then at-terminal, then neither. "Sends the replacement his job push" was already
   true (`set_route_day_driver`/`co_driver` already notify) — confirmed by reading
   1355 directly.
10. **Rest-block message + override** — fixed. The message's HH:MM formatting
    re-wrapped `route_busy_window`'s correctly-unbounded minutes mod 24, discarding
    day-crossing info for an overnight route (confirmed live: a real QA-COA-03
    conflict showed as "27 Dec (07:00–07:00)", a nonsensical zero-length window) — now
    shows "27 Dec 07:00 to 29 Dec 07:00". No override existed on this specific block
    despite the generic `driver_rule_overrides` system (1354) already existing for the
    second-driver rule — wired in under a new `rest_gap` key; the roster page now
    offers a reason prompt instead of a dead end. Migration 1393.
11. **Second-driver rule / double-booking** — investigated, no code bug found. The
    >365 km rule is already correctly implemented; the reported BUS-03 anomaly is a
    QA test-data gap (`distance_km` NULL for that route). The "Bus One double-booked,
    not flagged" complaint is already correctly flagged at the data layer and already
    rendered as a badge on the roster page — confirmed live via a direct query.
    Deferred as a live-data fix for after the go-ahead, not a code change.
12. **No location check** — fixed. Reassign/co-driver dropdowns now show each driver's
    home terminal city and warn when it's missing or doesn't match the route's origin
    — a warning, not a hard block, since real location can legitimately differ day to
    day. No backend change.
13. **Advance second-driver warning + return-day display** — fixed. The "second
    driver needed" badge only ever showed inside the Trip tab/Start popup, after
    navigating into a specific route — Home's own trip cards showed nothing. Extracted
    the existing check into a shared function, now run for every route on Home. Also
    fixed Home's trip card always showing the route's static outbound direction/time
    even on a return-only day (reused the job-calendar panel's own per-day
    `is_return_leg` computation, already correct since Round 6 item 3).
14. **Driver notifications** — fixed. Reassignment (1355) and leave (942) already
    notified the driver — confirmed by reading both bodies directly. Salary set,
    commission set, salary payment and overtime (migration 1394) never did; all four
    now insert a `portal_notifications` row, English+Urdu. Added a Notifications entry
    to `DRIVER_MENU` (there was none) pointing at the app's one existing generic
    notification-list screen, since `PortalHeader`'s bell is suppressed on every
    `/portal/drive` route.

## Part C: text/translation fixes — DONE (items 17, 18 partially — see notes)

15. **Urdu route-direction, one shared helper everywhere** — fixed on the 3 concretely
    verifiable surfaces named. Dispatch board and the duty-shift route dropdowns
    (fleet/staff) were both passing raw English `origin`/`destination` into
    `<RouteLabel>`/plain concat instead of the `_ur` fields their own backing RPCs
    already returned — RouteLabel's own `isUrduScript` check correctly (by design)
    rendered them LTR with an English arrow, so the fix was at the call site, not in
    RouteLabel. The duty-shift dropdowns also had no `routeArrowText` helper at all —
    switched to it, matching fleet/bookings' own convention. Also found and fixed
    `reschedule_ride_booking`'s `route_booking_rescheduled` notification (migration
    1396), which had `title_ur`/`body_ur` both `NULL` — confirmed live from a real
    stored row — added Urdu using the same `سے`/`پر` grammar-encodes-direction
    pattern the function's own `ladies_seat_warning` notification already uses three
    lines below it. The rest-block message (also named under this item) was already
    fixed in item 10 this session and is deliberately Latin-script by convention.
16. **Numbers breaking inside Urdu text** — two concrete fixes, two deferred.
    `place_ride_booking` (the main booking RPC) built every fare notification with
    `'Rs '`/`'روپے '` + a bare, uncomma'd number — fixed to `₨` + `to_char(...,
    'FM999,999,999')` (migration 1396), dry-run verified live: a real seat booking now
    reads "₨3,500" in both languages. `formatPkr()` put its `-` sign after the already
    -prefixed `₨` for a negative amount (`₨-10,690`) — fixed to put the sign in front
    of the whole amount, and switched 4 render call sites that are explicitly styled
    for negative values (fleet wallet balance, per-vehicle profit, counter/vehicle
    cash-in-hand) off their own local `fmt()` onto `formatPkr()`. Also switched
    `.ltr-num`'s `unicode-bidi: embed` to `isolate-override`, reasoned through against
    MDN/W3C docs as the likely fix for the seat-ratio and duration-number reordering
    reports, but not confirmed against a live render — flagging for an actual visual
    check. Deferred, unreproducible in current code: "Jan 2027 21 کو..." (no date
    helper or `to_char` call anywhere produces that word order) and "اس مہینے کمایا:
    0Rs" (both call sites for that label already render `₨`+comma correctly).
17. **Raw audit-log keys** — fixed. `route_vehicle_swapped`, `vehicle_retired`,
    `counter_remittance_confirmed`, `manual_booking_corrected`, `payment_claim_approved`
    (plus its untranslated sibling `payment_claim_rejected`) and `help_number_updated`
    had no EN/UR entry at all, so the audit log rendered the bare action string.
    Verified each real spelling against its actual `log_fleet_action(...)` call site
    before adding. A full diff found 22 more untranslated actions, none named — left
    alone, out of scope for this item.
18. **Remaining English leftovers** — 3 of 4 fixed. "Coaster/Bus" filter label (raw
    `category_name` instead of the `_ur` field the vehicle cards two lines below it
    already use); "0h" (4 places in the driver Pay tab hardcoded a literal `'h'`
    suffix instead of the existing `dr.hoursUnit` key); English 404 (no root
    `src/app/not-found.tsx` existed, so a genuinely unmatched top-level path fell
    through past both already-fixed nested 404 pages to Next's own bare built-in one
    — added it, verified live via curl). Could not reproduce "Rs on driver pay tab" —
    every currency render in that tab already uses `₨`; no literal `"Rs"` exists
    anywhere in that file's current source.

## Part D: portal navigation fixes — DONE

19. **`/portal` redirect-on-every-visit** — fixed. The dashboard's fleet-role redirect
    ran unconditionally on every mount, so any fleet role deliberately navigating back
    to `/portal` (logo, bookmark, browser back) got bounced straight back to their
    landing page every time, with no way to ever actually see this page again after
    first sign-in. Added a one-time sessionStorage flag set by login/welcome right
    before they navigate into `/portal`; the dashboard only runs the redirect check
    when that flag is present, clearing it immediately either way. Typechecked and
    lint-clean; not click-through verified in a real browser (no browser tool this
    session).
20. **"فلیٹ لاگ ان" login label** — fixed. Fleet staff saw a separate "Fleet Login"
    heading on the exact same sign-in form every other portal user uses. Removed the
    fleet-bound title branch entirely (rider-bound and the plain default title are
    untouched) — fleet staff now always see the ordinary "سائن ان کریں". Verified live
    via curl: `/portal/login?next=/portal/fleet` now returns the plain title.

## Part E: 3 of 6 fixed, 3 not found in current code

23. **Full-reload page transitions** — fixed. fleet/drivers/page.tsx's "View Profile"
    link was a plain `<a href>`, forcing a full reload on every click. Switched to
    `next/link`. Searched the rest of /portal and the shared portal/mobility
    components for the same pattern — the only other hit is a Leaflet marker popup's
    injected HTML string, which can't use `next/link` since it isn't React-rendered.
24. **Counter-manager dropdown guardrails** — fixed. Both the new-counter and
    edit-counter "Manager" dropdowns (fleet/counters/page.tsx) listed every staff
    member with no cross-city check at all. Added the same inline warning (not a hard
    block) item 12 already added for driver assignment — `home_terminal_city` was
    already returned by `my_fleet_staff()`, just never read by this page.
26. **Bus page driver + back-link bugs** — fixed. `BusDetailView.tsx` (shared by the
    portal and admin bus pages) had a plain `<a>` back link (same class of bug as
    item 23) and showed the driver's name with no way to reach their profile, because
    `fleet_bus_detail()` never resolved a `fleet_staff_id` for the driver at all.
    Migration 1397 adds it; dry-run verified live against QA-BUS-01. The name is now
    a profile link, gated to the portal side (the admin side can't reach that route).
    Could not find a native-`confirm()` dialog anywhere in this file to fix — none
    exists in the current code.
21, 22, 25 — **not found in current code after real investigation**, not guessed at:
wrong WhatsApp help number (the fleet sidebar's "Help" link already correctly prefers
a confirmed `fleet_help_numbers` row over the site number, fixed Dec 25; found no
other WhatsApp-open button anywhere using the owner's own mobile), menu badges
counting the owner's own edits (`portal_sidebar_badges()` only counts the signed-in
user's own unread `portal_notifications`; found no notification-insert that targets
the acting user as recipient), vehicle list showing a bus not in the fleet
(`my_fleet_vehicles()` is already correctly scoped to the caller's own fleet via a
`v.fleet_id = f.id` join). These likely need a live repro to pin down.

Then the separate Part E Stages E2–E10 design order — not started.

Test data left live (no in-app delete existed until this round's A5/A7 fixes — can be
cleaned up now that `delete_fleet_counter`/`delete_staff_overtime_entry`/
`delete_staff_salary_payment` exist, once applied): QA Driver Coaster Three's salary/
overtime/payment/commission figures, the Rawalpindi Four/QA-BUS-03 Dec 30 duty shift,
counter "QA Test Counter 7" (resolved via deactivate, not delete — it's genuinely in
use), retired bus QA-TEST-07.
