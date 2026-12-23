import { test } from '@playwright/test'
import { signInAsQaRole } from './lib/qaSignIn'
import { expectPageLoadsCleanly, expectBlockedWithHint } from './lib/pageChecks'

test.describe('terminal staff (qastaffpeshawar)', () => {
  test('departures board loads', async ({ context }) => {
    const page = await signInAsQaRole(context, 'terminal_staff')
    await expectPageLoadsCleanly(page, '/portal/fleet/departures', 'terminal_staff__departures-board')
  })

  // Note: NOT testing "cannot approve transfers" for this role — checked
  // the live fleet_role_permissions table first: qastaffpeshawar's fleet
  // ("QA Peshawar-Karachi Coaches") has granted terminal_staff the
  // 'cash' module, which payment-approvals' own canReview check
  // (is_owner || can_edit_cash, my_managed_fleet()) treats as review
  // authority too — so this specific QA account genuinely can open that
  // screen. The driver negative check already covers the literal "driver
  // can't approve transfers" ask; staff-blocked below covers the one
  // permission that's hard-gated regardless of that table (owner-only).
  test('cannot see salaries/payroll', async ({ context }) => {
    const page = await signInAsQaRole(context, 'terminal_staff')
    await expectBlockedWithHint(
      page,
      '/portal/fleet/staff',
      ['Only the fleet owner can see this.', 'یہ صرف فلیٹ کا مالک دیکھ سکتا ہے۔'],
      'terminal_staff__staff-blocked'
    )
  })
})
