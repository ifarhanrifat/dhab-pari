import { test, expect } from '@playwright/test'
import { createClient } from '@supabase/supabase-js'
import { signInAsQaRole } from './lib/qaSignIn'

// Security retest A5, Dec 27: /api/geocode (the server-side Photon proxy
// behind the Urdu-locale reverse-geocoding workaround -- see that route's
// own top-of-file comment for why it exists at all) had no auth check, no
// rate limit, and interpolated lat/lon into the upstream URL as raw
// strings (query-param injection into the Photon request, no numeric or
// range validation). Fixed by requiring a real portal session (every real
// call site -- LocationPickerSheet.tsx -- only mounts under
// portal/(dashboard)/..., never the public site, so a logged-out visitor
// can never legitimately reach this), validating lat/lon via
// Number.isFinite() plus a buffered Pakistan-bbox range check, and a new
// IP-keyed geocode_proxy_attempts rate limit (30/min), same shape as
// transport_track_attempts (1270).

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-a5-geocode: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')
const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

// Same host playwright.config.ts's own baseURL points at.
const BASE_URL = 'https://www.dhabpari.com'

test('geocode: an unauthenticated request is rejected before it ever reaches Photon', async () => {
  const res = await fetch(`${BASE_URL}/api/geocode?mode=reverse&lat=31.5&lon=74.3`)
  expect(res.status).toBe(401)
})

test('geocode: malformed/injected lat-lon input is refused with a 400, not silently forwarded upstream', async ({ context }) => {
  const page = await signInAsQaRole(context, 'rider')

  // Missing lon -- before this fix this would have gone upstream as
  // `reverse?lon=&lat=1`. foo=bar stands in for the extra-query-param-
  // injection shape the old raw template-literal interpolation allowed
  // through an unescaped lat/lon value.
  const res1 = await page.request.get(`${BASE_URL}/api/geocode?mode=reverse&lat=1&foo=bar`)
  expect(res1.status()).toBe(400)

  // Numerically valid but nowhere near Pakistan (even with the border
  // buffer).
  const res2 = await page.request.get(`${BASE_URL}/api/geocode?mode=reverse&lat=200&lon=5000`)
  expect(res2.status()).toBe(400)

  // Non-numeric.
  const res3 = await page.request.get(`${BASE_URL}/api/geocode?mode=reverse&lat=abc&lon=74.3`)
  expect(res3.status()).toBe(400)
})

test('geocode: hammering the endpoint past its per-IP rate cap gets a 429', async ({ context }) => {
  // 31 sequential round trips (each a real DB check + a real Photon
  // fetch) comfortably clear the default 45s test timeout's margin.
  test.setTimeout(90_000)

  const page = await signInAsQaRole(context, 'rider')
  const windowStart = new Date().toISOString()

  try {
    let lastStatus = 0
    let lastBody: { error?: string } = {}
    // 30/min is the cap -- send 31.
    for (let i = 0; i < 31; i++) {
      const lat = (31.5 + i * 0.001).toFixed(4)
      const lon = (74.3 + i * 0.001).toFixed(4)
      const res = await page.request.get(`${BASE_URL}/api/geocode?mode=reverse&lat=${lat}&lon=${lon}`)
      lastStatus = res.status()
      lastBody = await res.json()
    }
    expect(lastStatus).toBe(429)
    expect(lastBody.error).toMatch(/too many requests/i)
  } finally {
    // No clean per-resource key to scope this to (unlike ticket_no for
    // transport_track_attempts) -- a timestamp window around this test's
    // own run is the best available cleanup.
    await admin.from('geocode_proxy_attempts').delete().gte('created_at', windowStart)
  }
})
