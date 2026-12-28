import { test, expect } from '@playwright/test'

test.describe('logged-out visitor', () => {
  test('redirected from /portal', async ({ page }) => {
    await page.goto('/portal')
    await expect(page).toHaveURL(/\/portal\/login/)
  })

  test('redirected from /admin', async ({ page }) => {
    await page.goto('/admin')
    await expect(page).toHaveURL(/\/admin\/login/)
  })

  // Retest fix order, item 1.1 (launch blocker): the real bug was
  // RouteDetailPanel's own client-side vehicle_categories read, scoped
  // by tenant-RLS, returning nothing for a browser that carries no
  // x-tenant-id header -- an anonymous call is the exact shape that
  // hit this. vehicle_kind_for_booking (migration 1315) reads the
  // same join server-side with no RLS gate, so this must resolve
  // 'van' with no session at all, for any real QA bus.
  test('vehicle_kind_for_booking resolves with no session at all', async ({ page }) => {
    const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL!
    const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
    const QA_BUS_03_VEHICLE_ID = '328512ec-3c53-4c71-96f4-063ba9e36a3c'
    const response = await page.request.post(`${supabaseUrl}/rest/v1/rpc/vehicle_kind_for_booking`, {
      headers: { apikey: anonKey, 'Content-Type': 'application/json' },
      data: { p_vehicle_id: QA_BUS_03_VEHICLE_ID },
    })
    expect(response.ok(), await response.text()).toBeTruthy()
    expect(await response.json()).toBe('van')
  })
})
