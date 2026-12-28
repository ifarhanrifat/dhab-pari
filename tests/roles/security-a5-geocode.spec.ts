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
  test.setTimeout(60_000)

  const page = await signInAsQaRole(context, 'rider')
  const windowStart = new Date().toISOString()

  try {
    // Confirmed live: 31 real sequential round trips (each a real DB
    // check + a real Photon fetch, ~2.5s apart) take ~80s end to end --
    // longer than the 60s sliding window, so the earliest requests age
    // back out before the 30th ever lands and the cap never trips.
    // Firing many requests at Photon concurrently is worse: its free
    // public instance doesn't take a burst from one IP gracefully, and
    // once it throttles/blocks an IP every call (including real ones)
    // starts failing until that clears -- a real Dec 28 incident, not
    // a theoretical risk. So: exactly one real request to learn this
    // run's real request_ip (same non-spoofable header resolution
    // getClientIp uses) and let it be the real row #1, then top up
    // directly in the DB (no further Photon calls) to the 30/min cap,
    // then one single final real request that must see count >= 30 and
    // get rejected before ever reaching Photon -- two real Photon calls
    // total, never a burst.
    const first = await page.request.get(`${BASE_URL}/api/geocode?mode=reverse&lat=31.5&lon=74.3`)
    expect(first.status(), 'first request should succeed and get logged').toBe(200)

    const { data: row } = await admin.from('geocode_proxy_attempts')
      .select('request_ip').gte('created_at', windowStart).order('created_at', { ascending: false }).limit(1).single()
    const ip = row!.request_ip as string

    // 1 real row already logged above; top up to the 30/min cap rather
    // than assuming a clean baseline -- count whatever's already live
    // for this IP in the same 60s window isGeocodeRateLimited checks.
    const oneMinAgo = new Date(Date.now() - 60_000).toISOString()
    const { count } = await admin.from('geocode_proxy_attempts')
      .select('id', { count: 'exact', head: true }).eq('request_ip', ip).gte('created_at', oneMinAgo)
    const toSeed = Math.max(0, 30 - (count ?? 0))
    if (toSeed > 0) {
      await admin.from('geocode_proxy_attempts').insert(
        Array.from({ length: toSeed }, () => ({ request_ip: ip, mode: 'reverse' as const }))
      )
    }

    const limited = await page.request.get(`${BASE_URL}/api/geocode?mode=reverse&lat=31.501&lon=74.301`)
    expect(limited.status()).toBe(429)
    const limitedBody = await limited.json()
    expect(limitedBody.error).toMatch(/too many requests/i)
  } finally {
    // No clean per-resource key to scope this to (unlike ticket_no for
    // transport_track_attempts) -- a timestamp window around this test's
    // own run is the best available cleanup.
    await admin.from('geocode_proxy_attempts').delete().gte('created_at', windowStart)
  }
})
