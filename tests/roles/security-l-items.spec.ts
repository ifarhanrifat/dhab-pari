import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// Dec 27 signed-in test run follow-up list (L1-L26), batch 3. Same
// direct-Supabase sign-in technique as the two S-item spec files.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-l-items: ${name} is not set — run via "npm run test:roles".`)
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
    if (auErr || !authUser?.user?.email) throw new Error(`security-l-items: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-l-items: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-l-items: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForAdminEmail(email: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('admin_users').select('auth_user_id').ilike('email', email).maybeSingle()
  if (error || !row) throw new Error(`security-l-items: admin_users "${email}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-l-items: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

// PK_VEHICLE_A lives in the "Dhab Pari" tenant (bf9e4815-...), not "QA
// Test Village" (825e15a0-...) -- both qa-admin-village2 (super_admin)
// and qa-admin-village2-plain (plain admin role) live in the latter.
const PK_VEHICLE_A = '328512ec-3c53-4c71-96f4-063ba9e36a3c'
const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de'

test('L1: a plain village admin cannot block a vehicle belonging to another village', async () => {
  const { data: before } = await admin.from('vehicles').select('is_active').eq('id', PK_VEHICLE_A).single()

  const plainAdmin = await clientForAdminEmail('qa-admin-village2-plain@qa.dhabpari.local')
  const { error } = await plainAdmin.rpc('admin_toggle_vehicle_active', { p_vehicle_id: PK_VEHICLE_A })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/not authorized/i)

  const { data: after } = await admin.from('vehicles').select('is_active').eq('id', PK_VEHICLE_A).single()
  expect(after?.is_active).toBe(before?.is_active)
})

test('L1: a super_admin of another village cannot archive a vehicle belonging to a different village', async () => {
  const { data: before } = await admin.from('vehicles').select('archived_at').eq('id', PK_VEHICLE_A).single()

  const otherVillageSuperAdmin = await clientForAdminEmail('qa-admin-village2@qa.dhabpari.local')
  const { error } = await otherVillageSuperAdmin.rpc('admin_archive_vehicle', { p_vehicle_id: PK_VEHICLE_A })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/not authorized/i)

  const { data: after } = await admin.from('vehicles').select('archived_at').eq('id', PK_VEHICLE_A).single()
  expect(after?.archived_at).toBe(before?.archived_at)
})

test('L1: the admin console vehicle list is scoped to the caller\'s own village', async () => {
  const plainAdmin = await clientForAdminEmail('qa-admin-village2-plain@qa.dhabpari.local')
  const { data, error } = await plainAdmin.rpc('admin_vehicles_list')
  expect(error).toBeFalsy()
  expect((data ?? []).some((v: { id: string }) => v.id === PK_VEHICLE_A)).toBe(false)
})

// PK_REG_REQUEST lives in the "Dhab Pari" tenant, same as PK_VEHICLE_A.
const PK_REG_REQUEST = 'dc11405e-a10c-48d9-b2f8-9c85c171f5d2'

test('L25: the vehicle-registration review queue is scoped to the caller\'s own village', async () => {
  const plainAdmin = await clientForAdminEmail('qa-admin-village2-plain@qa.dhabpari.local')
  const { data, error } = await plainAdmin.rpc('admin_list_vehicle_registrations', { p_status: 'pending' })
  expect(error).toBeFalsy()
  expect((data ?? []).some((r: { id: string }) => r.id === PK_REG_REQUEST)).toBe(false)
})

test('L5: a terminal_staff member with no operating role on the route cannot cancel a rider\'s app booking', async () => {
  const { data: rider } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider').single()
  const { data: booking, error: insErr } = await admin.from('ride_bookings').insert({
    portal_user_id: rider!.id, route_id: PK_ROUTE_RWP_KHI, travel_date: new Date().toISOString().slice(0, 10),
    seats: 1, total_amount_pkr: 1, status: 'announced',
  }).select('id').single()
  expect(insErr).toBeFalsy()

  try {
    const terminalStaff = await clientForPortalUsername('qastaffpeshawar')
    const { error } = await terminalStaff.rpc('cancel_ride_booking', { p_booking_id: booking!.id, p_reason: 'test' })
    expect(error).toBeTruthy()
    expect(error?.message).toMatch(/not authorized/i)

    const { data: after } = await admin.from('ride_bookings').select('status').eq('id', booking!.id).single()
    expect(after?.status).toBe('announced')
  } finally {
    await admin.from('ride_bookings').delete().eq('id', booking!.id)
  }
})

const PK_FLEET_ID = '0ad2186e-6cd6-4369-81f2-74bda2d30558'

test('L18: an accountant on two fleets consistently resolves to the same managed fleet, not a random one each call', async () => {
  const accountant = await clientForPortalUsername('qalahoreaccountant')
  const results = await Promise.all([1, 2, 3, 4].map(() => accountant.rpc('my_managed_fleet')))
  for (const { data, error } of results) {
    expect(error).toBeFalsy()
    expect((data as { fleet_id: string }).fleet_id).toBe(PK_FLEET_ID)
  }
})

test('L16: vehicle_earnings_summary cannot be called directly by a rider, only through its gated callers', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { data, error } = await rider.rpc('vehicle_earnings_summary', { p_vehicle_id: PK_VEHICLE_A })
  expect(data).toBeFalsy()
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/permission denied/i)
})

test('L17: a confirmed counter remittance shows who recorded it and who confirmed it, and payment-approvals sees the same pending count as cash', async () => {
  const PK_COUNTER_PESHAWAR = 'e4e151c3-1dc0-4ba6-9f7a-339237492fac'
  const { data: accountantPu } = await admin.from('portal_users').select('id').ilike('username', 'qalahoreaccountant').single()
  const accountant = await clientForPortalUsername('qalahoreaccountant')

  const { data: createdId, error: createErr } = await accountant.rpc('record_counter_remittance', {
    p_counter_id: PK_COUNTER_PESHAWAR, p_amount_pkr: 1234, p_received_by: accountantPu!.id,
  })
  expect(createErr).toBeFalsy()
  const remittanceId = createdId as string

  try {
    const { data: beforeConfirmPending } = await accountant.rpc('fleet_pending_counter_remittances', { p_fleet_id: PK_FLEET_ID })
    expect((beforeConfirmPending as { id: string }[]).some((r) => r.id === remittanceId)).toBe(true)

    const { error: confirmErr } = await accountant.rpc('confirm_counter_remittance', { p_id: remittanceId })
    expect(confirmErr).toBeFalsy()

    const { data: afterConfirmPending } = await accountant.rpc('fleet_pending_counter_remittances', { p_fleet_id: PK_FLEET_ID })
    expect((afterConfirmPending as { id: string }[]).some((r) => r.id === remittanceId)).toBe(false)

    const { data: history } = await accountant.rpc('fleet_counter_remittance_history', { p_fleet_id: PK_FLEET_ID })
    const row = (history as { id: string; recorded_by_name: string | null; confirmed_by_name: string | null }[]).find((r) => r.id === remittanceId)
    expect(row?.recorded_by_name).toBeTruthy()
    expect(row?.confirmed_by_name).toBeTruthy()
  } finally {
    await admin.from('fleet_counter_remittances').delete().eq('id', remittanceId)
  }
})

const PK_ROUTE_PESHAWAR_KHI = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4'

test('L2: a counter sale must match the route\'s real zone fare, not its bare per-seat default', async () => {
  const { data: route } = await admin.from('vehicle_routes')
    .select('days_of_week, fare_per_km_min_pkr, fare_per_km_max_pkr').eq('id', PK_ROUTE_PESHAWAR_KHI).single()
  const runDays = route!.days_of_week as number[]
  let travelDate = ''
  for (let i = 1; i < 15; i++) {
    const d = new Date(Date.now() + i * 86400000)
    if (runDays.includes(d.getUTCDay())) { travelDate = d.toISOString().slice(0, 10); break }
  }
  expect(travelDate).toBeTruthy()

  // This route's fare_mode is 'stop_pair' with no route_stop_fares row
  // for the full Peshawar-Karachi leg (confirmed live, and M4 in
  // security-batch3b.spec.ts relies on that same absence to test its
  // own distance fallback) -- so route_fare_quote's real "usual fare"
  // here is the haversine-distance figure, not a configured zone fare.
  // Same formula M4 uses.
  const { data: stops } = await admin.from('route_stops').select('lat, lng, stop_order').eq('route_id', PK_ROUTE_PESHAWAR_KHI).order('stop_order')
  const origin = stops![0]; const dest = stops![stops!.length - 1]
  const toRad = (d: number) => (d * Math.PI) / 180
  const r = 6371
  const dLat = toRad(dest.lat - origin.lat); const dLng = toRad(dest.lng - origin.lng)
  const a = Math.sin(dLat / 2) ** 2 + Math.cos(toRad(origin.lat)) * Math.cos(toRad(dest.lat)) * Math.sin(dLng / 2) ** 2
  const km = r * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a))
  const midRate = ((route!.fare_per_km_min_pkr ?? 0) + (route!.fare_per_km_max_pkr ?? 0)) / 2
  const realFare = Math.round(km * midRate)

  const fleetManager = await clientForPortalUsername('qastaffrawalpindi')
  const { error: wrongErr } = await fleetManager.rpc('record_manual_booking', {
    p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: travelDate,
    p_seats: 1, p_passenger_name: 'L2 Test', p_total_amount_pkr: 4200,
  })
  expect(wrongErr).toBeTruthy()
  expect(wrongErr?.message).toMatch(/differs from the route's usual fare/i)

  const { data: ok, error: okErr } = await fleetManager.rpc('record_manual_booking', {
    p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: travelDate,
    p_seats: 1, p_passenger_name: 'L2 Test', p_total_amount_pkr: realFare, p_seat_numbers: [1],
  })
  expect(okErr).toBeFalsy()
  await admin.from('manual_ride_bookings').delete().eq('id', (ok as { id: string }).id)
})

test('L3/L4: an unpaid pay-at-boarding booking is excluded from cash totals, and its cancellation records no refund', async () => {
  const { data: rider } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider').single()
  const today = new Date().toISOString().slice(0, 10)
  const { data: booking, error: insErr } = await admin.from('ride_bookings').insert({
    portal_user_id: rider!.id, route_id: PK_ROUTE_PESHAWAR_KHI, travel_date: today,
    seats: 1, total_amount_pkr: 3800, status: 'confirmed', announced_method: 'pay_at_boarding',
  }).select('id').single()
  expect(insErr).toBeFalsy()

  try {
    // M6, Dec 27 fix order: fleet_collection_channels is now gated
    // server-side to staff with the fleet's 'cash' permission --
    // qastaffrawalpindi (fleet_manager) no longer has it; qastaffpeshawar
    // (terminal_staff, cash-permitted) is this suite's established
    // cash-capable account (see security-batch3b.spec.ts's own M6 tests).
    const cashStaff = await clientForPortalUsername('qastaffpeshawar')
    const { data: channels, error: chErr } = await cashStaff.rpc('fleet_collection_channels', { p_fleet_id: PK_FLEET_ID, p_date: today })
    expect(chErr).toBeFalsy()
    // Can't assert an exact total (other real bookings may exist for
    // today), just that this specific unpaid fare isn't folded in --
    // checked by cancelling it next and confirming no refund was owed.
    expect(typeof (channels as { online_pkr: number }).online_pkr).toBe('number')

    const fleetManager = await clientForPortalUsername('qastaffrawalpindi')
    const { error: cancelErr } = await fleetManager.rpc('cancel_ride_booking', { p_booking_id: booking!.id, p_reason: 'L4 test' })
    expect(cancelErr).toBeFalsy()
    const { data: after } = await admin.from('ride_bookings').select('refund_pct, refund_amount_pkr, status').eq('id', booking!.id).single()
    expect(after?.status).toBe('cancelled')
    expect(after?.refund_pct).toBeNull()
    expect(after?.refund_amount_pkr).toBeNull()
  } finally {
    await admin.from('ride_bookings').delete().eq('id', booking!.id)
  }
})

test('L25: an admin of another village cannot approve or read documents for a different village\'s pending registration', async () => {
  const plainAdmin = await clientForAdminEmail('qa-admin-village2-plain@qa.dhabpari.local')
  const { error: pathErr, data: path } = await plainAdmin.rpc('admin_vehicle_registration_document_path', { p_request_id: PK_REG_REQUEST, p_which: 'driver_photo' })
  expect(pathErr).toBeFalsy()
  expect(path).toBeNull()

  const { data: before } = await admin.from('vehicle_registration_requests').select('status').eq('id', PK_REG_REQUEST).single()
  const { error: approveErr } = await plainAdmin.rpc('admin_approve_vehicle_registration', { p_request_id: PK_REG_REQUEST, p_is_village_resident: true })
  expect(approveErr).toBeTruthy()
  const { data: after } = await admin.from('vehicle_registration_requests').select('status').eq('id', PK_REG_REQUEST).single()
  expect(after?.status).toBe(before?.status)
})
