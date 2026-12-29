import { test, expect } from '@playwright/test'
import { signInAsQaRole } from './lib/qaSignIn'
import { extractAccessToken } from './lib/supabaseSession'

// Part E Stage E1, D3.4-D3.6: the single-trip booking form on
// /portal/marketplace/route/[routeId] used to be one long page --
// seats, passenger details and the fare total all inline, one Book
// button at the bottom. This drives the real new 3-step flow
// (seats -> passengers -> payment) through an actual browser, not
// just the backend RPC rider.spec.ts already covers, since the thing
// that changed this stage is the UI, not place_ride_booking itself.
test.describe('rider (qatestrider): Part E E1 3-step booking flow', () => {
  test('seats -> passengers -> payment -> real booking, then cancel', async ({ context }) => {
    const page = await signInAsQaRole(context, 'rider')
    const token = await extractAccessToken(context)
    expect(token, 'no access token found in cookies after sign-in').toBeTruthy()

    const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de' // QA-BUS-03, numbered seats, runs daily
    const travelDate = '2027-09-10' // far-future, distinct from rider.spec.ts's 2027-08-15
    const seatNumber = 23 // distinct from rider.spec.ts's seat 22

    // Local-only: this step flow isn't pushed/deployed yet (Part E E1
    // stays build-test-commit-only until screenshots are reviewed), so
    // this test must hit the local dev server, not the baseURL's
    // production host. Run with both env vars set so the qaSignIn
    // auth cookie's domain matches localhost too:
    //   NEXT_PUBLIC_SITE_URL=http://localhost:3000 LOCAL_E2E=1 npm run test:roles -- tests/roles/order1-partE-e1-rider-steps.spec.ts
    // Once this stage is live, re-run it with neither var set to
    // confirm the same flow against production, same as every other
    // spec in this directory.
    const base = process.env.LOCAL_E2E ? 'http://localhost:3000' : ''
    await page.goto(`${base}/portal/marketplace/route/${PK_ROUTE_RWP_KHI}?date=${travelDate}`, { waitUntil: 'networkidle' })

    // Step 1: seats. Header shows step 1 highlighted, no Back button yet.
    await expect(page.getByText('1 ·')).toBeVisible({ timeout: 15000 })
    await expect(page.getByRole('button', { name: 'واپس', exact: true })).not.toBeVisible()

    // terminal_zone fare mode (this route's real mode): total stays 0
    // until a board+alight pair is picked, same pre-existing rule the
    // old single-page Book button enforced -- the two <select>s here
    // are the only ones step 1 renders for a seat-numbered vehicle.
    const selects = page.locator('select')
    await selects.nth(0).selectOption({ label: 'راولپنڈی فیض آباد ٹرمینل' })
    await selects.nth(1).selectOption({ label: 'سہراب گوٹھ ٹرمینل' })

    // SeatPickerField (861) collapses the real seat grid into a popup
    // trigger -- open it, pick the seat inside the sheet, confirm.
    await page.getByRole('button', { name: 'سیٹیں منتخب کرنے کے لیے ٹیپ کریں' }).click()
    await page.getByRole('button', { name: `${seatNumber}`, exact: true }).click()
    await page.getByRole('button', { name: 'سیٹیں طے کریں' }).click()

    const continueBtn = page.getByRole('button', { name: 'جاری رکھیں' })
    await expect(continueBtn).toBeEnabled()
    await continueBtn.click()

    // Step 2: passengers. Back button now present, step 2 highlighted.
    await expect(page.getByRole('button', { name: 'واپس', exact: true })).toBeVisible()
    await expect(page.getByText('2 ·')).toBeVisible()
    const toPaymentBtn = page.getByRole('button', { name: 'ادائیگی کی طرف' })
    await expect(toPaymentBtn).toBeVisible()
    await toPaymentBtn.click()

    // Step 3: payment/review. Total shown, submit button present.
    await expect(page.getByText('3 ·')).toBeVisible()
    const bookBtn = page.getByRole('button', { name: 'سیٹ بک کریں' })
    await expect(bookBtn).toBeVisible()

    const [rpcResponse] = await Promise.all([
      page.waitForResponse((r) => r.url().includes('/rpc/place_ride_booking') && r.request().method() === 'POST'),
      bookBtn.click(),
    ])
    expect(rpcResponse.ok(), `place_ride_booking failed: ${await rpcResponse.text()}`).toBeTruthy()
    const booking = await rpcResponse.json()
    const bookingId: string | undefined = booking?.booking_id
    expect(bookingId, JSON.stringify(booking)).toBeTruthy()

    try {
      // Success: ticket sheet shows, booking step reset back to 1 under it.
      await expect(page.getByText('1 ·')).toBeVisible({ timeout: 10000 })
    } finally {
      if (bookingId) {
        const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL!
        const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
        await page.request.post(`${supabaseUrl}/rest/v1/rpc/cancel_ride_booking`, {
          headers: { apikey: anonKey, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
          data: { p_booking_id: bookingId, p_reason: 'role test cleanup' },
        })
      }
    }
  })
})
