import { test, expect } from '@playwright/test'
import { createClient } from '@supabase/supabase-js'

// Dec 27 fix order (Part 4 follow-up): rate limit + attempt cap on the
// F2 no-account ticket lookup/cancel. No "role" is involved here (the
// whole point is it's reachable with no session), so this hits the
// deployed API routes directly via fetch rather than using the
// clientForPortalUsername sign-in helper the other spec files use.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-batch4-ratelimit: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')
const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

// Same host playwright.config.ts's own baseURL points at.
const BASE_URL = 'https://www.dhabpari.com'
// Not a real ticket -- every lookup against it correctly reports "no
// booking found," which is fine: the rate-limit check runs, and logs
// the attempt, BEFORE the underlying RPC is ever called.
const FAKE_TICKET = 'DP-RATELIM9'

test('rate limit: a ticket hammered past its attempt cap gets rate-limited instead of a normal lookup response', async () => {
  await admin.from('transport_track_attempts').delete().eq('ticket_no', FAKE_TICKET)
  try {
    let lastStatus = 0
    let lastBody: { error?: string } = {}
    // 1270's cap is 8 attempts per 15 minutes per ticket_no -- send 9.
    for (let i = 0; i < 9; i++) {
      const res = await fetch(`${BASE_URL}/api/transport/track/lookup`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ ticket_no: FAKE_TICKET, mobile: `0300000000${i}` }),
      })
      lastStatus = res.status
      lastBody = await res.json()
    }
    expect(lastStatus).toBe(429)
    expect(lastBody.error).toMatch(/too many attempts/i)

    const { count } = await admin.from('transport_track_attempts')
      .select('id', { count: 'exact', head: true }).eq('ticket_no', FAKE_TICKET)
    // Exactly 8 logged -- the 9th (rejected) request must not itself
    // extend the window by adding a 9th row.
    expect(count).toBe(8)
  } finally {
    await admin.from('transport_track_attempts').delete().eq('ticket_no', FAKE_TICKET)
  }
})
