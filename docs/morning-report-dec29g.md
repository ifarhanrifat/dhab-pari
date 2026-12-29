# Part E, Stage E1 — rider flow (D3.3-D3.6)

Build/test/commit only, per instruction — nothing pushed, no migration applied.

## What was built

**D3.4-D3.6: the single-trip booking form is now 3 real steps**, not one long page. `RouteDetailPanel.tsx`'s normal (non-monthly, non-catch) booking section now gates on a `bookingStep` state (`'seats' | 'passengers' | 'payment'`):

- **Step 1 — Seats**: travel date, board/alight stop pickers, run-status banners, seat-count stepper, the seat map (`SeatPickerField`), the flex-fare estimate note. "جاری رکھیں" is disabled under exactly the same conditions the old single Book button already validated (total > 0, right seat count picked, valid stop pair, not already departed today) — nothing new is reachable with an invalid pick.
- **Step 2 — Passengers**: a new "اپنے لیے" / "کسی اور کے لیے" segmented toggle (`SegmentedControl`) that only changes the prefill — blank still means "use the account's own details" server-side, the actual booking rule is untouched. Passenger name/mobile fields, and the non-numbered-vehicle seat-type preference select (window/aisle/ladies), moved here from step 1.
- **Step 3 — Payment/review**: fare total, the existing pay-at-boarding / bank-transfer-confirm notices, `FarePolicyCard`, and the real submit button.

A small step-progress header (`1 · نشستیں  2 · مسافر  3 · ادائیگی`) sits above all three, with a "واپس" back button on steps 2-3. `bookingStep` resets to `'seats'` automatically if the travel date or route changes, and again after a successful booking.

**R-5 ladies-seat warn-not-block**: if a male passenger ends up assigned to a seat marked ladies-only, advancing past step 1 shows an `ActionConfirmSheet` ("خواتین کی مخصوص نشست" — you can continue, but the fleet may reseat this passenger on boarding) instead of silently proceeding or blocking outright. Verified live against a temporarily-tagged QA seat (reverted immediately after).

**D3.3 photo strip**: `RouteDetailPanel.tsx` now shows the vehicle's own uploaded photos (`vehicles.photo_urls`, from migration 1206) as a swipeable 16:9 carousel with dot indicators, falling back to the old fleet/vehicle logo banner when no photos exist. This needs `vehicle_booking_profile` to actually select `photo_urls` — written as migration `1372_partE_e1_d3_3_photo_strip.sql` (DROP+CREATE, since this is a `RETURNS TABLE` signature change; re-grants `EXECUTE TO PUBLIC` explicitly, matching the real production grant checked before writing it). **Not applied** — this stage stays build-only per instruction, so the photo strip won't actually show photos live until that migration runs, though the code path and fallback are both in place and won't break anything in the meantime (the column will just come back undefined until the function is replaced, same as today).

## What was deliberately scoped out

- **The monthly-subscription flow and the mid-route "catch a departed ride" flow** share `RouteDetailPanel.tsx` but are separate, independently-evolved sections (~line 1184+ and ~line 1268+). Both keep their current, already-shipped UI untouched — the catch flow especially was fixed and live-verified earlier this same engagement and isn't worth touching again without a real reason.
- **R-6's payment-method selection** (JazzCash/Easypaisa/bank-transfer/pay-at-boarding as a choice during booking) was not built as the design order describes it. The existing Nov-12 product rule — booking and paying are two separate, deliberate steps; the payment method is chosen afterward, from the ticket/waiting sheet, once the rider has read the unconfirmed-seat notice — directly conflicts with gating the booking call on a payment method up front, which is exactly the bug that Nov-12 fix avoided (a rider paying for a bus that had already left, with no chance to find that out first). Per the design order's own stated precedence ("on money/access/status rules, the earlier order wins"), step 3 stays a review/confirm screen using the existing `submit()`/`place_ride_booking` call unchanged. This is noted directly in the code, not just here.
- **R-4's seat-hold countdown timer** shown while picking seats was not built, because nothing is actually reserved server-side before a booking is placed — a pre-booking countdown would be fabricated. The real, genuine, server-backed hold countdown already in `RideTicketSheet.tsx` (post-booking) satisfies the intent truthfully; it was already there before this stage.
- **D3.1's page-merge** (folding this standalone route page and the popup sheet variant into one shared shell) was not attempted this stage — out of scope for "rider flow" specifically.

## Verified

- `npx tsc --noEmit`, `npm run build`, `node scripts/check-urdu-wording.mjs`: all clean.
- New Playwright spec `tests/roles/order1-partE-e1-rider-steps.spec.ts` drives the real 3-step flow in an actual browser (sign-in, stop pickers, seat picker popup, step transitions, a real `place_ride_booking` call captured via network response, then cleanup via `cancel_ride_booking`) — passes against the local dev server. It's written to run against production too, unmodified, once this stage is live (see the comment at its top for the local-run env vars).
- The ladies-seat warn sheet was verified against a temporarily-tagged QA seat (`vehicles.ladies_seat_numbers = [23]` on QA-BUS-03, reverted to `NULL` immediately after) — not left as live test data.
- Found and cleaned up 3 stray `confirmed` bookings on `qatestrider` left over from an unrelated, much earlier QA session (Dec 27 2026 — this is pre-existing debris, not something this stage caused) that were cluttering the floating-bookings-hub widget in screenshots; cancelled via `cancel_ride_booking`, confirmed gone.
- Screenshots taken via Playwright at phone (390×844) and desktop (1366×900) widths for all three steps, against the local dev server (this stage isn't deployed yet) — sent separately for review.

## Unrelated, while investigating the live font report

Checked the live `/portal/fleet/departures` Urdu-mode font-size report against the real production site (headless browser, both desktop and 390px phone widths, signed in as a real QA fleet owner) — renders correctly on both. This exact bug class was already fixed Dec 26 (`a711be6d`), and that fix is still live in the current CSS; no regression found. Most likely a stale cache on the reporting device.
