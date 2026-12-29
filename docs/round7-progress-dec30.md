# Round 7 progress — Dec 30

Owner-account full crawl (Rizwan, relayed Dec 29). Work order: finish Round 6 (done,
see `round6-live-check-dec29.md`), then this round, then Part E Stages E2–E10 one at a
time. Build/test/commit only — no push, no migration applied until Rizwan's go in this
chat (per his message overnight: "skip that part if you want my go ahead, keep working
on the other remainings, i will push and allow you in the morning").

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

## Remaining (not started this session)

- **Part B** (8–14): driver readiness — upcoming-trip readiness view, replacement
  suggestions sorted by proximity/rest, rest-block message fixes, second-driver rule
  (>365 km) made consistent, home-terminal location check, advance "no second driver"
  warning, driver notifications for reassignment/leave/salary/overtime/payment.
- **Part C** (15–18): Urdu route-direction (right-to-left city order everywhere),
  numbers breaking inside Urdu text (isolated spans, ₨ with comma), raw audit-log
  keys, remaining English leftovers.
- **Part D** (19–20): `/portal` redirect-on-every-visit bug, "فلیٹ لاگ ان" login label.
- **Part E** (21–26): wrong WhatsApp help number, menu badges counting own edits,
  full-reload page transitions, counter-manager dropdown guardrails, vehicle list
  cross-fleet leak, bus page driver/back-link/native-confirm bugs.
- Then the separate Part E Stages E2–E10 design order.

Test data left live (no in-app delete existed until this round's A5/A7 fixes — can be
cleaned up now that `delete_fleet_counter`/`delete_staff_overtime_entry`/
`delete_staff_salary_payment` exist, once applied): QA Driver Coaster Three's salary/
overtime/payment/commission figures, the Rawalpindi Four/QA-BUS-03 Dec 30 duty shift,
counter "QA Test Counter 7" (resolved via deactivate, not delete — it's genuinely in
use), retired bus QA-TEST-07.
