'use client'

// Job 8, 2026-12-24: the real admin Transport overview — same shared
// design system proven on /admin/transport-preview with sample data
// (TransportShell, KpiCard, NeedsAttentionPanel, ResponsiveTable), now
// wired to real data.
//
// Dec-26 relayed order, Part 3: moved into admin/(dashboard) (this used
// to live outside it, full-bleed with TransportShell's own nav, same
// reasoning as transport-preview's own comment still describes) — a
// real user, mid-use, hit this and the fleet owner's dashboard back to
// back and couldn't tell which navigation was the real one. TransportShell
// is now passed embedded, so it keeps the .tr-shell tokens and this
// page's own TopBar but drops its own desktop aside/phone drawer/bottom
// nav — AdminSidebar (from the dashboard layout) is the one real nav now.
// transport-preview is untouched; it's sample data, not linked from
// anywhere, kept as the design system's own reference page.
//
// Every number here comes from an existing RPC or a table this admin's
// RLS already lets them read directly (admin_routes_not_started_today,
// admin_vehicle_documents, admin_recent_route_runs, and direct reads on
// fleets/vehicles/vehicle_routes/ride_bookings) — no new RPC written.
// One real gap found while building this: "unassigned drivers" (a
// genuine needs-attention category on the original preview's sample
// data) needs route_day_assignments, and that table's RLS only lets an
// admin read a row they personally manage as a vehicle keeper — there's
// no current_admin_permission('manage_parties') branch on it the way
// route_run_substitutions_read has. Reading it admin-wide would need a
// new RLS policy (a database change), so it's left out of this pass
// and reported rather than worked around.
//
// 2.8, Dec 24 review: this page's own "today's bookings" KPI/column
// only ever read ride_bookings, silently dropping manual_ride_bookings
// (counter/walk-up bookings) — so it undercounted against the fleet's
// own dashboard, whose fleet_departure_stats() RPC sums both tables.
// Fixed by reading manual_ride_bookings directly too (same RLS grant
// that already lets admin read ride_bookings) and combining them the
// same way fleet_departure_stats/fleet_collection_channels do. Added a
// Cash column using the exact same two-table sum as the fleet
// dashboard's own fleet_collection_channels() "gross today" figure,
// and widened the per-fleet Issues column to also count stale routes
// (it previously only counted doc alerts, while the page's own top
// KPI tile already combined both — an inconsistency within this same
// page, not just against the fleet side).

import { useEffect, useState } from 'react'
import { useRouter } from 'next/navigation'
import { Bus, Ticket, AlertTriangle, Route, ShieldAlert, FileWarning, Wallet } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { TransportShell } from '@/components/transport/TransportShell'
import { TransportTopBar } from '@/components/transport/TransportTopBar'
import { transportNavItems } from '@/components/transport/transportNav'
import { KpiCard, KpiCardSkeleton } from '@/components/transport/KpiCard'
import { NeedsAttentionPanel, type NeedsAttentionItem } from '@/components/transport/NeedsAttentionPanel'
import { ResponsiveTable, ResponsiveTableSkeleton, type ResponsiveTableColumn } from '@/components/transport/ResponsiveTable'
import { routeArrowText } from '@/components/transport/RouteLabel'

interface FleetRow { id: string; name: string }
interface VehicleRow { id: string; fleet_id: string | null; vehicle_type: string; vehicle_number: string | null; is_active: boolean }
interface RouteRow { id: string; vehicle_id: string; is_active: boolean }
interface BookingRow { id: string; route_id: string; total_amount_pkr: number }
interface StaleRoute { route_id: string; vehicle_id: string; origin: string; destination: string; departure_time: string; date: string; owner_name: string }
interface DocAlert { vehicle_id: string; document_type: string; expiry_date: string; status: 'expired' | 'expiring_soon' | 'valid' }
interface RouteRun { id: string; route_id: string; started_at: string; ended_at: string | null }
interface FleetTableRow { id: string; name: string; vehicleCount: number; activeRouteCount: number; bookingsToday: number; cashToday: number; openIssues: number }

function prettyRole(role: string) {
  return role.split('_').map((w) => w.charAt(0).toUpperCase() + w.slice(1)).join(' ')
}
function todayKarachi() {
  return new Date().toLocaleString('en-CA', { timeZone: 'Asia/Karachi' }).slice(0, 10)
}
function fmtPkr(n: number) { return Math.round(n).toLocaleString('en-US') }
function fmtTimeEn(t: string | null) {
  if (!t) return '—'
  const [h, m] = t.split(':')
  const hour = Number(h)
  const ampm = hour >= 12 ? 'PM' : 'AM'
  const h12 = hour % 12 === 0 ? 12 : hour % 12
  return `${h12}:${m} ${ampm}`
}
// H9, overnight order Dec 28: this alert only ever showed a bare
// time ("scheduled 8:00 AM"), ambiguous once viewed later the same
// day or from a stale fetch.
function fmtDateEn(d: string | null) {
  if (!d) return ''
  return new Date(d + 'T00:00:00').toLocaleDateString('en-US', { day: '2-digit', month: 'short' })
}

export default function AdminTransportOverviewPage() {
  const { t, isUrdu } = useLocale()
  const router = useRouter()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [authorized, setAuthorized] = useState<boolean | null>(null)
  const [adminName, setAdminName] = useState('')
  const [adminRole, setAdminRole] = useState('')

  const [fleets, setFleets] = useState<FleetRow[]>([])
  const [vehicles, setVehicles] = useState<VehicleRow[]>([])
  const [routes, setRoutes] = useState<RouteRow[]>([])
  const [bookings, setBookings] = useState<BookingRow[]>([])
  const [manualBookings, setManualBookings] = useState<BookingRow[]>([])
  // H6, overnight order Dec 28: cashToday used to come from a raw
  // ride_bookings/manual_ride_bookings reduce keyed on travel_date --
  // fleet_collection_channels (the fleet owner's own "today's gross
  // collections" figure, 1232) moved to the actual collection date
  // and a richer status/refund rule specifically because travel_date
  // made same-day reconciliation useless; this page's own figure
  // silently kept using the old approach, so it could disagree with
  // what a fleet owner sees for their own fleet on the same day.
  const [fleetCash, setFleetCash] = useState<Record<string, number>>({})
  const [staleRoutes, setStaleRoutes] = useState<StaleRoute[]>([])
  const [docAlerts, setDocAlerts] = useState<DocAlert[]>([])
  const [runningNow, setRunningNow] = useState<RouteRun[]>([])
  // Part E Stage E8, D8.1 (AD-1): spec's own KPI row splits فلیٹ/بسیں
  // into two counts and adds آج کمیشن -- both missing from this row's
  // original 5 tiles. Fleets/buses are plain counts of state already
  // loaded (fleets.length / vehicles.filter(is_active).length);
  // commission needed a new RPC (1408) since fleet_pl_report's own
  // figure is gated to that fleet's owner/accountant, not an admin.
  const [commissionToday, setCommissionToday] = useState(0)

  useEffect(() => {
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  const load = async () => {
    const { data: { user } } = await supabase.auth.getUser()
    if (user) {
      const { data: admin } = await supabase.from('admin_users').select('full_name, role').eq('auth_user_id', user.id).maybeSingle()
      setAdminName(admin?.full_name ?? '')
      setAdminRole(admin?.role ?? '')
    }

    const { data: canView } = await supabase.rpc('current_admin_permission', { perm: 'manage_parties' })
    setAuthorized(!!canView)
    if (!canView) { setLoading(false); return }

    const today = todayKarachi()
    const [
      { data: fleetsData }, { data: vehiclesData }, { data: routesData }, { data: bookingsData }, { data: manualBookingsData },
      { data: staleData }, { data: docsData }, { data: runsData },
    ] = await Promise.all([
      supabase.from('fleets').select('id, name').order('name'),
      supabase.rpc('admin_vehicles_list'),
      supabase.from('vehicle_routes').select('id, vehicle_id, is_active'),
      // Matches fleet_departure_stats' own row set for the bookings
      // COUNT specifically -- same two tables, same travel_date/status
      // filters, so "how many trips were booked for today" can't drift
      // from the fleet owner's own dashboard. Cash is a different
      // figure (see fleetCash below): it's keyed on when money actually
      // came in, not which day the trip is for.
      supabase.from('ride_bookings').select('id, route_id, total_amount_pkr').eq('travel_date', today).in('status', ['announced', 'confirmed']),
      supabase.from('manual_ride_bookings').select('id, route_id, total_amount_pkr').eq('travel_date', today).eq('status', 'confirmed'),
      supabase.rpc('admin_routes_not_started_today'),
      supabase.rpc('admin_vehicle_documents'),
      supabase.rpc('admin_recent_route_runs', { p_from: today, p_to: today }),
    ])

    setFleets((fleetsData ?? []) as FleetRow[])
    setVehicles((vehiclesData ?? []) as VehicleRow[])
    setRoutes((routesData ?? []) as RouteRow[])
    setBookings((bookingsData ?? []) as BookingRow[])
    setManualBookings((manualBookingsData ?? []) as BookingRow[])
    setStaleRoutes((staleData ?? []) as StaleRoute[])
    setDocAlerts(((docsData ?? []) as DocAlert[]).filter((d) => d.status !== 'valid'))
    setRunningNow(((runsData ?? []) as RouteRun[]).filter((r) => !r.ended_at))

    // H6, overnight order Dec 28: one RPC call per fleet, same canonical
    // source the fleet owner's own dashboard/cash/reports pages already
    // call -- see the fleetCash state comment above for why the old
    // raw-table reduce could disagree with it.
    const cashRows = await Promise.all(
      ((fleetsData ?? []) as FleetRow[]).map((f) => supabase.rpc('fleet_collection_channels', { p_fleet_id: f.id, p_date: today }))
    )
    const cashByFleet: Record<string, number> = {}
    ;((fleetsData ?? []) as FleetRow[]).forEach((f, i) => {
      const row = cashRows[i].data as { total_pkr: number } | null
      cashByFleet[f.id] = Number(row?.total_pkr ?? 0)
    })
    setFleetCash(cashByFleet)

    const { data: commissionData } = await supabase.rpc('admin_platform_commission_today')
    setCommissionToday(Number(commissionData ?? 0))

    setLoading(false)
  }

  const handleLogout = async () => {
    await supabase.auth.signOut()
    router.push('/admin/login')
  }

  const navItems = transportNavItems(t)

  if (loading || authorized === null) {
    return (
      <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
        <TransportTopBar title={t('ato.pageHeading')} />
        <main className="p-4 md:p-6 max-w-[1100px] mx-auto space-y-6" dir={isUrdu ? 'rtl' : 'ltr'}>
          <div className="grid grid-cols-2 md:grid-cols-5 gap-3">
            <KpiCardSkeleton /><KpiCardSkeleton /><KpiCardSkeleton /><KpiCardSkeleton /><KpiCardSkeleton />
          </div>
          <ResponsiveTableSkeleton rows={3} />
        </main>
      </TransportShell>
    )
  }

  if (!authorized) {
    return (
      <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
        <TransportTopBar title={t('ato.pageHeading')} />
        <main className="p-4 md:p-6 max-w-[1100px] mx-auto" dir={isUrdu ? 'rtl' : 'ltr'}>
          <p className="font-sans tr-text-body text-center py-10" style={{ color: 'var(--color-tr-text-muted)' }}>{t('ato.notAuthorizedHint')}</p>
        </main>
      </TransportShell>
    )
  }

  const vehicleIdToFleetId = new Map(vehicles.map((v) => [v.id, v.fleet_id]))
  const routeIdToVehicleId = new Map(routes.map((r) => [r.id, r.vehicle_id]))

  const needsAttention: NeedsAttentionItem[] = [
    ...docAlerts.map((d) => {
      const v = vehicles.find((x) => x.id === d.vehicle_id)
      const label = v?.vehicle_number || v?.vehicle_type || '—'
      const expired = d.status === 'expired'
      return {
        id: `doc-${d.vehicle_id}-${d.document_type}`,
        icon: FileWarning,
        // H9, overnight order Dec 28: {doc} spliced in the raw internal
        // key (e.g. "fitness_certificate") -- mv.docType.* already maps
        // every one of the 4 possible document_type values to a real
        // display name, used elsewhere (my-vehicle/documents) but never
        // here.
        text: (expired ? t('ato.docExpiredText') : t('ato.docExpiringText')).replace('{vehicle}', label).replace('{doc}', t(`mv.docType.${d.document_type}`)),
        href: `/admin/vehicles?vehicle=${d.vehicle_id}`,
        tone: (expired ? 'error' : 'warning') as 'error' | 'warning',
      }
    }),
    ...staleRoutes.map((s) => ({
      id: `stale-${s.route_id}`,
      icon: ShieldAlert,
      text: t('ato.staleRouteText').replace('{route}', routeArrowText(s.origin, s.destination)).replace('{owner}', s.owner_name).replace('{time}', fmtTimeEn(s.departure_time)).replace('{date}', fmtDateEn(s.date)),
      // 2.5, Dec 24 review: a route that never ran has no run row, so
      // /admin/trip-history (a past-runs list, no filter support
      // anyway) was the wrong destination -- the per-vehicle panel can
      // actually show and act on this route.
      href: `/admin/vehicles?vehicle=${s.vehicle_id}`,
      tone: 'warning' as const,
    })),
  ]

  const fleetRows: FleetTableRow[] = fleets.map((f) => {
    const fleetVehicleIds = new Set(vehicles.filter((v) => v.fleet_id === f.id).map((v) => v.id))
    // 2.7, retest Dec 28: this card counted every vehicle ever assigned
    // to the fleet (blocked/retired included), while the owner's own
    // dashboard (fleet_pl_report, fleet_dashboard_summary) only ever
    // sums is_active vehicles -- same fleet, two different "vehicle
    // count" definitions. Match the owner's convention here too; the
    // other per-fleet figures below (bookings/issues) still use the
    // full fleetVehicleIds set on purpose, since a now-inactive
    // vehicle's past booking or still-open doc alert is real history.
    const activeVehicleCount = vehicles.filter((v) => v.fleet_id === f.id && v.is_active).length
    const activeRouteCount = routes.filter((r) => r.is_active && fleetVehicleIds.has(r.vehicle_id)).length
    const fleetBookings = bookings.filter((b) => fleetVehicleIds.has(routeIdToVehicleId.get(b.route_id) ?? ''))
    const fleetManualBookings = manualBookings.filter((b) => fleetVehicleIds.has(routeIdToVehicleId.get(b.route_id) ?? ''))
    const bookingsToday = fleetBookings.length + fleetManualBookings.length
    const cashToday = fleetCash[f.id] ?? 0
    const openIssues = docAlerts.filter((d) => fleetVehicleIds.has(d.vehicle_id)).length
      + staleRoutes.filter((s) => fleetVehicleIds.has(s.vehicle_id)).length
    return { id: f.id, name: f.name, vehicleCount: activeVehicleCount, activeRouteCount, bookingsToday, cashToday, openIssues }
  })

  const fleetColumns: ResponsiveTableColumn<FleetTableRow>[] = [
    { key: 'name', label: t('ato.fleetColumnLabel'), isTitle: true, render: (r) => <span className="font-bold truncate">{r.name}</span> },
    { key: 'vehicles', label: t('ato.vehiclesColumnLabel'), render: (r) => <span className="ltr-num">{r.vehicleCount}</span> },
    { key: 'routes', label: t('ato.activeRoutesColumnLabel'), render: (r) => <span className="ltr-num">{r.activeRouteCount}</span> },
    { key: 'bookings', label: t('ato.bookingsColumnLabel'), render: (r) => <span className="ltr-num">{r.bookingsToday}</span> },
    { key: 'cash', label: t('ato.cashColumnLabel'), render: (r) => <span className="ltr-num">₨{fmtPkr(r.cashToday)}</span> },
    {
      key: 'issues',
      label: t('ato.issuesColumnLabel'),
      render: (r) => <span className={r.openIssues > 0 ? 'status-pill status-pill-warning' : 'status-pill status-pill-success'}>{r.openIssues}</span>,
    },
  ]

  return (
    <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
      <TransportTopBar title={t('ato.pageHeading')} />
      <main className="p-4 md:p-6 max-w-[1100px] mx-auto space-y-6" dir={isUrdu ? 'rtl' : 'ltr'}>
        <section className="grid grid-cols-2 md:grid-cols-4 gap-3">
          <KpiCard label={t('ato.kpiFleetsLabel')} value={String(fleets.length)} icon={Route} tone="accent" />
          <KpiCard label={t('ato.kpiBusesLabel')} value={String(vehicles.filter((v) => v.is_active).length)} icon={Bus} />
          <KpiCard label={t('ato.kpiRunningNowLabel')} value={String(runningNow.length)} icon={Bus} />
          <KpiCard label={t('ato.kpiBookingsTodayLabel')} value={String(bookings.length + manualBookings.length)} icon={Ticket} />
          <KpiCard label={t('ato.kpiCashTodayLabel')} value={`₨${fmtPkr(Object.values(fleetCash).reduce((sum, n) => sum + n, 0))}`} icon={Wallet} />
          <KpiCard label={t('ato.kpiCommissionTodayLabel')} value={`₨${fmtPkr(commissionToday)}`} icon={Wallet} />
          <KpiCard label={t('ato.kpiOpenIssuesLabel')} value={String(staleRoutes.length + docAlerts.length)} icon={AlertTriangle} tone={staleRoutes.length + docAlerts.length > 0 ? 'warning' : 'default'} />
        </section>

        {needsAttention.length > 0 && (
          <section className="space-y-2">
            <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>{t('ato.needsAttentionHeading')}</h2>
            <NeedsAttentionPanel items={needsAttention} />
          </section>
        )}

        <section className="space-y-2">
          <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>{t('ato.fleetsTableHeading')}</h2>
          <ResponsiveTable columns={fleetColumns} rows={fleetRows} rowKey={(r) => r.id} emptyMessage={t('ato.noFleetsHint')} />
        </section>
      </main>
    </TransportShell>
  )
}
