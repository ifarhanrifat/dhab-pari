import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// F3, Dec 27 fix order: "Seat hold (10-minute hold on seat pick,
// countdown, auto-release if unpaid)." This already existed end to
// end as live, scheduled infrastructure (place_ride_booking leaves a
// non-pay_at_boarding booking with no proof yet as status='announced',
// payment_hold_expires_at=NULL; run_ride_booking_response_sweep, cron
// 'ride-booking-fast-response-sweep' every 5 minutes, cancels exactly
// that state and frees the seat once older than
// ride_booking_response_minutes) -- 1273 just retuned that setting
// from 20 to the 10 this ticket asks for. This test simulates the
// 10-minute wait by backdating created_at rather than sleeping, same
// technique security-batch4-f10.spec.ts uses for its cutoff checks,
// then invokes the sweep directly (the same function cron already
// runs on a schedule -- this just runs it once, now, instead of
// waiting for the next tick).

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-batch4-f3: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

const clientCache = new Map<string, Promise<SupabaseClient>>()

async function clientForAuthUser(authUserId: string): Promise<SupabaseClient> {
  const cached = clientCache.get(authUserId)
  if (cached) return cached
  const promise = (async () => {
    const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(authUserId)
    if (auErr || !authUser?.user?.email) throw new Error(`security-batch4-f3: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-batch4-f3: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-batch4-f3: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-batch4-f3: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

// Same QA Peshawar-Karachi Coaches route security-batch4-f2.spec.ts
// uses -- a different seat number (14) so the two files can never
// collide even if run concurrently.
const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de'
const tomorrow = new Date(Date.now() + 86400000).toISOString().slice(0, 10)
const TEST_MOBILE = '03001114444'

test('F3: an unpaid, no-proof seat hold expires and is released by the response sweep', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { data: result, error } = await rider.rpc('place_ride_booking', {
    p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: tomorrow, p_seats: 1,
    p_method: 'bank', p_proof_url: null, p_seat_numbers: [14],
    p_passenger_mobile: TEST_MOBILE,
  })
  expect(error).toBeFalsy()
  const booked = result as { booking_id: string; status: string; payment_hold_expires_at: string | null }
  expect(booked.status).toBe('announced')
  // The real gap F3 closed: no proof submitted yet leaves no hold at
  // all on the row itself -- it's the response-sweep's own
  // created_at-age check that actually governs this seat.
  expect(booked.payment_hold_expires_at).toBeNull()
  const bookingId = booked.booking_id

  try {
    const { data: before } = await admin.from('ride_bookings').select('status, created_at, announced_proof_url, payment_hold_expires_at').eq('id', bookingId).single()
    expect(before!.announced_proof_url).toBeNull()
    expect(before!.payment_hold_expires_at).toBeNull()

    const { data: setting } = await admin.from('site_settings').select('value').eq('key', 'ride_booking_response_minutes').limit(1)
    const holdMinutes = parseInt(setting?.[0]?.value ?? '10', 10)
    expect(holdMinutes).toBe(10)

    // Backdate past the hold window, same technique
    // security-batch4-f10.spec.ts uses for its reschedule-cutoff test
    // -- simulates the wait instead of sleeping for it.
    const backdated = new Date(Date.now() - (holdMinutes + 1) * 60000).toISOString()
    await admin.from('ride_bookings').update({ created_at: backdated }).eq('id', bookingId)

    // Runs the exact function the 'ride-booking-fast-response-sweep'
    // cron job (every 5 minutes) already calls on a schedule -- this
    // just runs it once, now, rather than waiting for the next tick.
    const { error: sweepErr } = await admin.rpc('run_ride_booking_response_sweep')
    expect(sweepErr).toBeFalsy()

    const { data: after } = await admin.from('ride_bookings').select('status, rejected_reason').eq('id', bookingId).single()
    expect(after!.status).toBe('cancelled')

    const { data: seatRow } = await admin.from('ride_booking_seat_numbers').select('id').eq('ride_booking_id', bookingId)
    expect(seatRow ?? []).toHaveLength(0)
  } finally {
    await admin.from('ride_booking_seat_numbers').delete().eq('ride_booking_id', bookingId)
    await admin.from('ride_bookings').delete().eq('id', bookingId)
  }
})

test('F3: a seat hold that already has payment proof is left alone by the response sweep', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { data: result, error } = await rider.rpc('place_ride_booking', {
    p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: tomorrow, p_seats: 1,
    p_method: 'bank', p_proof_url: 'https://example.invalid/proof.jpg', p_seat_numbers: [15],
    p_passenger_mobile: TEST_MOBILE,
  })
  expect(error).toBeFalsy()
  const booked = result as { booking_id: string; status: string; payment_hold_expires_at: string | null }
  expect(booked.status).toBe('announced')
  // Proof already attached at booking time -- a real,
  // already-tested hold applies immediately (place_ride_booking's own
  // GREATEST/LEAST window), not the no-proof gap F3 closes.
  expect(booked.payment_hold_expires_at).not.toBeNull()
  const bookingId = booked.booking_id

  try {
    await admin.from('ride_bookings').update({ created_at: new Date(Date.now() - 20 * 60000).toISOString() }).eq('id', bookingId)
    const { error: sweepErr } = await admin.rpc('run_ride_booking_response_sweep')
    expect(sweepErr).toBeFalsy()
    // The sweep's own WHERE excludes any row with proof or a real
    // hold already set -- it must still be waiting on the
    // owner/accountant's review, not auto-cancelled.
    const { data: after } = await admin.from('ride_bookings').select('status').eq('id', bookingId).single()
    expect(after!.status).toBe('announced')
  } finally {
    await admin.from('ride_booking_seat_numbers').delete().eq('ride_booking_id', bookingId)
    await admin.from('ride_bookings').delete().eq('id', bookingId)
  }
})
