import { test, expect } from '@playwright/test'
import path from 'node:path'
import { signInAsQaRole } from './lib/qaSignIn'
import { expectPageLoadsCleanly } from './lib/pageChecks'

test.describe('driver (qadrivercoaster3)', () => {
  test('fleet home loads', async ({ context }) => {
    const page = await signInAsQaRole(context, 'driver')
    await expectPageLoadsCleanly(page, '/portal/fleet', 'driver__fleet-home')
  })

  // Checked src/app/portal/(dashboard)/fleet/layout.tsx: my_managed_fleet()
  // excludes role='driver' entirely (fleet management, not just payment
  // review), so FleetLayout's own guard catches a driver here before
  // payment-approvals' own page component ever renders. This used to be
  // a router.replace back to /portal (hence this test's old "redirected
  // away" expectation) -- H10 (overnight order Dec 28, item 5)
  // deliberately replaced that with the same in-page FleetNoAccess
  // panel every other role-gated fleet page uses, staying on the same
  // URL and explaining why instead of silently bouncing the user
  // somewhere else. The real negative check is now "the access panel
  // shows, not the approvals UI" at the same URL, not a navigation.
  test('cannot approve transfers', async ({ context }) => {
    const page = await signInAsQaRole(context, 'driver')
    await page.goto('/portal/fleet/payment-approvals', { waitUntil: 'networkidle' })
    await page.waitForTimeout(500)
    await page.screenshot({ path: path.join(__dirname, 'screenshots', 'driver__payment-approvals-blocked.png'), fullPage: true })
    expect(page.url(), 'driver should stay on the same URL — this is an in-page access panel, not a redirect').toContain('/portal/fleet/payment-approvals')
    // QA accounts default to Urdu -- mv.noAccessHeading's Urdu text.
    await expect(page.getByText('آپ کو اس تک رسائی نہیں ہے')).toBeVisible()
  })
})
