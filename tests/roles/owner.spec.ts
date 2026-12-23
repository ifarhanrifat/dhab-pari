import { test } from '@playwright/test'
import { signInAsQaRole } from './lib/qaSignIn'
import { expectPageLoadsCleanly } from './lib/pageChecks'

test.describe('owner (qafleetowner2026)', () => {
  test('fleet home (with P&L) loads', async ({ context }) => {
    const page = await signInAsQaRole(context, 'owner')
    await expectPageLoadsCleanly(page, '/portal/fleet', 'owner__fleet-home')
  })

  test('cash tab loads', async ({ context }) => {
    const page = await signInAsQaRole(context, 'owner')
    await expectPageLoadsCleanly(page, '/portal/fleet/cash', 'owner__cash')
  })

  test('payment approvals loads (owner can review)', async ({ context }) => {
    const page = await signInAsQaRole(context, 'owner')
    await expectPageLoadsCleanly(page, '/portal/fleet/payment-approvals', 'owner__payment-approvals')
  })

  test('staff/salary page loads (owner-only section)', async ({ context }) => {
    const page = await signInAsQaRole(context, 'owner')
    await expectPageLoadsCleanly(page, '/portal/fleet/staff', 'owner__staff')
  })
})
