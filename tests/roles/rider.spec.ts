import { test, expect } from '@playwright/test'
import { randomUUID } from 'node:crypto'
import { signInAsQaRole } from './lib/qaSignIn'
import { expectPageLoadsCleanly } from './lib/pageChecks'
import { extractAccessToken } from './lib/supabaseSession'

test.describe('rider (qatestrider)', () => {
  test('my bookings page loads', async ({ context }) => {
    const page = await signInAsQaRole(context, 'rider')
    await expectPageLoadsCleanly(page, '/portal/marketplace/trips', 'rider__my-bookings')
  })

  // Negative check, backend-level rather than UI: rider_live_bus_location
  // (migration 1157) scopes every lookup to
  // "WHERE id = p_booking_id AND portal_user_id = current_portal_user_id()"
  // — a booking that isn't this rider's own and a booking that doesn't
  // exist produce the identical "Booking not found" error by design, so
  // a random id exercises the same ownership check a real foreign
  // booking id would, without needing a second rider account.
  // Retest fix order, item 1.1 (launch blocker): "Riders can't book
  // any QA bus online" -- RouteDetailPanel's old client-side
  // vehicle_categories read was tenant-RLS scoped and silently
  // returned nothing for an anonymous/cross-tenant browser, so
  // isSeatNumbered stayed false while place_ride_booking still
  // demanded seat numbers for vehicle_kind='van' server-side. Fixed
  // by vehicle_kind_for_booking (migration 1315). This proves the
  // booking call itself -- the actual broken step -- succeeds end to
  // end for a real QA bus, through the same REST path the UI uses.
  test('books one seat on a QA bus end to end', async ({ context }) => {
    const page = await signInAsQaRole(context, 'rider')
    const token = await extractAccessToken(context)
    expect(token, 'no access token found in cookies after sign-in').toBeTruthy()

    const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL!
    const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
    const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de' // QA-BUS-03, runs every day of week
    const travelDate = '2027-08-15' // far enough out to never collide with "today" logic or other tests' fixed dates
    const seatNumber = 22 // not used by any other test on this route

    let bookingId: string | undefined
    try {
      const response = await page.request.post(`${supabaseUrl}/rest/v1/rpc/place_ride_booking`, {
        headers: { apikey: anonKey, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        data: {
          p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: travelDate, p_seats: 1,
          p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [seatNumber],
        },
      })
      expect(response.ok(), `place_ride_booking failed: ${await response.text()}`).toBeTruthy()
      const booking = await response.json()
      expect(booking?.booking_id, JSON.stringify(booking)).toBeTruthy()
      bookingId = booking?.booking_id
    } finally {
      if (bookingId) {
        await page.request.post(`${supabaseUrl}/rest/v1/rpc/cancel_ride_booking`, {
          headers: { apikey: anonKey, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
          data: { p_booking_id: bookingId, p_reason: 'role test cleanup' },
        })
      }
    }
  })

  test('cannot read another booking\'s live location', async ({ context }) => {
    const page = await signInAsQaRole(context, 'rider')
    const token = await extractAccessToken(context)
    expect(token, 'no access token found in cookies after sign-in').toBeTruthy()

    const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL!
    const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
    const response = await page.request.post(`${supabaseUrl}/rest/v1/rpc/rider_live_bus_location`, {
      headers: { apikey: anonKey, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      data: { p_booking_id: randomUUID() },
    })
    expect(response.status(), 'expected this call to be rejected, not succeed').toBeGreaterThanOrEqual(400)
    const body = await response.text()
    expect(body).toContain('Booking not found')
  })
})
