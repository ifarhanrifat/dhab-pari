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
})
