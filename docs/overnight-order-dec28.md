# Overnight order, Dec 28 (relayed from Rizwan's main Claude Duet chat)

Relayed via cross-session message at 2026-12-27T20:05:44Z, citing Rizwan's own
words from 2026-12-27T20:04:42Z: "Ok I am going to sleep and must follow t
work of Claude code and when it complete the work send the next remaining
work all, and don't ask or tell it to push or migrate I will do this in the
morning so keep working all night and guide it accordingly no stoppage
whatsoever I need full complete work in the morning."

Saved here per the relay's own instruction, so it survives any future
context compaction.

## Rules for tonight

- Do NOT apply any migration and do NOT git push. Write each migration as a
  numbered file, drop old signatures inside it, keep the 1286 grant rule
  (REVOKE from PUBLIC, anon after DROP+CREATE). Commit locally after each
  part (no push) so nothing is lost.
- Don't stop to ask. Where a choice is needed, take the safer option that
  matches the order, note it in the morning report, and keep going. If the
  database is still unreachable, skip live checks, write the tests anyway
  and mark them "not run".
- Run `npx tsc --noEmit` and the build after each part. Helpers local files
  only.
- Morning report: per item done / skipped (why), list of migration files in
  apply order, local commits, tests written and not yet run.

## Order of work

1. Finish part B: ladies seats warn-only (1299, owner screen, seat-map
   marks — already built), B5 floating pill (check in code at 390px; the
   live test saw a large dark card bottom-left saying "انتظار" for a
   confirmed booking, and it stays "waiting" after the rider cancels until
   reload), B7 My bookings, then B3 as decided.
2. Parts C, D, E, F from `docs/fix-order-dec27-C-F.md`.
3. Part G:
   - **G1** Terminal staff can't see riders' app bookings (L5): the board
     counts the app booking, but the staff booking list for that trip and a
     search by the rider's phone show nothing. Staff must see every booking
     boarding at their counter, marked online or counter, with ticket,
     seats, payment status; mark boarded/paid; cancel with reason, refund by
     rules, rider notified.
   - **G2** Accountant money pages disagree: P&L income ₨0, expenses ₨0,
     "trip contribution" ₨-4,620; terminals ₨59,900, drivers ₨7,000;
     QA-BUS-03 wallet ₨995,450; verified deposits show "verified by: —";
     ₨40,000 Peshawar staff deposits from Dec 25 unconfirmed. One money
     source: income = counter cash + driver cash + approved transfers on
     collection day; P&L = income − expenses with breakdown; wallets from
     the same entries; every verified deposit stores who and when. Verify:
     one ₨3,500 counter seat raises income, terminal cash and the bus row by
     ₨3,500 only; cancel reverses.
   - **G3** Transfer claims with ₨0 can be approved; "30 new" badge counts
     approved claims. Claim carries the booking fare; refuse approve when 0
     or different from due without a reason; badge counts pending only.
   - **G4** Fleet manager: "Routes" and "Post a new route" open
     /portal/my-vehicle/routes with the village menu and marketplace flow;
     "Owner tools" links to pages he can't open; "Today's takings" stuck on
     "…". Routes under /portal/fleet/routes with the fleet sidebar, one
     approval flow, hide links a role can't open, show takings or ₨0.
   - **G5** Signed-in rider's Book on /transport lands on the dashboard;
     next is ignored. Go straight to the seat panel with date filled;
     same-site paths only in next.
   - **G6** Sales cutoff: counter sells until 6h late; riders can book 9min
     before departure. Owner setting, default 30min after departure for a
     not-started trip; rider app closes 15min before departure unless
     boarding at a later stop.
   - **G7** Ticket shows the site number 0333-5008575 though the fleet has a
     main help number. Show the fleet's main number; site number only as
     fallback; unverified numbers only after owner confirms by code.
   - **G8** Registration scans (L25) broken for village 1 admin; card calls
     a 32-seat bus "وین". Signed URLs for that village's admins only,
     preview + enlarge, kind label matches.
   - **G9** Donations tile says "خالص منافع"; use "باقی فنڈ"; pledges as
     amount plus count.
   - **G10** "QA Lahore Accountant" sits in Peshawar-Karachi fleet; company
     profile label "bookings" English; QA-BUS-02 driver has no home
     terminal.
4. Part H:
   - **H1** Unpaid holds (reserved_unpaid) are invisible: FloatingBookingsHub
     (~326), RouteDetailPanel (~260), trips page, buses page (~291),
     my-vehicle routes still filter ['announced','confirmed']. Include
     reserved_unpaid everywhere: rider ticket "awaiting payment, held until
     <time>" with Cancel; seat taken and seats-left drops; staff and chalan
     show "held, unpaid, expires <time>"; cancel says nothing is due back.
   - **H2** Lookup by mobile misses the rider's own bookings:
     place_ride_booking stores passenger_mobile only for others. Store the
     profile mobile for own bookings (backfill), or match the booking user's
     phone too; Urdu "not found".
   - **H3** No confirm step on Approve/Reject, cash confirmations, driver
     advance, driver/role/counter dropdowns that act at once (vehicles,
     staff, roster, maintenance, expenses, dispatch). Confirm sheet naming
     person/booking/bus, amount and result, Cancel as default; "approved by
     / at" line; dropdowns need Save.
   - **H4** Terminal staff can open the driver list and another terminal's
     driver profile with Edit. Owner/manager read all, driver self only,
     staff/accountant no access; hide Edit when you can't save; proper
     no-access page.
   - **H5** Driver home offers Start for the 2PM trip 9h later while Trip
     tab says not made and Ride now has Start enabled; 0 vs 1 rider; English
     status. One shared trip state, Urdu text, walk-in form with mobile,
     seat picker, drop-off; vehicle check pass/fail per item, fuel starts
     empty; incident type no default.
   - **H6** Money figures differ across reports/overview/cash (gross
     ₨4,500, costs ₨0, contribution ₨-2,780; profit ₨1,000; drivers ₨8,000
     vs ₨0/₨1,000). One calculation per figure on every page, labels give
     period and scope.
   - **H7** Booking panel: "Full route" default gives ₨0 total with Book
     enabled; date not carried; "31 left" vs 32 free; driver name in
     header; shop wording "pay seller when order arrives"; ticket lacks
     company, help number, bus number, boarding and drop-off terminal. Book
     disabled until a valid stop pair with fare; one seats-left; company
     name; bus wording; full ticket; countdown days+hours; "+1 دن".
   - **H8** QR fallback has no code box; hand-over amount unlabelled, no
     note/receipt; chalan offers only QA-COA-03, says route doesn't pass
     Peshawar, "0/4 stops" with 3 listed; terminal schedule lists all
     terminals. Fix each; optional CNIC on counter booking.
   - **H9** Admin: raw document keys (fitness_certificate etc.) → Urdu
     names; alerts need date+time; driver names not phone; trip history
     English "outbound"/"Coaster", unlabelled date boxes; banner dismiss
     remembered. Leftover "TEST Fleet Claude" fleet: list it in the report
     only, don't delete.
5. New features (after G and H): SMS/WhatsApp ticket and reminder (build
   behind a provider setting, no real sends); operator cancels/delays a trip
   → automatic full refund or next-bus offer with rider notice; ETA at the
   rider's stop and owner alerts for late start, off-route, overspeed, GPS
   offline; bus class label, seat layout and sleeper berths per bus,
   luggage allowance in results; document expiry and maintenance-due
   reminders; occupancy % reports and rider refund-status lookup; rating
   after trip; driver passenger manifest to check off and print. Remove
   extras: wedding/hourly/errand/night/luxury/electric options on bus forms,
   generic portal menu for drivers, amenities on routes, seat preference
   dropdown, "پوری گاڑی کا کل کرایہ" column, /portal/my-vehicle pages for
   fleet owners. JazzCash stays his.

A full design order (11 stages: design system, rider, staff, driver, owner,
accountant, admin, tickets) is ready on the other side and will come in the
morning; don't start a redesign tonight beyond what parts E and the items
above ask.
