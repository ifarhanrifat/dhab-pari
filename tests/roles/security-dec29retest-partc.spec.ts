import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// Dec 29 live retest, item 1.1: the two-driver sale gate never fired
// for a real 24h/1650km QA route even though it should have. Root
// cause (see migration 1355's own comment): the gate only checked a
// STATIC vehicle_routes.co_driver_portal_user_id, which QA-BUS-02
// already had set from earlier fixture data -- so it read as
// permanently "covered" regardless of whether anyone had actually
// rostered a co-driver for that specific day. 1355 adds a real,
// settable, day-specific co-driver slot (route_day_assignments) and
// points the gate at it instead.
//
// NOTE: this spec depends on migration 1355 being applied first --
// set_route_day_co_driver does not exist until then. Per this batch's
// own ground rules (build/test/commit only, no migrations applied),
// this file is committed unrun; Rizwan's own post-apply verification
// pass is expected to be what actually runs it.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-dec29retest-partc: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

const clientCache = new Map<string, Promise<SupabaseClient>>()

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const cached = clientCache.get(username)
  if (cached) return cached
  const promise = (async () => {
    const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
    if (error || !row) throw new Error(`security-dec29retest-partc: portal_users "${username}" not found: ${error?.message}`)
    const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(row.auth_user_id)
    if (auErr || !authUser?.user?.email) throw new Error(`security-dec29retest-partc: could not resolve auth email: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-dec29retest-partc: generateLink failed: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-dec29retest-partc: verifyOtp failed: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(username, promise)
  return promise
}

// QA-BUS-02, "QA Peshawar-Karachi Coaches" -- 1650km / 24h, so
// route_requires_second_driver is already (correctly) true for it via
// distance alone. Its vehicle_routes.co_driver_portal_user_id is
// already set from earlier fixture data -- the whole point of this
// test is a date where the day-specific slot is explicitly cleared,
// so the "default" fallback tier must NOT apply.
const QABUS02_ROUTE = '1a209a7e-81d3-41f9-922f-431decbac141'
const QASTAFFPESHAWAR_COUNTER_ID = 'e4e151c3-1dc0-4ba6-9f7a-339237492fac' // GT Road Terminal
// Far-future date, chosen only to avoid colliding with any real or
// other-test booking on this route.
const TEST_DATE = '2027-09-18'

test('Part C 1.1: a counter sale on QA-BUS-02 is refused once the day\'s co-driver is explicitly cleared', async () => {
  const owner = await clientForPortalUsername('qafleetowner2026')
  const staff = await clientForPortalUsername('qastaffpeshawar')

  const { data: existingRow } = await admin.from('route_day_assignments').select('*').eq('route_id', QABUS02_ROUTE).eq('assignment_date', TEST_DATE).maybeSingle()

  const { error: clearErr } = await owner.rpc('set_route_day_co_driver', { p_route_id: QABUS02_ROUTE, p_date: TEST_DATE, p_fleet_staff_id: null })
  expect(clearErr).toBeFalsy()

  try {
    const { data: resolved } = await admin.rpc('effective_route_co_driver', { p_route_id: QABUS02_ROUTE, p_date: TEST_DATE })
    const row = Array.isArray(resolved) ? resolved[0] : resolved
    expect(row?.via).toBe('needs_cover')
    expect(row?.fleet_staff_id).toBeFalsy()

    const { data, error } = await staff.rpc('record_manual_booking', {
      p_route_id: QABUS02_ROUTE, p_travel_date: TEST_DATE, p_seats: 1, p_passenger_name: 'Part C 1.1 test',
      p_total_amount_pkr: 100, p_counter_id: QASTAFFPESHAWAR_COUNTER_ID, p_seat_numbers: [31], p_override_reason: 'Part C 1.1 test',
    })
    expect(data).toBeFalsy()
    expect(error?.message).toMatch(/دوسرا ڈرائیور چاہیے/)
  } finally {
    if (existingRow) {
      await admin.from('route_day_assignments').update({
        co_driver_fleet_staff_id: existingRow.co_driver_fleet_staff_id, co_driver_touched: existingRow.co_driver_touched,
      }).eq('id', existingRow.id)
    } else {
      await admin.from('route_day_assignments').delete().eq('route_id', QABUS02_ROUTE).eq('assignment_date', TEST_DATE)
    }
  }
})

test('Part C 1.1: the same sale succeeds once a real co-driver is rostered for that day', async () => {
  const owner = await clientForPortalUsername('qafleetowner2026')
  const staff = await clientForPortalUsername('qastaffpeshawar')
  // QA Driver Bus Two -- a driver on the same fleet, with no other duty
  // anywhere near this far-future test date, so the rest-gap check
  // inside set_route_day_co_driver cannot itself reject the pick.
  const QA_DRIVER_BUS_TWO_FLEET_STAFF_ID = 'c33f22cd-223d-48ec-80b1-e9e5547bb2d1'

  const { data: existingRow } = await admin.from('route_day_assignments').select('*').eq('route_id', QABUS02_ROUTE).eq('assignment_date', TEST_DATE).maybeSingle()

  const { error: setErr } = await owner.rpc('set_route_day_co_driver', { p_route_id: QABUS02_ROUTE, p_date: TEST_DATE, p_fleet_staff_id: QA_DRIVER_BUS_TWO_FLEET_STAFF_ID })
  expect(setErr).toBeFalsy()

  try {
    const { data, error } = await staff.rpc('record_manual_booking', {
      p_route_id: QABUS02_ROUTE, p_travel_date: TEST_DATE, p_seats: 1, p_passenger_name: 'Part C 1.1 test (covered)',
      p_total_amount_pkr: 100, p_counter_id: QASTAFFPESHAWAR_COUNTER_ID, p_seat_numbers: [30], p_override_reason: 'Part C 1.1 test',
    })
    expect(error).toBeFalsy()
    expect(data).toBeTruthy()
    // record_manual_booking returns a plain jsonb object: { id, ticket_no, ... } (1299).
    const bookingId = (data as { id?: string } | null)?.id
    if (bookingId) await admin.from('manual_ride_bookings').delete().eq('id', bookingId)
  } finally {
    if (existingRow) {
      await admin.from('route_day_assignments').update({
        co_driver_fleet_staff_id: existingRow.co_driver_fleet_staff_id, co_driver_touched: existingRow.co_driver_touched,
      }).eq('id', existingRow.id)
    } else {
      await admin.from('route_day_assignments').delete().eq('route_id', QABUS02_ROUTE).eq('assignment_date', TEST_DATE)
    }
  }
})
