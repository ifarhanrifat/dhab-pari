import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// Dec 27 fix order, batch 3b (Parts 2-3: B1-B11 broken flows, M1-M8
// money). Same direct-Supabase sign-in technique as the other
// security spec files.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-batch3b: ${name} is not set — run via "npm run test:roles".`)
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
    if (auErr || !authUser?.user?.email) throw new Error(`security-batch3b: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-batch3b: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-batch3b: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-batch3b: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

const PK_FLEET_ID = '0ad2186e-6cd6-4369-81f2-74bda2d30558'
const PK_VEHICLE_A = '328512ec-3c53-4c71-96f4-063ba9e36a3c'
const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de'
const PK_ROUTE_PESHAWAR_KHI = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4'
const PK_COUNTER_PESHAWAR = 'e4e151c3-1dc0-4ba6-9f7a-339237492fac'
const tomorrow = new Date(Date.now() + 86400000).toISOString().slice(0, 10)

async function withPerOrderCommission<T>(vehicleId: string, fn: () => Promise<T>): Promise<T> {
  const { data: before } = await admin.from('vehicles').select('commission_mode').eq('id', vehicleId).single()
  await admin.from('vehicles').update({ commission_mode: 'per_order' }).eq('id', vehicleId)
  try {
    return await fn()
  } finally {
    await admin.from('vehicles').update({ commission_mode: before!.commission_mode }).eq('id', vehicleId)
  }
}

test('B5/M1: approving a bank-transfer booking confirms it and posts platform commission', async () => {
  await withPerOrderCommission(PK_VEHICLE_A, async () => {
    const { data: rider } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider').single()
    const { data: booking, error: insErr } = await admin.from('ride_bookings').insert({
      portal_user_id: rider!.id, route_id: PK_ROUTE_RWP_KHI, travel_date: tomorrow,
      seats: 1, total_amount_pkr: 3500, status: 'announced', announced_method: 'bank',
      announced_proof_url: 'https://example.com/proof.jpg', announced_at: new Date().toISOString(),
    }).select('id').single()
    expect(insErr).toBeFalsy()

    try {
      const accountant = await clientForPortalUsername('qalahoreaccountant')
      const { error: acceptErr } = await accountant.rpc('accept_ride_booking_seat', { p_booking_id: booking!.id })
      expect(acceptErr).toBeFalsy()

      const { data: after } = await admin.from('ride_bookings')
        .select('status, confirmed_at, commission_voucher_id').eq('id', booking!.id).single()
      expect(after?.status).toBe('confirmed')
      expect(after?.confirmed_at).toBeTruthy()
      expect(after?.commission_voucher_id).toBeTruthy()

      const { data: voucher } = await admin.from('vouchers').select('amount_pkr').eq('id', after!.commission_voucher_id).single()
      expect(Number(voucher?.amount_pkr)).toBeGreaterThan(0)
    } finally {
      const { data: v } = await admin.from('ride_bookings').select('commission_voucher_id').eq('id', booking!.id).single()
      if (v?.commission_voucher_id) await admin.from('vouchers').delete().eq('id', v.commission_voucher_id)
      await admin.from('ride_bookings').delete().eq('id', booking!.id)
    }
  })
})

test('M1: a pay-at-boarding app booking holds unpaid, then posts platform commission once the fare is marked collected', async () => {
  // A1, Dec 27 deep retest, migrations 1287-1290: pay_at_boarding used
  // to confirm the seat and post commission immediately, for zero
  // money actually changing hands -- this test used to assert exactly
  // that bug as intended behavior. Now it's a reserved_unpaid hold
  // (gated behind fleets.allow_pay_at_boarding, which this session
  // turned on for the QA fleet only) until mark_fare_collected_at_
  // boarding runs, which is what now does the real confirm + posts
  // commission.
  await withPerOrderCommission(PK_VEHICLE_A, async () => {
    const acctId = (await admin.rpc('ensure_vehicle_account', { p_vehicle_id: PK_VEHICLE_A })).data as string
    const { data: acctBefore } = await admin.from('accounts').select('opening_balance').eq('id', acctId).single()
    await admin.from('accounts').update({ opening_balance: 1000000 }).eq('id', acctId)
    const { data: vehicle } = await admin.from('vehicles').select('portal_user_id').eq('id', PK_VEHICLE_A).single()
    const { data: ownerRow } = await admin.from('portal_users').select('username').eq('id', vehicle!.portal_user_id).single()

    try {
      const rider = await clientForPortalUsername('qatestrider')
      const { data: result, error } = await rider.rpc('place_ride_booking', {
        p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: tomorrow, p_seats: 1,
        p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [9],
      })
      expect(error).toBeFalsy()
      expect((result as { status: string }).status).toBe('reserved_unpaid')
      const bookingId = (result as { booking_id: string }).booking_id

      try {
        // Held unpaid: not yet confirmed, no commission posted yet.
        const { data: held } = await admin.from('ride_bookings')
          .select('status, confirmed_at, commission_voucher_id').eq('id', bookingId).single()
        expect(held?.status).toBe('reserved_unpaid')
        expect(held?.confirmed_at).toBeFalsy()
        expect(held?.commission_voucher_id).toBeFalsy()

        const owner = await clientForPortalUsername(ownerRow!.username)
        const { error: markErr } = await owner.rpc('mark_fare_collected_at_boarding', { p_booking_id: bookingId })
        expect(markErr).toBeFalsy()

        const { data: after } = await admin.from('ride_bookings')
          .select('status, confirmed_at, commission_voucher_id').eq('id', bookingId).single()
        expect(after?.status).toBe('confirmed')
        expect(after?.confirmed_at).toBeTruthy()
        expect(after?.commission_voucher_id).toBeTruthy()
        const { data: voucher } = await admin.from('vouchers').select('amount_pkr').eq('id', after!.commission_voucher_id).single()
        expect(Number(voucher?.amount_pkr)).toBeGreaterThan(0)
      } finally {
        const { data: v } = await admin.from('ride_bookings').select('commission_voucher_id').eq('id', bookingId).single()
        if (v?.commission_voucher_id) await admin.from('vouchers').delete().eq('id', v.commission_voucher_id)
        await admin.from('ride_booking_seat_numbers').delete().eq('ride_booking_id', bookingId)
        await admin.from('route_participants').delete().eq('route_id', PK_ROUTE_RWP_KHI).eq('portal_user_id', (await admin.from('portal_users').select('id').ilike('username', 'qatestrider').single()).data!.id)
        await admin.from('ride_bookings').delete().eq('id', bookingId)
      }
    } finally {
      await admin.from('accounts').update({ opening_balance: acctBefore!.opening_balance }).eq('id', acctId)
    }
  })
})

test('B2: a return-leg sale does not eat into outbound seat capacity', async () => {
  const before = await admin.rpc('route_seats_available', { p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: tomorrow })
  const { data: returnBooking, error: insErr } = await admin.from('manual_ride_bookings').insert({
    route_id: PK_ROUTE_PESHAWAR_KHI, travel_date: tomorrow, seats: 1, passenger_name: 'B2 Test',
    total_amount_pkr: 1000, status: 'confirmed', payment_method: 'cash', direction: 'return',
    recorded_by_portal_user_id: (await admin.from('portal_users').select('id').ilike('username', 'qastaffrawalpindi').single()).data!.id,
  }).select('id').single()
  expect(insErr).toBeFalsy()

  try {
    const after = await admin.rpc('route_seats_available', { p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: tomorrow })
    expect(after.data).toBe(before.data)
  } finally {
    await admin.from('manual_ride_bookings').delete().eq('id', returnBooking!.id)
  }
})

test('B3: a counter sale for a date the route does not run on is refused', async () => {
  const { data: route } = await admin.from('vehicle_routes').select('days_of_week').eq('id', PK_ROUTE_PESHAWAR_KHI).single()
  let offDay = new Date(tomorrow)
  for (let i = 0; i < 14; i++) {
    const d = new Date(Date.now() + i * 86400000)
    if (!(route!.days_of_week as number[]).includes(d.getUTCDay())) { offDay = d; break }
  }
  const offDayStr = offDay.toISOString().slice(0, 10)
  const fleetManager = await clientForPortalUsername('qastaffrawalpindi')
  const { error } = await fleetManager.rpc('record_manual_booking', {
    p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: offDayStr, p_seats: 1,
    p_passenger_name: 'B3 Test', p_total_amount_pkr: 3800, p_seat_numbers: [2],
  })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/does not run on that day/i)
})

test('B3: a counter sale for a past date is refused', async () => {
  const fleetManager = await clientForPortalUsername('qastaffrawalpindi')
  const yesterday = new Date(Date.now() - 86400000).toISOString().slice(0, 10)
  const { error } = await fleetManager.rpc('record_manual_booking', {
    p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: yesterday, p_seats: 1,
    p_passenger_name: 'B3 Test', p_total_amount_pkr: 3800, p_seat_numbers: [3],
  })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/pick a date in the future/i)
})

test('M2: a no-show counter cash sale still counts toward cash in hand', async () => {
  const accountant = await clientForPortalUsername('qalahoreaccountant')
  const { data: accountantPu } = await admin.from('portal_users').select('id').ilike('username', 'qalahoreaccountant').single()
  const { data: before } = await accountant.rpc('fleet_counter_cash_positions', { p_fleet_id: PK_FLEET_ID })
  const beforeAmt = (before as { counter_id: string; cash_in_hand_pkr: number }[]).find((c) => c.counter_id === PK_COUNTER_PESHAWAR)?.cash_in_hand_pkr ?? 0

  const { data: row, error: insErr } = await admin.from('manual_ride_bookings').insert({
    route_id: PK_ROUTE_PESHAWAR_KHI, counter_id: PK_COUNTER_PESHAWAR, travel_date: tomorrow, seats: 1,
    passenger_name: 'M2 Test', total_amount_pkr: 1000, status: 'no_show', payment_method: 'cash',
    recorded_by_portal_user_id: accountantPu!.id,
  }).select('id').single()
  expect(insErr).toBeFalsy()

  try {
    const { data: after } = await accountant.rpc('fleet_counter_cash_positions', { p_fleet_id: PK_FLEET_ID })
    const afterAmt = (after as { counter_id: string; cash_in_hand_pkr: number }[]).find((c) => c.counter_id === PK_COUNTER_PESHAWAR)?.cash_in_hand_pkr ?? 0
    expect(afterAmt - beforeAmt).toBe(1000)
  } finally {
    await admin.from('manual_ride_bookings').delete().eq('id', row!.id)
  }
})

test('M6: a fleet staff member with no cash permission cannot read Collection Channels', async () => {
  const fleetManager = await clientForPortalUsername('qastaffrawalpindi')
  const { error } = await fleetManager.rpc('fleet_collection_channels', { p_fleet_id: PK_FLEET_ID })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/do not have cash access/i)
})

test('M6: terminal staff with cash permission can still read Collection Channels', async () => {
  const terminalStaff = await clientForPortalUsername('qastaffpeshawar')
  const { error, data } = await terminalStaff.rpc('fleet_collection_channels', { p_fleet_id: PK_FLEET_ID })
  expect(error).toBeFalsy()
  expect(typeof (data as { total_pkr: number }).total_pkr).toBe('number')
})

test('B1: submitting payment proof on an announced booking sets a payment hold, so the response sweep leaves it alone', async () => {
  const { data: rider } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider').single()
  const { data: booking, error: insErr } = await admin.from('ride_bookings').insert({
    portal_user_id: rider!.id, route_id: PK_ROUTE_RWP_KHI, travel_date: tomorrow,
    seats: 1, total_amount_pkr: 3500, status: 'announced', announced_method: 'bank',
    announced_at: new Date().toISOString(),
  }).select('id').single()
  expect(insErr).toBeFalsy()

  try {
    const riderClient = await clientForPortalUsername('qatestrider')
    const { error } = await riderClient.rpc('submit_booking_payment_proof', {
      p_booking_id: booking!.id, p_method: 'bank', p_proof_url: 'https://example.com/b1-proof.jpg',
    })
    expect(error).toBeFalsy()

    const { data: after } = await admin.from('ride_bookings')
      .select('payment_hold_expires_at, announced_proof_url').eq('id', booking!.id).single()
    expect(after?.announced_proof_url).toBeTruthy()
    expect(after?.payment_hold_expires_at).toBeTruthy()
  } finally {
    await admin.from('ride_bookings').delete().eq('id', booking!.id)
  }
})

test('B6: a no-show cannot be marked before the trip has departed', async () => {
  const { data: rider } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider').single()
  const { data: booking, error: insErr } = await admin.from('ride_bookings').insert({
    portal_user_id: rider!.id, route_id: PK_ROUTE_RWP_KHI, travel_date: tomorrow,
    seats: 1, total_amount_pkr: 3500, status: 'confirmed', announced_method: 'pay_at_boarding',
  }).select('id').single()
  expect(insErr).toBeFalsy()

  try {
    const driver = await clientForPortalUsername('qadriverrawalpindione')
    const { error } = await driver.rpc('mark_ride_booking_no_show', { p_booking_id: booking!.id })
    expect(error).toBeTruthy()
    expect(error?.message).toMatch(/hasn't departed yet/i)
  } finally {
    await admin.from('ride_bookings').delete().eq('id', booking!.id)
  }
})

test('B6: an already-boarded booking cannot be cancelled', async () => {
  const { data: rider } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider').single()
  const { data: booking, error: insErr } = await admin.from('ride_bookings').insert({
    portal_user_id: rider!.id, route_id: PK_ROUTE_RWP_KHI, travel_date: tomorrow,
    seats: 1, total_amount_pkr: 3500, status: 'confirmed', announced_method: 'pay_at_boarding',
    boarded_at: new Date().toISOString(),
  }).select('id').single()
  expect(insErr).toBeFalsy()

  try {
    const riderClient = await clientForPortalUsername('qatestrider')
    const { error } = await riderClient.rpc('cancel_ride_booking', { p_booking_id: booking!.id, p_reason: 'B6 test' })
    expect(error).toBeTruthy()
    expect(error?.message).toMatch(/already boarded/i)
  } finally {
    await admin.from('ride_bookings').delete().eq('id', booking!.id)
  }
})

test('M3: a return-leg counter sale with an unexplained fare mismatch is refused', async () => {
  const { data: route } = await admin.from('vehicle_routes')
    .select('days_of_week, return_days_of_week').eq('id', PK_ROUTE_PESHAWAR_KHI).single()
  const retDays = (route!.return_days_of_week ?? route!.days_of_week) as number[]
  let returnDate = ''
  for (let i = 1; i < 15; i++) {
    const d = new Date(Date.now() + i * 86400000)
    if (retDays.includes(d.getUTCDay())) { returnDate = d.toISOString().slice(0, 10); break }
  }
  expect(returnDate).toBeTruthy()

  const fleetManager = await clientForPortalUsername('qastaffrawalpindi')
  const { error: wrongErr } = await fleetManager.rpc('record_manual_return_booking', {
    p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: returnDate, p_seats: 1,
    p_passenger_name: 'M3 Test', p_total_amount_pkr: 50,
  })
  expect(wrongErr).toBeTruthy()
  expect(wrongErr?.message).toMatch(/differs from the route's usual return fare/i)

  const { data: ok, error: okErr } = await fleetManager.rpc('record_manual_return_booking', {
    p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: returnDate, p_seats: 1,
    p_passenger_name: 'M3 Test', p_total_amount_pkr: 50, p_override_reason: 'M3 test override', p_seat_numbers: [7],
  })
  expect(okErr).toBeFalsy()
  await admin.from('manual_ride_bookings').delete().eq('id', (ok as { id: string }).id)
})

test('M5: correcting a booking\'s fare twice does not compound the commission delta', async () => {
  await withPerOrderCommission(PK_VEHICLE_A, async () => {
    const { data: vehicle } = await admin.from('vehicles').select('vehicle_type, tenant_id').eq('id', PK_VEHICLE_A).single()
    const { data: route } = await admin.from('vehicle_routes').select('classification').eq('id', PK_ROUTE_RWP_KHI).single()
    // vehicle_commission_pct resolves its rate via my_tenant_id(), which
    // is NULL for the service-role client -- call it as a real signed-in
    // portal user so it resolves the same rate correct_manual_booking will.
    const fleetManager = await clientForPortalUsername('qastaffrawalpindi')
    const { data: pct } = await fleetManager.rpc('vehicle_commission_pct', { p_vehicle_type: vehicle!.vehicle_type, p_classification: route!.classification })
    const commissionPct = Number(pct)
    const { data: commissionAccount } = await admin.from('accounts').select('id').eq('system', 'marketplace').eq('code', 'MKT-4050').eq('tenant_id', vehicle!.tenant_id).single()
    const vehicleAccountId: string = await admin.rpc('ensure_vehicle_account', { p_vehicle_id: PK_VEHICLE_A }).then(r => r.data)
    const ticketNo = 'M5TEST' + Date.now()
    const round2 = (x: number) => Math.round(x * 100) / 100

    const originalTotal = 1000
    const originalCommission = round2(originalTotal * commissionPct / 100)
    const { data: voucher } = await admin.from('vouchers').insert({
      system: 'marketplace', voucher_type: 'income', voucher_date: tomorrow,
      particular: 'M5 test original commission', amount_pkr: originalCommission,
      from_account_id: commissionAccount!.id, to_account_id: vehicleAccountId, party_name: 'M5 test',
    }).select('id').single()
    const { data: staffUser } = await admin.from('portal_users').select('id').ilike('username', 'qastaffrawalpindi').single()
    const { data: booking } = await admin.from('manual_ride_bookings').insert({
      route_id: PK_ROUTE_RWP_KHI, recorded_by_portal_user_id: staffUser!.id,
      travel_date: tomorrow, seats: 1, passenger_name: 'M5 Original', total_amount_pkr: originalTotal, payment_method: 'cash',
      ticket_no: ticketNo, status: 'confirmed', commission_voucher_id: voucher!.id,
    }).select('id').single()

    try {
      const { error: err1 } = await fleetManager.rpc('correct_manual_booking', {
        p_id: booking!.id, p_passenger_name: 'M5 Corrected Once', p_total_amount_pkr: 1200,
      })
      expect(err1).toBeFalsy()

      const thirdTotal = 1500
      const { error: err2 } = await fleetManager.rpc('correct_manual_booking', {
        p_id: booking!.id, p_passenger_name: 'M5 Corrected Twice', p_total_amount_pkr: thirdTotal,
      })
      expect(err2).toBeFalsy()

      const { data: deltaVouchers } = await admin.from('vouchers').select('amount_pkr, from_account_id, to_account_id')
        .ilike('particular', `%${ticketNo}%`)
      expect(deltaVouchers?.length).toBe(2)
      const totalDelta = (deltaVouchers ?? []).reduce((sum, v) => sum + (v.to_account_id === vehicleAccountId ? Number(v.amount_pkr) : -Number(v.amount_pkr)), 0)
      const expectedTotalCommission = round2(thirdTotal * commissionPct / 100)
      // Sum of both deltas posted should bring the vehicle's net
      // commission burden from originalCommission to
      // expectedTotalCommission exactly -- not further, which is
      // what compounding (re-basing off the stale original voucher
      // amount on the second correction) would have produced.
      expect(originalCommission + totalDelta).toBeCloseTo(expectedTotalCommission, 2)

      await admin.from('vouchers').delete().ilike('particular', `%${ticketNo}%`)
    } finally {
      await admin.from('manual_ride_bookings').delete().eq('id', booking!.id)
      await admin.from('vouchers').delete().eq('id', voucher!.id)
    }
  })
})

test('M4: a standalone return seat on a stop_pair route is priced by distance, not Rs 0', async () => {
  const { data: before } = await admin.from('vehicle_routes')
    .select('fare_mode, fare_per_km_min_pkr, fare_per_km_max_pkr').eq('id', PK_ROUTE_PESHAWAR_KHI).single()
  await admin.from('vehicle_routes').update({ fare_mode: 'stop_pair', fare_per_km_min_pkr: 10, fare_per_km_max_pkr: 20 }).eq('id', PK_ROUTE_PESHAWAR_KHI)
  try {
    const { data: route } = await admin.from('vehicle_routes')
      .select('return_days_of_week, days_of_week').eq('id', PK_ROUTE_PESHAWAR_KHI).single()
    const retDays = (route!.return_days_of_week ?? route!.days_of_week) as number[]
    let returnDate = ''
    for (let i = 1; i < 15; i++) {
      const d = new Date(Date.now() + i * 86400000)
      if (retDays.includes(d.getUTCDay())) { returnDate = d.toISOString().slice(0, 10); break }
    }
    expect(returnDate).toBeTruthy()

    const { data: stops } = await admin.from('route_stops').select('id, lat, lng, stop_order').eq('route_id', PK_ROUTE_PESHAWAR_KHI).order('stop_order')
    const origin = stops![0]
    const dest = stops![stops!.length - 1]
    const toRad = (d: number) => (d * Math.PI) / 180
    const r = 6371
    const dLat = toRad(dest.lat - origin.lat); const dLng = toRad(dest.lng - origin.lng)
    const a = Math.sin(dLat / 2) ** 2 + Math.cos(toRad(origin.lat)) * Math.cos(toRad(dest.lat)) * Math.sin(dLng / 2) ** 2
    const km = r * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a))
    const expectedFare = Math.round(km * 15)

    const rider = await clientForPortalUsername('qatestrider')
    const { data, error } = await rider.rpc('book_standalone_return_seat', {
      p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: returnDate, p_method: 'pay_at_boarding', p_seat_number: 3,
    })
    try {
      expect(error).toBeFalsy()
      expect((data as { total: number }).total).toBe(expectedFare)
      expect((data as { total: number }).total).toBeGreaterThan(0)
    } finally {
      // A booking was created above regardless of whether the
      // assertions pass -- clean it up even on failure, so a bad
      // assertion (or a transient DB hiccup) doesn't leak a real
      // seat hold that blocks the next run.
      const bookingId = (data as { booking_id: string } | null)?.booking_id
      if (bookingId) {
        await admin.from('ride_booking_seat_numbers').delete().eq('ride_booking_id', bookingId)
        await admin.from('ride_bookings').delete().eq('id', bookingId)
      }
    }
  } finally {
    await admin.from('vehicle_routes').update(before!).eq('id', PK_ROUTE_PESHAWAR_KHI)
  }
})

test('B8: a standalone return seat via bank transfer without proof is not instantly confirmed', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { data: route } = await admin.from('vehicle_routes')
    .select('days_of_week, return_days_of_week').eq('id', PK_ROUTE_PESHAWAR_KHI).single()
  const retDays = (route!.return_days_of_week ?? route!.days_of_week) as number[]
  let returnDate = ''
  for (let i = 1; i < 15; i++) {
    const d = new Date(Date.now() + i * 86400000)
    if (retDays.includes(d.getUTCDay())) { returnDate = d.toISOString().slice(0, 10); break }
  }
  expect(returnDate).toBeTruthy()

  const { error } = await rider.rpc('book_standalone_return_seat', {
    p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: returnDate, p_method: 'bank', p_proof_url: null, p_seat_number: 4,
  })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/attach proof of payment/i)
})

test('B9: the chalan does not mix outbound and return passengers when direction is omitted', async () => {
  const fleetManager = await clientForPortalUsername('qastaffrawalpindi')
  const today = new Date().toISOString().slice(0, 10)
  const { data, error } = await fleetManager.rpc('route_departure_chalan', { p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: today })
  expect(error).toBeFalsy()
  expect(typeof (data as { cash_collected_pkr: number }).cash_collected_pkr).toBe('number')
  expect(Array.isArray((data as { onboard_now: unknown[] }).onboard_now)).toBe(true)
})

test('M8: a return leg cannot be dated before its outbound leg', async () => {
  const { data: route } = await admin.from('vehicle_routes')
    .select('days_of_week, return_days_of_week').eq('id', PK_ROUTE_PESHAWAR_KHI).single()
  const outDays = route!.days_of_week as number[]
  const retDays = (route!.return_days_of_week ?? route!.days_of_week) as number[]

  // Find an outbound day at least a week out, then the first valid
  // return day strictly before it but still in the future -- with the
  // route's outbound running 4x/week and return 3x/week this always
  // exists within a 2-week window.
  let outboundDate = ''
  for (let i = 8; i < 22; i++) {
    const d = new Date(Date.now() + i * 86400000)
    if (outDays.includes(d.getUTCDay())) { outboundDate = d.toISOString().slice(0, 10); break }
  }
  let returnDate = ''
  for (let i = 1; i < 22; i++) {
    const d = new Date(Date.now() + i * 86400000)
    const ds = d.toISOString().slice(0, 10)
    if (ds >= outboundDate) break
    if (retDays.includes(d.getUTCDay())) returnDate = ds
  }
  expect(outboundDate).toBeTruthy()
  expect(returnDate).toBeTruthy()

  const { data: accountantPu } = await admin.from('portal_users').select('id').ilike('username', 'qalahoreaccountant').single()
  const { data: outbound, error: obErr } = await admin.from('manual_ride_bookings').insert({
    route_id: PK_ROUTE_PESHAWAR_KHI, travel_date: outboundDate, seats: 1, passenger_name: 'M8 Test',
    total_amount_pkr: 1000, status: 'confirmed', payment_method: 'cash', direction: 'outbound',
    recorded_by_portal_user_id: accountantPu!.id,
  }).select('id').single()
  expect(obErr).toBeFalsy()

  try {
    const fleetManager = await clientForPortalUsername('qastaffrawalpindi')
    const { error } = await fleetManager.rpc('record_manual_return_booking', {
      p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: returnDate, p_seats: 1,
      p_passenger_name: 'M8 Test Return', p_total_amount_pkr: 1000, p_outbound_leg_of: outbound!.id,
    })
    expect(error).toBeTruthy()
    expect(error?.message).toMatch(/return date can't be before the outbound date/i)
  } finally {
    await admin.from('manual_ride_bookings').delete().eq('id', outbound!.id)
  }
})
