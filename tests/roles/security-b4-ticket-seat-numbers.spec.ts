import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// B4, Dec 27 deep retest: "One ticket view, with live tracking" -- the
// rider app's two ticket-opening call sites (the post-booking popup in
// RouteDetailPanel and the floating hub's reopened ticket) now both
// fetch the real assigned seat numbers from ride_booking_seat_numbers
// instead of one carrying them in local state and the other omitting
// them entirely. This test exercises the actual data path both call
// sites now share: a rider's own confirmed booking's seat numbers are
// readable (RLS-scoped to that rider), matching what was just booked.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-b4-ticket-seat-numbers: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-b4-ticket-seat-numbers: portal_users "${username}" not found: ${error?.message}`)
  const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(row.auth_user_id)
  if (auErr || !authUser?.user?.email) throw new Error(`security-b4-ticket-seat-numbers: could not resolve auth email: ${auErr?.message}`)
  const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
  if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-b4-ticket-seat-numbers: generateLink failed: ${linkErr?.message}`)
  const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
  const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
  if (verifyErr || !verified?.session) throw new Error(`security-b4-ticket-seat-numbers: verifyOtp failed: ${verifyErr?.message}`)
  const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
  await client.auth.setSession(verified.session)
  return client
}

const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de' // one-way, van (seat-numbered), 08:00
const tomorrow = new Date(Date.now() + 86400000).toISOString().slice(0, 10)

test('B4: a rider can read back the real seat numbers for their own confirmed booking, scoped to just that booking', async () => {
  // Inserted directly (same pattern as security-batch3b.spec.ts's own
  // B1 test) rather than via place_ride_booking's pay_at_boarding path
  // -- that path's reserved_unpaid hold cap is a shared, capped
  // resource other suite files (A1, M1) already exercise on this same
  // account, and this test only needs a booking + its seat numbers to
  // exist, not to re-prove how place_ride_booking assigns them.
  const { data: riderRow } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider2').single()
  const { data: booking, error: insErr } = await admin.from('ride_bookings').insert({
    portal_user_id: riderRow!.id, route_id: PK_ROUTE_RWP_KHI, travel_date: tomorrow, direction: 'outbound',
    seats: 1, total_amount_pkr: 4200, status: 'confirmed', seat_accepted_at: new Date().toISOString(),
  }).select('id').single()
  expect(insErr).toBeFalsy()
  const bookingId = booking!.id
  const { error: seatInsErr } = await admin.from('ride_booking_seat_numbers').insert({
    ride_booking_id: bookingId, route_id: PK_ROUTE_RWP_KHI, travel_date: tomorrow, direction: 'outbound', seat_number: 27,
  })
  expect(seatInsErr).toBeFalsy()
  const rider = await clientForPortalUsername('qatestrider2')
  try {
    // Exactly the query both ticket-opening call sites now run.
    const { data: seatRows, error: seatErr } = await rider.from('ride_booking_seat_numbers').select('ride_booking_id, seat_number').in('ride_booking_id', [bookingId])
    expect(seatErr).toBeFalsy()
    expect((seatRows ?? []).map((r) => r.seat_number)).toEqual([27])

    // A different rider must not be able to read this booking's seats.
    const otherRider = await clientForPortalUsername('qatestrider')
    const { data: otherView } = await otherRider.from('ride_booking_seat_numbers').select('seat_number').eq('ride_booking_id', bookingId)
    expect(otherView ?? []).toEqual([])
  } finally {
    await admin.from('ride_booking_seat_numbers').delete().eq('ride_booking_id', bookingId)
    await admin.from('ride_bookings').delete().eq('id', bookingId)
  }
})
