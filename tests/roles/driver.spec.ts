import { test, expect } from '@playwright/test'
import path from 'node:path'
import { signInAsQaRole } from './lib/qaSignIn'
import { expectPageLoadsCleanly } from './lib/pageChecks'

test.describe('driver (qadrivercoaster3)', () => {
  test('fleet home loads', async ({ context }) => {
    const page = await signInAsQaRole(context, 'driver')
    await expectPageLoadsCleanly(page, '/portal/fleet', 'driver__fleet-home')
  })

  // Not a blocked-hint screen: checked src/app/portal/(dashboard)/fleet/layout.tsx
  // first — my_managed_fleet() excludes role='driver' entirely (fleet
  // management, not just payment review), so FleetLayout's own guard
  // redirects a driver away from every /portal/fleet/* sub-page except
  // the home page itself before payment-approvals' page component ever
  // renders. The real negative check is "never gets there", not a
  // hint shown on the page.
  test('cannot approve transfers', async ({ context }) => {
    const page = await signInAsQaRole(context, 'driver')
    await page.goto('/portal/fleet/payment-approvals', { waitUntil: 'networkidle' })
    await page.waitForTimeout(500)
    await page.screenshot({ path: path.join(__dirname, 'screenshots', 'driver__payment-approvals-blocked.png'), fullPage: true })
    expect(page.url(), 'driver should have been redirected away from payment-approvals').not.toContain('/portal/fleet/payment-approvals')
  })
})
