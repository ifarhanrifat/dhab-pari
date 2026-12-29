import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// Dec 27 fix order, batch 4 -- L11 (phone number leaking onto a public
// search card) and L22 (return-leg start-trip cutoff). Same
// direct-Supabase sign-in technique as the other security spec files.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-batch4: ${name} is not set — run via "npm run test:roles".`)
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
    if (auErr || !authUser?.user?.email) throw new Error(`security-batch4: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-batch4: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-batch4: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-batch4: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

async function clientForAdminEmail(email: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('admin_users').select('auth_user_id').ilike('email', email).maybeSingle()
  if (error || !row) throw new Error(`security-batch4: admin_users "${email}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

// No-fleet QA vehicle with an always-active route, used to reproduce
// the "owner_name free-text field surfaces on a public search card"
// bug (L11) without touching any real operator's data.
const NOFLEET_VEHICLE_ID = '36d09b57-7365-4ad0-b174-40150b7442e0'
const NOFLEET_ROUTE_ID = 'b5a4182f-46fd-4277-a4bd-575bdb6c3d33'

test('L11: a vehicle whose owner_name looks like a phone number never surfaces it as the search card business name', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { data: before } = await admin.from('vehicles').select('owner_name').eq('id', NOFLEET_VEHICLE_ID).single()
  await admin.from('vehicles').update({ owner_name: '03001234567' }).eq('id', NOFLEET_VEHICLE_ID)
  try {
    const { data, error } = await rider.rpc('routes_to_destination', { p_city_name: 'Rawalpindi' })
    expect(error).toBeFalsy()
    const row = (data as Array<{ id: string; service_name: string }>).find((r) => r.id === NOFLEET_ROUTE_ID)
    expect(row).toBeTruthy()
    expect(row!.service_name).toBe('TEST-002')
    expect(row!.service_name).not.toBe('03001234567')
  } finally {
    await admin.from('vehicles').update({ owner_name: before!.owner_name }).eq('id', NOFLEET_VEHICLE_ID)
  }
})

// Peshawar-Karachi QA route: driver qadrivercoaster3 operates it,
// return_departure_time is real and non-null, used to reproduce the
// "return leg had no start-time cutoff at all" bug (L22).
const PK_ROUTE_PESHAWAR_KHI = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4'

test('L22: the return leg cannot be started more than 2 hours before its own return_departure_time', async () => {
  const driver = await clientForPortalUsername('qadrivercoaster3')
  const { data: before } = await admin.from('vehicle_routes').select('return_departure_time, return_days_of_week').eq('id', PK_ROUTE_PESHAWAR_KHI).single()

  // Dec 29 fix order, Part D ("L22 test failing: fix it or explain"):
  // this route's return_days_of_week is [1,3,5] (Mon/Wed/Fri) -- on
  // any other day, start_route_run's earlier "not scheduled to run
  // today" check rejects the call before ever reaching the return-
  // time cutoff this test exists to exercise, failing with the wrong
  // error on 4 of 7 days. Force today's own day-of-week into the
  // array for the duration of the test (same stash/restore pattern
  // already used for return_departure_time below) so this is
  // deterministic regardless of which day it actually runs.
  const todayDow = new Date().getUTCDay() // getDay()/getUTCDay() agree for a day-of-week integer; Postgres' dow is also UTC-independent (0=Sun..6=Sat)
  const forcedReturnDays = Array.from(new Set([...(before!.return_days_of_week as number[]), todayDow]))
  await admin.from('vehicle_routes').update({ return_days_of_week: forcedReturnDays }).eq('id', PK_ROUTE_PESHAWAR_KHI)

  // Push return_departure_time safely into the future (same calendar
  // day) so "now" is guaranteed more than 120 minutes early.
  const now = new Date()
  const minutesLeftToday = 24 * 60 - (now.getHours() * 60 + now.getMinutes())
  const offsetMinutes = Math.min(180, Math.max(121, minutesLeftToday - 10))
  const target = new Date(now.getTime() + offsetMinutes * 60_000)
  const farReturnTime = `${String(target.getHours()).padStart(2, '0')}:${String(target.getMinutes()).padStart(2, '0')}:00`
  await admin.from('vehicle_routes').update({ return_departure_time: farReturnTime }).eq('id', PK_ROUTE_PESHAWAR_KHI)

  // Record today's outbound run as already completed, as setup only
  // (a plain insert, not a real start_route_run/end_route_run call --
  // no ride-stake charge), so the function reaches the cutoff check
  // we're actually testing instead of rejecting on "finish the
  // outbound run first."
  const { data: syntheticRun } = await admin.from('route_runs')
    .insert({ route_id: PK_ROUTE_PESHAWAR_KHI, direction: 'outbound', started_at: new Date().toISOString(), ended_at: new Date().toISOString() })
    .select('id').single()

  try {
    const { error } = await driver.rpc('start_route_run', { p_route_id: PK_ROUTE_PESHAWAR_KHI, p_direction: 'return' })
    expect(error).toBeTruthy()
    expect(error?.message).toMatch(/too early to start the return/i)
  } finally {
    await admin.from('route_runs').delete().eq('id', syntheticRun!.id)
    await admin.from('vehicle_routes').update({ return_departure_time: before!.return_departure_time, return_days_of_week: before!.return_days_of_week }).eq('id', PK_ROUTE_PESHAWAR_KHI)
  }
})

// Retest 1.3, Dec 28: this route's days_of_week (outbound) is
// [0,2,4,6] and return_days_of_week is [1,3,5] -- start_route_run
// always checked days_of_week regardless of direction, so a real
// return-leg start on a return-only day (today, Monday) failed with
// "This route is not scheduled to run today", even though the route
// really does run its return leg today. No synthetic completed-
// outbound setup here on purpose -- today genuinely has no completed
// outbound run yet, so a correctly-passing day check should still
// stop one step later, on "finish today's departure run first",
// before the stake charge or any insert -- proving the day check
// itself let the call through without any live side effects to clean
// up. If this ever starts failing on a day that isn't in either
// days_of_week array, that's the test, not the route — rerun it on a
// day this route actually runs.
test('retest 1.3: a return-only scheduled day no longer fails start_route_run on "not scheduled to run today"', async () => {
  const driver = await clientForPortalUsername('qadrivercoaster3')
  const { error } = await driver.rpc('start_route_run', { p_route_id: PK_ROUTE_PESHAWAR_KHI, p_direction: 'return' })
  expect(error).toBeTruthy()
  expect(error?.message).not.toMatch(/not scheduled to run today/i)
  expect(error?.message).toMatch(/finish today.?s departure run/i)
})

// Retest 2.1, Dec 28: fleet_dashboard_summary (overview) and
// fleet_pl_report (reports) started out with the same profit formula
// (earnings - vehicle_expenses) but M7 (1233) fixed only
// fleet_pl_report to also subtract marketplace/staff commission and
// salary -- overview kept the old, overstated number ever since.
// qafleetowner2026 owns exactly one fleet (its vehicles are the real
// QA-BUS-01/02/03 fleet, not just their own single vehicle) and has
// no other own-vehicle or staff-of-another-fleet relationship
// (confirmed live) -- fleet_dashboard_summary's own-fleet UNION
// branch and fleet_pl_report's p_fleet_id loop both end up summing
// the exact same vehicle set, so the two totals are directly
// comparable. Any QA owner with a second fleet or an outside vehicle
// would make this assertion meaningless, not stricter.
const QA_SINGLE_FLEET_ID = '0ad2186e-6cd6-4369-81f2-74bda2d30558'

test('retest 2.1: fleet overview profit matches fleet reports profit for the same owner', async () => {
  const owner = await clientForPortalUsername('qafleetowner2026')
  const { data: overview, error: overviewErr } = await owner.rpc('fleet_dashboard_summary')
  const { data: report, error: reportErr } = await owner.rpc('fleet_pl_report', { p_fleet_id: QA_SINGLE_FLEET_ID })
  expect(overviewErr).toBeFalsy()
  expect(reportErr).toBeFalsy()
  expect((overview as { fleet_month_profit_pkr: number }).fleet_month_profit_pkr)
    .toBe((report as { fleet_month_profit_pkr: number }).fleet_month_profit_pkr)
  expect((overview as { fleet_today_profit_pkr: number }).fleet_today_profit_pkr)
    .toBe((report as { fleet_today_profit_pkr: number }).fleet_today_profit_pkr)
})

// Retest 2.5, Dec 28: "late trip (6h30m, not started) still sellable
// online." QA-BUS-03's route (PK_ROUTE_RWP_KHI) runs every day of the
// week and departs 08:00 -- today's outbound departure is hours past
// with no route_run at all (confirmed live), so place_ride_booking
// should now refuse a plain online booking (no board_stop_id, the
// normal "whole route" booking) for today on this route, regardless
// of the fact that no run has started. No board_stop_id is deliberate
// here -- the whole point of this fix is that picking (or not
// picking) a stop no longer matters once a trip is this late and
// never started.
const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de'

test('retest 2.5: a trip hours late with no route_run is no longer sellable online today', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const today = new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Karachi' })
  const { error } = await rider.rpc('place_ride_booking', {
    p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: today, p_seats: 1, p_method: 'pay_at_boarding', p_proof_url: null,
  })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/has not started and is past its \d+-minute selling window/i)
})

// Retest 2.8, Dec 28: "admin attention list shows phone number as
// name." H9 (1313) already fixed the general case; confirmed live
// that vehicle TEST-002 (owner_name = a bare phone number, no fleet,
// no linked driver) still slips through, because it's also a blocked
// (is_active = false) vehicle whose stale, never-cleaned route was
// never excluded from this list in the first place -- 1322 adds that
// exclusion. TEST-002's route departs 07:00 every day of the week, so
// it's always well past departure by the time this suite runs.
const TEST_002_VEHICLE_ID = '36d09b57-7365-4ad0-b174-40150b7442e0'

test('retest 2.8: a blocked vehicle\'s stale route no longer appears on the admin not-started-today list', async () => {
  const { data: vehicle } = await admin.from('vehicles').select('is_active').eq('id', TEST_002_VEHICLE_ID).single()
  expect(vehicle?.is_active, 'TEST-002 must stay blocked for this test to mean anything').toBe(false)

  const adminClient = await clientForAdminEmail('qa-admin-dhabpari@qa.dhabpari.local')
  const { data, error } = await adminClient.rpc('admin_routes_not_started_today')
  expect(error).toBeFalsy()
  const vehicleIds = (data as Array<{ vehicle_id: string }>).map((r) => r.vehicle_id)
  expect(vehicleIds).not.toContain(TEST_002_VEHICLE_ID)
})
