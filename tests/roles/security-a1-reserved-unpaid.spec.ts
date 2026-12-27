import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// A1, Dec 27 deep retest: pay_at_boarding used to confirm a seat (QR,
// ride group, live map) for zero money and no limits -- one rider
// could block a whole bus. Migrations 1287-1291 gate it behind a
// per-fleet opt-in, turn it into a reserved_unpaid hold instead of an
// immediate confirm, and cap it (4 seats/booking, 2 open holds/rider,
// 1 per trip). This file proves each Verify line from the retest order.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-a1-reserved-unpaid: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-a1-reserved-unpaid: portal_users "${username}" not found: ${error?.message}`)
  const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(row.auth_user_id)
  if (auErr || !authUser?.user?.email) throw new Error(`security-a1-reserved-unpaid: could not resolve auth email: ${auErr?.message}`)
  const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
  if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-a1-reserved-unpaid: generateLink failed: ${linkErr?.message}`)
  const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
  const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
  if (verifyErr || !verified?.session) throw new Error(`security-a1-reserved-unpaid: verifyOtp failed: ${verifyErr?.message}`)
  const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
  await client.auth.setSession(verified.session)
  return client
}

const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de'
const D1 = '2027-07-01', D2 = '2027-07-02', D3 = '2027-07-03', D4 = '2027-07-04'

// A different QA fleet (not QA Peshawar-Karachi Coaches, which the
// coordinating session turned allow_pay_at_boarding ON for
// permanently) -- using a fleet that's genuinely off by default here
// avoids racing the shared fleet's flag against the other tests below
// and against M1/M4 in security-batch3b.spec.ts, which all run in
// parallel and expect that fleet to stay opted in throughout.
const OTHER_FLEET_ROUTE = '522b4fbc-9d6b-47dd-a9db-b88b74b5f53e' // QA Lahore-Multan Express, fleet 9bfa65e1

// Serial: tests 2 and 3 both act as qatestrider2 on the same route
// (route_participants is keyed by route_id+portal_user_id, not by
// booking), so running them concurrently would let one test's confirm
// show up in another's "no participant yet" assertion. qatestrider2,
// not qatestrider, so this doesn't also race security-batch3b.spec.ts's
// M1/M3/M4, which run in a different worker and use qatestrider on
// this same route.
test.describe.serial('A1 reserved-unpaid flow', () => {

test('A1: pay-at-boarding is refused when the fleet has not opted in', async () => {
  const { data: route } = await admin.from('vehicle_routes').select('vehicle_id, days_of_week').eq('id', OTHER_FLEET_ROUTE).single()
  const { data: vehicle } = await admin.from('vehicles').select('fleet_id').eq('id', route!.vehicle_id).single()
  const { data: fleet } = await admin.from('fleets').select('allow_pay_at_boarding').eq('id', vehicle!.fleet_id).single()
  expect(fleet?.allow_pay_at_boarding).toBe(false)

  const runDays = route!.days_of_week as number[]
  let runDate = ''
  for (let i = 1; i < 15; i++) {
    const d = new Date(Date.now() + i * 86400000)
    if (runDays.includes(d.getUTCDay())) { runDate = d.toISOString().slice(0, 10); break }
  }
  expect(runDate).toBeTruthy()

  const rider = await clientForPortalUsername('qatestrider')
  const { data, error } = await rider.rpc('place_ride_booking', {
    p_route_id: OTHER_FLEET_ROUTE, p_travel_date: runDate, p_seats: 1, p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [9],
  })
  expect(data).toBeFalsy()
  expect(error?.message).toMatch(/not available on this route/i)
})

test('A1: pay-at-boarding gives reserved_unpaid, capped at 4 seats and 2 open holds, one per trip', async () => {
  const { data: route } = await admin.from('vehicle_routes').select('vehicle_id').eq('id', PK_ROUTE_RWP_KHI).single()
  const { data: vehicle } = await admin.from('vehicles').select('fleet_id').eq('id', route!.vehicle_id).single()
  const { data: fleetCheck } = await admin.from('fleets').select('allow_pay_at_boarding').eq('id', vehicle!.fleet_id).single()
  expect(fleetCheck?.allow_pay_at_boarding).toBe(true) // already on permanently for this QA fleet
  const rider = await clientForPortalUsername('qatestrider2')
  const { data: riderRow } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider2').single()

  try {
    // D1: first hold — reserved_unpaid, not confirmed, no QR-worthy seat yet.
    const { data: b1, error: e1 } = await rider.rpc('place_ride_booking', {
      p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: D1, p_seats: 1, p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [9],
    })
    expect(e1).toBeFalsy()
    expect((b1 as { status: string }).status).toBe('reserved_unpaid')

    // Same trip again — refused, max 1 unpaid hold per trip.
    const { error: eDup } = await rider.rpc('place_ride_booking', {
      p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: D1, p_seats: 1, p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [10],
    })
    expect(eDup?.message).toMatch(/unpaid seat hold on this trip/i)

    // D2: second distinct trip — this is allowed (2 open holds total so far).
    const { data: b2, error: e2 } = await rider.rpc('place_ride_booking', {
      p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: D2, p_seats: 1, p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [9],
    })
    expect(e2).toBeFalsy()
    expect((b2 as { status: string }).status).toBe('reserved_unpaid')

    // D3: 5 seats in one booking — refused, max 4 seats per pay-at-boarding booking.
    const { error: eSeats } = await rider.rpc('place_ride_booking', {
      p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: D3, p_seats: 5, p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [1, 2, 3, 4, 5],
    })
    expect(eSeats?.message).toMatch(/limited to 4 seats/i)

    // D3: a third distinct trip, 1 seat — refused, already 2 open holds (D1 + D2).
    const { error: eCap } = await rider.rpc('place_ride_booking', {
      p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: D3, p_seats: 1, p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [9],
    })
    expect(eCap?.message).toMatch(/2 unpaid seat holds open/i)

    // The holds never touched route_participants (ride group / live map
    // stays closed) or posted a commission voucher — both deferred to
    // mark_fare_collected_at_boarding.
    const { data: participant } = await admin.from('route_participants').select('id').eq('route_id', PK_ROUTE_RWP_KHI).eq('portal_user_id', riderRow!.id).maybeSingle()
    expect(participant).toBeFalsy()
  } finally {
    const { data: toClean } = await admin.from('ride_bookings').select('id').eq('route_id', PK_ROUTE_RWP_KHI).eq('portal_user_id', riderRow!.id).in('travel_date', [D1, D2, D3, D4])
    if (toClean?.length) await admin.from('ride_booking_seat_numbers').delete().in('ride_booking_id', toClean.map((r) => r.id))
    await admin.from('ride_bookings').delete().eq('route_id', PK_ROUTE_RWP_KHI).eq('portal_user_id', riderRow!.id).in('travel_date', [D1, D2, D3, D4])
    await admin.from('route_participants').delete().eq('route_id', PK_ROUTE_RWP_KHI).eq('portal_user_id', riderRow!.id)
  }
})

test('A1: marking the fare collected confirms a reserved_unpaid booking and opens the ride group', async () => {
  const { data: route } = await admin.from('vehicle_routes').select('vehicle_id').eq('id', PK_ROUTE_RWP_KHI).single()
  const { data: vehicle } = await admin.from('vehicles').select('fleet_id, portal_user_id').eq('id', route!.vehicle_id).single()
  const { data: fleetCheck } = await admin.from('fleets').select('allow_pay_at_boarding').eq('id', vehicle!.fleet_id).single()
  expect(fleetCheck?.allow_pay_at_boarding).toBe(true) // already on permanently for this QA fleet
  const rider = await clientForPortalUsername('qatestrider2')
  const { data: riderRow } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider2').single()
  const owner = await clientForPortalUsername((await admin.from('portal_users').select('username').eq('id', vehicle!.portal_user_id).single()).data!.username)

  try {
    const { data: booked, error: bookErr } = await rider.rpc('place_ride_booking', {
      p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: D1, p_seats: 1, p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [9],
    })
    expect(bookErr).toBeFalsy()
    const bookingId = (booked as { booking_id: string }).booking_id
    expect((booked as { status: string }).status).toBe('reserved_unpaid')

    const { error: markErr } = await owner.rpc('mark_fare_collected_at_boarding', { p_booking_id: bookingId })
    expect(markErr).toBeFalsy()

    const { data: after } = await admin.from('ride_bookings').select('status, confirmed_at, fare_collected_at').eq('id', bookingId).single()
    expect(after!.status).toBe('confirmed')
    expect(after!.confirmed_at).toBeTruthy()
    expect(after!.fare_collected_at).toBeTruthy()

    const { data: participant } = await admin.from('route_participants').select('is_active').eq('route_id', PK_ROUTE_RWP_KHI).eq('portal_user_id', riderRow!.id).maybeSingle()
    expect(participant?.is_active).toBe(true)
  } finally {
    const { data: toClean2 } = await admin.from('ride_bookings').select('id').eq('route_id', PK_ROUTE_RWP_KHI).eq('portal_user_id', riderRow!.id).eq('travel_date', D1)
    if (toClean2?.length) await admin.from('ride_booking_seat_numbers').delete().in('ride_booking_id', toClean2.map((r) => r.id))
    await admin.from('ride_bookings').delete().eq('route_id', PK_ROUTE_RWP_KHI).eq('portal_user_id', riderRow!.id).eq('travel_date', D1)
    await admin.from('route_participants').delete().eq('route_id', PK_ROUTE_RWP_KHI).eq('portal_user_id', riderRow!.id)
  }
})

})
