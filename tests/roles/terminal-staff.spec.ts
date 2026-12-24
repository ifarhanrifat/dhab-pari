import { test, expect } from '@playwright/test'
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

  // 1160: cash page now scopes terminal_staff to their own counter only.
  // qastaffpeshawar's own fleet_staff row is assigned to "GT Road
  // Terminal" in Peshawar; "Faizabad Terminal" (Rawalpindi) is a real
  // other counter on the same fleet that must NOT show up for them, and
  // neither should the driver-cash section or the payment-details banner
  // (both owner/accountant only as of this migration).
  test('cash page: own counter only, no driver cash, no payment banner', async ({ context }) => {
    const page = await signInAsQaRole(context, 'terminal_staff')
    await expectPageLoadsCleanly(page, '/portal/fleet/cash', 'terminal_staff__cash-own-counter-only')
    const body = await page.textContent('body')
    expect(body, 'own counter (GT Road Terminal) should be visible').toContain('GT Road Terminal')
    expect(body, 'another counter on the same fleet must not be visible').not.toContain('Faizabad Terminal')
    expect(body, 'driver-cash section must not be visible to terminal_staff').not.toContain('Driver cash')
    expect(body, 'payment-details banner must not be visible to terminal_staff').not.toContain('Bus service & payment details')
  })

  // 1160: expenses page is now blocked server-side for terminal_staff
  // entirely (record_vehicle_expense + the read RLS policy) -- this
  // confirms the UI shows the new no-access hint instead of the form.
  test('cannot see or log vehicle expenses', async ({ context }) => {
    const page = await signInAsQaRole(context, 'terminal_staff')
    await expectBlockedWithHint(
      page,
      '/portal/fleet/expenses',
      ["Terminal staff don't have access to vehicle expenses.", 'ٹرمینل سٹاف کو گاڑی کے اخراجات تک رسائی نہیں ہے۔'],
      'terminal_staff__expenses-blocked'
    )
  })

  // 1160-item-0: at phone width, the bookings page's trip picker must be
  // scoped to GT Road Terminal's own 3 Peshawar→Karachi routes (not the
  // fleet's Multan→Lahore or Rawalpindi→Karachi routes), and the new
  // phone-only "نئی بکنگ" button must be present.
  test('phone width: new-booking button and own-counter-only trip list', async ({ context }) => {
    const page = await signInAsQaRole(context, 'terminal_staff')
    await page.setViewportSize({ width: 390, height: 844 })
    await expectPageLoadsCleanly(page, '/portal/fleet/bookings', 'terminal_staff__bookings-phone-width')
    const body = await page.textContent('body')
    expect(body, 'phone-only new-booking button should be present').toContain('نئی بکنگ')
    expect(body, "own counter's Peshawar→Karachi route should be visible").toContain('Peshawar')
    expect(body, 'another terminal\'s route (Multan→Lahore) must not be visible').not.toContain('Multan')
    expect(body, 'another terminal\'s route (Rawalpindi→Karachi) must not be visible').not.toContain('Rawalpindi')
  })

  // 1.1, 2026-12-24: terminal_staff could still open the owner overview,
  // bus management and offers pages by link and see the full dashboard
  // (schedule, stats, doc alerts, map, every route's fare) -- only the
  // write buttons were ever hidden. One case per blocked link.
  test('cannot open fleet overview', async ({ context }) => {
    const page = await signInAsQaRole(context, 'terminal_staff')
    await expectBlockedWithHint(
      page,
      '/portal/fleet',
      ["Terminal staff don't have access to the fleet overview.", 'ٹرمینل سٹاف کو فلیٹ کے مجموعی جائزے تک رسائی نہیں ہے۔'],
      'terminal_staff__overview-blocked'
    )
  })

  test('cannot open bus management', async ({ context }) => {
    const page = await signInAsQaRole(context, 'terminal_staff')
    await expectBlockedWithHint(
      page,
      '/portal/fleet/vehicles',
      ["Terminal staff don't have access to bus management.", 'ٹرمینل سٹاف کو بس مینجمنٹ تک رسائی نہیں ہے۔'],
      'terminal_staff__vehicles-blocked'
    )
  })

  test('cannot open offers & services', async ({ context }) => {
    const page = await signInAsQaRole(context, 'terminal_staff')
    await expectBlockedWithHint(
      page,
      '/portal/fleet/offers',
      ["Terminal staff don't have access to offers & services.", 'ٹرمینل سٹاف کو آفرز اور سروسز تک رسائی نہیں ہے۔'],
      'terminal_staff__offers-blocked'
    )
  })
})
