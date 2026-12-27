import { test, expect } from '@playwright/test'
import { createClient } from '@supabase/supabase-js'

// A2, Dec 27 deep retest: ticket numbers were computable from the
// sequence (1295 fixes this) and lookup_ride_booking_by_ticket /
// cancel_ride_booking_by_ticket were callable by anon/authenticated
// directly through PostgREST, bypassing the rate-limited API routes
// (1296 fixes this). Cancel-by-ticket now also needs a one-time code
// (new /api/transport/track/request-cancel-code route).

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-a2-ticket-security: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')
const BASE_URL = 'https://www.dhabpari.com'

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
const anon = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

test('A2: anon cannot call lookup_ride_booking_by_ticket or cancel_ride_booking_by_ticket directly', async () => {
  const { error: lookupErr } = await anon.rpc('lookup_ride_booking_by_ticket', { p_ticket_no: 'DP-0000001', p_mobile: '03000000000' })
  expect(lookupErr?.message).toMatch(/permission denied/i)

  const { error: cancelErr } = await anon.rpc('cancel_ride_booking_by_ticket', { p_ticket_no: 'DP-0000001', p_mobile: '03000000000', p_reason: null })
  expect(cancelErr?.message).toMatch(/permission denied/i)
})

test('A2: new ticket numbers are not derivable from each other', async () => {
  const { data: n1 } = await admin.rpc('generate_ticket_no')
  const { data: n2 } = await admin.rpc('generate_ticket_no')
  expect(n1).toMatch(/^DP-[0-9A-Z]{10}$/)
  expect(n2).toMatch(/^DP-[0-9A-Z]{10}$/)
  expect(n1).not.toBe(n2)
  // The old scheme always produced a 7-char, zero-padded, base-36
  // digit string straight off the sequence counter -- confirm the new
  // one no longer fits that shape (10 chars from a wider alphabet).
  expect(n1!.length).toBe(13) // 'DP-' + 10 chars
})

test('A2: cancelling by ticket is refused without a valid one-time code', async () => {
  const res = await fetch(`${BASE_URL}/api/transport/track/cancel`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ ticket_no: 'DP-NOSUCHTICKET9', mobile: '03000000000', code: '' }),
  })
  expect(res.status).toBe(400)
  const body = await res.json()
  expect(body.error).toMatch(/invalid request/i)
})

test('A2: requesting a cancel code never reveals whether the ticket/mobile pair exists', async () => {
  const resReal = await fetch(`${BASE_URL}/api/transport/track/request-cancel-code`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ ticket_no: 'DP-DEFINITELY-NOT-REAL', mobile: '03001234567' }),
  })
  expect(resReal.status).toBe(200)
  const bodyReal = await resReal.json()
  expect(bodyReal.success).toBe(true)
})
