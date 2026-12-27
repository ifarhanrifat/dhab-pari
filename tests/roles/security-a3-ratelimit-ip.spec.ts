import { test, expect } from '@playwright/test'
import { createClient } from '@supabase/supabase-js'

// A3, Dec 27 deep retest: every IP-keyed rate limiter in this codebase
// derived "the caller's IP" from the first value of x-forwarded-for,
// a header a direct caller can set itself -- varying it on every
// request let an attacker dodge the limiter entirely. Fixed by
// src/lib/clientIp.ts, which prefers Vercel's own non-spoofable
// x-vercel-forwarded-for/x-real-ip. This test proves the transport
// ticket-lookup limiter (src/lib/transportTrackRateLimit.ts) is no
// longer keyed off x-forwarded-for: forging a fresh one on every
// request must not reset the window.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-a3-ratelimit-ip: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')
const BASE_URL = 'https://www.dhabpari.com'
const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

test.setTimeout(60_000)

test('A3: a forged, ever-changing x-forwarded-for does not reset the ticket-lookup rate limit', async () => {
  const ticketNo = `DP-A3TEST${Date.now().toString(36).toUpperCase()}`
  try {
    let lastStatus = 200
    for (let i = 0; i < 9; i++) {
      const res = await fetch(`${BASE_URL}/api/transport/track/lookup`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'x-forwarded-for': `10.${i}.${i}.${i}` },
        body: JSON.stringify({ ticket_no: ticketNo, mobile: '03000000000' }),
      })
      lastStatus = res.status
    }
    // Real ticket limiter is keyed by ticket_no regardless of IP (8 per
    // 15 min) -- a forged, changing x-forwarded-for on every call must
    // not have bought extra attempts past that cap.
    expect(lastStatus).toBe(429)
  } finally {
    await admin.from('transport_track_attempts').delete().eq('ticket_no', ticketNo)
  }
})

test('A3: QA sign-in codes are not generated with Math.random', async () => {
  // Static check that the fix landed: generateCode in qa-login now
  // imports randomInt from crypto rather than using Math.random -- the
  // route has no observable output that distinguishes a crypto-random
  // 6-digit code from a Math.random one, so this is a source check
  // rather than a statistical one.
  const fs = await import('fs')
  const src = fs.readFileSync('src/app/api/qa-login/request-code/route.ts', 'utf8')
  expect(src).toMatch(/randomInt\(100000, ?1000000\)/)
  expect(src).not.toMatch(/Math\.random/)
})
