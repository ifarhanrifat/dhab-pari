import { test, expect } from '@playwright/test'
import { signInAsQaRole } from './lib/qaSignIn'
import { expectPageLoadsCleanly } from './lib/pageChecks'

test.describe('accountant (qalahoreaccountant)', () => {
  test('accountant screen loads with KPI tiles', async ({ context }) => {
    const page = await signInAsQaRole(context, 'accountant')
    await expectPageLoadsCleanly(page, '/portal/fleet/payment-approvals', 'accountant__payment-approvals')
    // Shows numbers, not just an empty shell — the KpiCard value nodes
    // use .tr-text-kpi (see src/components/transport/KpiCard.tsx).
    await expect(page.locator('.tr-text-kpi').first()).toBeVisible()
  })

  test('cash tab loads (accountant can edit cash)', async ({ context }) => {
    const page = await signInAsQaRole(context, 'accountant')
    await expectPageLoadsCleanly(page, '/portal/fleet/cash', 'accountant__cash')
  })
})
