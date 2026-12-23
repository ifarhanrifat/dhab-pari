import { expect, type Page } from '@playwright/test'
import { mkdirSync } from 'node:fs'
import path from 'node:path'

const SCREENSHOT_DIR = path.join(__dirname, '..', 'screenshots')
mkdirSync(SCREENSHOT_DIR, { recursive: true })

// Visits a page as whatever role is already signed in on `page`, fails
// if it got bounced to a login screen (session didn't hold / not
// authorized to even attempt the page) or threw a client-side error,
// and saves a named screenshot either way so a human can see what each
// role actually saw. Read-only: navigation + assertions only, never a
// form submit or button click that would change data.
export async function expectPageLoadsCleanly(page: Page, pathname: string, screenshotName: string) {
  const errors: string[] = []
  const onConsole = (msg: import('@playwright/test').ConsoleMessage) => {
    if (msg.type() === 'error') errors.push(msg.text())
  }
  const onPageError = (err: Error) => errors.push(err.message)
  page.on('console', onConsole)
  page.on('pageerror', onPageError)

  const response = await page.goto(pathname, { waitUntil: 'networkidle' })
  await page.waitForTimeout(500) // let any client-side redirect/bounce settle

  page.off('console', onConsole)
  page.off('pageerror', onPageError)

  await page.screenshot({ path: path.join(SCREENSHOT_DIR, `${screenshotName}.png`), fullPage: true })

  expect(response?.ok() ?? false, `${pathname} returned ${response?.status()}`).toBe(true)
  expect(page.url(), `${pathname} bounced to a login page`).not.toMatch(/\/(portal|admin|platform)\/login/)
  expect(errors, `${pathname} logged console/page errors: ${errors.join(' | ')}`).toEqual([])
}

// For the negative checks: confirms a role-gated page is visibly
// blocked (shows the app's own restriction hint, English or Urdu),
// not that it 404s or redirects — this matches how these pages
// actually enforce the restriction (client-side hint after a real
// RPC call), not a route-level gate.
export async function expectBlockedWithHint(page: Page, pathname: string, hints: string[], screenshotName: string) {
  await page.goto(pathname, { waitUntil: 'networkidle' })
  await page.waitForTimeout(500)
  await page.screenshot({ path: path.join(SCREENSHOT_DIR, `${screenshotName}.png`), fullPage: true })
  const body = await page.textContent('body')
  const found = hints.some((h) => body?.includes(h))
  expect(found, `expected one of [${hints.join(', ')}] on ${pathname}, got: ${body?.slice(0, 300)}`).toBe(true)
}
