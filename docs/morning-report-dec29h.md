# Two live findings relayed from today's post-Order-1 check

Both reported via another session after checking dhabpari.com live. Build/test/commit only, no push/migration, per standing instruction.

## 1. "My bookings shows کنفرم, ticket shows payment still waiting"

**Root cause confirmed, not a currently-reachable code bug.** The specific booking (qatestrider, ticket `DP-V2D9GAJQQX`, travel date 2027-01-21) had `status='confirmed'` with `seat_accepted_at` and `confirmed_at` both `NULL` — a combination the current codebase can no longer produce. Checked every function that writes `ride_bookings.status='confirmed'` (`place_ride_booking`, `accept_ride_booking_seat`, `book_standalone_return_seat`, `mark_fare_collected_at_boarding`, `move_not_run_booking_to_next_date`): every one of them sets `seat_accepted_at` in the same atomic statement. `rideBookingStatusCode` (`src/lib/status.ts`) and the trips-list pill both correctly key off `seat_accepted_at`, not raw `status`, specifically because of an earlier fix (Dec 29, documented in that file) for this exact class of bug.

This booking was created 2026-12-27, almost certainly from before `place_ride_booking`'s pay-at-boarding path changed to map to `reserved_unpaid` instead of `confirmed` directly (an old comment in `status.ts` still describes the old behavior) — i.e., stale test data from an earlier session, not something today's live flow can produce. It was one of 3 stray confirmed `qatestrider` bookings already cancelled this session (see `docs/morning-report-dec29g.md`) while clearing clutter for E1 screenshots — before realizing it was the exact booking being inspected live. Apologies if that cut an inspection short; it's gone now, but every current booking path is consistent, and a fresh reserved_unpaid booking (placed and inspected live, then cancelled) showed the list and ticket agreeing correctly.

**Found and fixed as part of the same check**: `RideTicketSheet.tsx`'s hold-countdown showed the raw English word `'expiring'` un-translated once a hold lapses (`holdCountdown()`'s sentinel return value). `fleet/payment-approvals/page.tsx`'s own copy of this same function already translates it at the display layer (`pa.statusExpiringLabel`); this sheet's two render sites were the only place still interpolating it directly. Added `mv.ticketHoldExpiringLabel` ("Expiring" / "ختم ہو رہی ہے") and a small `displayCountdown()` helper. Verified live: set a real test booking's `payment_hold_expires_at` to the past, confirmed the ticket now reads "اس سے پہلے تصدیق کریں: ختم ہو رہی ہے" instead of the English word, then cleaned up.

## 2. Floating booking button covers Log out (desktop)

**Real bug, fixed.** `FloatingBookingsHub.tsx`'s default (undragged) position used physical `right-4`/`md:right-6`, not logical `end-4`/`md:end-6`. In Urdu (RTL), the main nav sidebar is also docked to the physical right edge — so the button stayed pinned there too instead of flipping to the left with the rest of the RTL layout, landing directly on top of the sidebar's own "لاگ آؤٹ" link.

Switched to `end-4`/`md:end-6`, which respects the `dir` attribute already set on the same element. Verified with a real pending booking (to make the button appear) at desktop width (1366px), Urdu mode: before the fix, the button fully covered "لاگ آؤٹ"; after, it sits bottom-left, clear of the sidebar. Checked phone width (390px) too — no regression there (it was never the dragged/stored position being touched, only the default one).

## Verified

`tsc`, `npm run build`, `check-urdu-wording.mjs` all clean. No migration needed for either fix (pure frontend). Screenshots (before/after, desktop) sent separately.
