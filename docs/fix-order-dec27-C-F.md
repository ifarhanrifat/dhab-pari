# Fix order, Dec 27 — Parts C-F (recovered after context compaction)

Relayed back via another session on 2026-12-27 after this session's context was
compacted and lost the original text of Parts C-F. Saved here so it survives
the next compaction too.

## Next, in this order

1. **Ladies seats (1298): change to warn, not block.** Rizwan's earlier rule
   for gender seating was "warn, don't block" — the booking should go through
   with a clear Urdu warning to the rider/staff and a notice to staff, not a
   hard rejection. Also build the owner screen to mark ladies seat numbers per
   bus (in the bus edit page) and show those seats marked on the seat map
   (rider and counter). Cover `reschedule_manual_booking` too, or say why not.
2. **B5 floating button**: live test at phone width saw a large dark card
   (~150×100 px, bottom-left, "انتظار" for a confirmed booking, behind the
   route-detail overlay). Check at 390px width signed in as `qatestrider` with
   an upcoming booking and fix what's actually seen; screenshot before and
   after.
3. Report plainly which of Parts A and B are applied to the database AND
   pushed/deployed, by commit.
4. Then B7, then B3 (as decided earlier), then C, D, E, F below.

Same rules as before: build, role test per each item's Verify line, report
done/skipped per item, stop for Rizwan's go before each migration or push.

## Part C: role access and owner pages

**C1. Owner lands in single-vehicle pages that are broken or mixed**
- `/portal/my-vehicle/vehicle` and `/register` render blank with console
  errors. `/portal/my-vehicle` home shows "QA Driver Coaster Three · Bus ·
  QA-922-TEST" as the owner's vehicle. `/portal/my-vehicle/routes` drops the
  fleet sidebar, lists another fleet's Multan→Lahore route, and once built a
  walk-up link mixing QA-BUS-03's id with that route.
- Expected: fleet owners and staff redirected from `/portal/my-vehicle/*` to
  `/portal/fleet/*`; every list there filters by the caller's fleet; fix the
  blank page.

**C2. Other fleet still visible to the QA fleet owner (L18)**
- Offers page lists QA-922-TEST Multan→Lahore; floating card shows it.
- Expected: scope by `fleet_id`. Column "پوری گاڑی کا کل کرایہ" shows the
  per-seat price: show the real full-vehicle price or drop the column.

**C3. Owner overview noise**
- "3 روٹس لیٹ" and "GPS اندازہ 6 گھنٹے لیٹ" for trips that never started;
  English "No driver activity within 6.0 hours…"; badges dispatch 29, payment
  approvals 30, sidebar total 61 are stale.
- Expected: a trip that never started shows "شروع نہیں ہوا" (with a
  call-driver button), not a GPS delay; Urdu text; badges count only open
  items.

**C4. Staff and driver**
- Bus page block message is English "You do not manage this vehicle." → Urdu.
- Staff counter: mobile is optional, so the rider can never look the ticket
  up. Make mobile required at the counter (or print ticket + name lookup).
- Driver menu is the generic portal menu (donations, community, marketplace,
  classifieds). Give drivers a short menu: my duty, trips, cash, salary,
  profile.
- Driver "سفر شروع کریں" shows for a trip 5 hours late with no prompt (L22):
  ask for a delay reason and notify the owner.

## Part D: add-new-bus form

- Where: `/portal/fleet/vehicles` "بس شامل کریں", `/portal/my-vehicle/register`
  (lines ~274-287 and ~425-445), bus page amenities.
- Wrong: for bus and coaster the form offers wedding booking (شادی کی بکنگ,
  placeholder "سجی ہوئی گاڑی"), hourly, errand delivery, out-of-city, night
  booking, luxury import (Audi, BMW) and electric. Registration number
  optional. No seat layout, documents, permit or expiry dates. Main-driver
  list includes drivers already on other buses; hint "pehle driver shamil
  karein" shows when drivers exist. Amenities set on the bus and again per
  route, and they disagree (QA-BUS-01 AC/sleeper vs its route none).
- Expected:
  1. those service boxes only for car/van rental kinds, never bus/coaster.
  2. Required: registration number (unique per fleet), bus type, model and
     year, seat layout (2+2, 2+1, sleeper berths, seat count).
  3. Documents with expiry: route permit, fitness, insurance, tracker id;
     owner reminder 15 days before expiry.
  4. Amenities only on the bus; routes read them from the bus.
  5. Main-driver list shows only free drivers; hint only when there are none.
- Verify: adding a QA bus without registration number refused; bus form shows
  no wedding/hourly/luxury boxes; route shows bus amenities.

## Part E: layout and fonts (one type scale)

- Phone: select boxes (route, seat preference) use a much bigger font than the
  14px labels and clip ("وئی ترجیح نہیں"). Date shows US 12/29/2026.
- Desktop Urdu: side menu sits on the LEFT; should be on the right in RTL.
  Empty green header band and empty band above headings (5.7 still there).
  Staff departures table: "فروخت / سوار کریں" button cut off at table edge.
  Mobile and desktop menus list different items.
- Expected: one scale across all pages: body 15px, labels 13px, inputs and
  selects 15px with 44px height, headings 20/17px, buttons 15px. Dates as
  29/12/2026 (English digits fine). RTL side menu on the right. Remove empty
  bands. Tables scroll inside their card on small widths. Same menu items on
  phone and desktop.

## Part F: wording left over

- Login heading for riders and fleet still "عطیہ دہندہ و صارف پورٹل" (L14).
- Terminal heading "Peshawar · GT Road Terminal" and stop names in English;
  fleet and driver names English (needs Urdu display name fields).
- Owner overview English sentence (C3), bus page block message (C4).
