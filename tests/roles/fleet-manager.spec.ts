import { test } from '@playwright/test'
import { signInAsQaRole } from './lib/qaSignIn'
import { expectPageLoadsCleanly, expectBlockedWithHint } from './lib/pageChecks'

test.describe('fleet manager (qastaffrawalpindi)', () => {
  test('fleet home (ops, no profit) loads', async ({ context }) => {
    const page = await signInAsQaRole(context, 'fleet_manager')
    await expectPageLoadsCleanly(page, '/portal/fleet', 'fleet_manager__fleet-home')
  })

  test('cannot see salaries/payroll', async ({ context }) => {
    const page = await signInAsQaRole(context, 'fleet_manager')
    await expectBlockedWithHint(
      page,
      '/portal/fleet/staff',
      ['Only the fleet owner can see this.', 'یہ صرف فلیٹ کا مالک دیکھ سکتا ہے۔'],
      'fleet_manager__staff-blocked'
    )
  })

  test('cannot open cash/payouts', async ({ context }) => {
    const page = await signInAsQaRole(context, 'fleet_manager')
    await expectBlockedWithHint(
      page,
      '/portal/fleet/cash',
      ['Only the fleet owner can see this.', 'یہ صرف فلیٹ کا مالک دیکھ سکتا ہے۔'],
      'fleet_manager__cash-blocked'
    )
  })

  test('cannot approve transfers', async ({ context }) => {
    const page = await signInAsQaRole(context, 'fleet_manager')
    await expectBlockedWithHint(
      page,
      '/portal/fleet/payment-approvals',
      ['Only the fleet owner or accountant can review payment claims.', 'صرف فلیٹ مالک یا اکاؤنٹنٹ ادائیگی کے دعووں کا جائزہ لے سکتے ہیں۔'],
      'fleet_manager__payment-approvals-blocked'
    )
  })
})
