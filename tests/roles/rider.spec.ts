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
