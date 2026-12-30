'use client'

// Part E Stage E8, D8.2 (AD-2, Dec 28 design order): "table with photo,
// plate, fleet, kind filter (bus/coaster only by default), driver, last
// GPS, documents pill, status; row menu: دیکھیں، بلاک کریں (confirm
// sheet with reason). Delete only in the bus page's menu with typed
// plate."
//
// Every column here comes from a function that already existed before
// this page did: admin_vehicles_list() (1218, already gives
// vehicle_number/vehicle_type/model/fleet_id/is_active/current_lat/lng/
// current_location_updated_at), admin_vehicle_documents() (1143, used
// by the Overview page's own needs-attention list), vehicle_cover_photos()
// (1206, batch lookup the public bus-browse page already uses), and
// admin_toggle_vehicle_active() (1323, the real block/unblock path,
// booked-seats-aware). Only admin_vehicle_drivers() (1409) is new --
// driver name was the one field none of the above already carried.
//
// "Delete... typed plate" is BusDetailView's own more-menu action
// (D6.3/D6.4), gated to canEdit -- the admin's read-only bus page
// passes canEdit={false}, so that control doesn't reach an admin at
// all right now. Giving an admin real delete authority over someone
// else's bus is a bigger, separate decision (a new gate, not just a
// prop flip) -- left out of this pass and disclosed rather than
// quietly bolted on here.
//
// "Confirm sheet with reason" -- admin_toggle_vehicle_active's block
// path already writes a reason to audit_log, but it's hardcoded
// ('Blocked by admin'), with no free-text param to carry an admin's
// own wording. Widening that is a backend signature change beyond
// this table's own scope; the confirm sheet here is a plain yes/no
// for now, not a fake text box that would go nowhere.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { Eye, Ban, CheckCircle2 } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { TransportShell } from '@/components/transport/TransportShell'
import { TransportTopBar } from '@/components/transport/TransportTopBar'
import { ResponsiveTable, ResponsiveTableSkeleton, type ResponsiveTableColumn } from '@/components/transport/ResponsiveTable'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { transportNavItems } from '@/components/transport/transportNav'

interface VehicleRow {
  id: string; vehicle_number: string | null; vehicle_type: string; model: string | null
  fleet_id: string | null; is_active: boolean
  current_lat: number | null; current_lng: number | null; current_location_updated_at: string | null
}
interface FleetRow { id: string; name: string }
interface DocAlert { vehicle_id: string; status: 'expired' | 'expiring_soon' | 'valid' }

function prettyRole(role: string) {
  return role.split('_').map((w) => w.charAt(0).toUpperCase() + w.slice(1)).join(' ')
}
function timeAgo(iso: string | null, t: (k: string) => string): string {
  if (!iso) return '—'
  const mins = Math.round((Date.now() - new Date(iso).getTime()) / 60000)
  if (mins < 1) return t('atb.justNowLabel')
  if (mins < 60) return `${mins}${t('atb.minutesAgoSuffix')}`
  const hours = Math.round(mins / 60)
  if (hours < 24) return `${hours}${t('atb.hoursAgoSuffix')}`
  return `${Math.round(hours / 24)}${t('atb.daysAgoSuffix')}`
}

export default function AdminTransportBusesPage() {
  const { t, isUrdu } = useLocale()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [authorized, setAuthorized] = useState<boolean | null>(null)
  const [adminName, setAdminName] = useState('')
  const [adminRole, setAdminRole] = useState('')

  const [vehicles, setVehicles] = useState<VehicleRow[]>([])
  const [fleets, setFleets] = useState<FleetRow[]>([])
  const [drivers, setDrivers] = useState<Record<string, string>>({})
  const [docAlerts, setDocAlerts] = useState<DocAlert[]>([])
  const [coverPhotos, setCoverPhotos] = useState<Record<string, string>>({})
  const [search, setSearch] = useState('')
  const [kindFilter, setKindFilter] = useState<'bus_coaster' | 'all'>('bus_coaster')
  const [blocking, setBlocking] = useState<VehicleRow | null>(null)
  const [busyId, setBusyId] = useState<string | null>(null)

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

    const [{ data: vehiclesData }, { data: fleetsData }, { data: driversData }, { data: docsData }] = await Promise.all([
      supabase.rpc('admin_vehicles_list'),
      supabase.from('fleets').select('id, name').order('name'),
      supabase.rpc('admin_vehicle_drivers'),
      supabase.rpc('admin_vehicle_documents'),
    ])

    const vRows = (vehiclesData ?? []) as VehicleRow[]
    setVehicles(vRows)
    setFleets((fleetsData ?? []) as FleetRow[])
    setDrivers(Object.fromEntries(((driversData ?? []) as { vehicle_id: string; driver_name: string }[]).map((d) => [d.vehicle_id, d.driver_name])))
    setDocAlerts((docsData ?? []) as DocAlert[])

    const ids = vRows.map((v) => v.id)
    if (ids.length > 0) {
      const { data: photos } = await supabase.rpc('vehicle_cover_photos', { p_vehicle_ids: ids })
      const paths = (photos ?? {}) as Record<string, string>
      const urls: Record<string, string> = {}
      for (const [vid, path] of Object.entries(paths)) {
        urls[vid] = supabase.storage.from('images').getPublicUrl(path).data.publicUrl
      }
      setCoverPhotos(urls)
    }

    setLoading(false)
  }

  const handleLogout = async () => {
    await supabase.auth.signOut()
    window.location.href = '/admin/login'
  }

  const confirmBlock = async () => {
    if (!blocking) return
    setBusyId(blocking.id)
    const { error } = await supabase.rpc('admin_toggle_vehicle_active', { p_vehicle_id: blocking.id })
    setBusyId(null)
    setBlocking(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(blocking.is_active ? t('atb.blockedToast') : t('atb.unblockedToast'))
    load()
  }

  const toggleUnblock = async (v: VehicleRow) => {
    setBusyId(v.id)
    const { error } = await supabase.rpc('admin_toggle_vehicle_active', { p_vehicle_id: v.id })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('atb.unblockedToast'))
    load()
  }

  const navItems = transportNavItems(t)

  if (loading || authorized === null) {
    return (
      <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
        <TransportTopBar title={t('atb.pageHeading')} />
        <main className="p-4 md:p-6 max-w-[1100px] mx-auto" dir={isUrdu ? 'rtl' : 'ltr'}>
          <ResponsiveTableSkeleton rows={5} />
        </main>
      </TransportShell>
    )
  }

  if (!authorized) {
    return (
      <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
        <TransportTopBar title={t('atb.pageHeading')} />
        <main className="p-4 md:p-6 max-w-[1100px] mx-auto" dir={isUrdu ? 'rtl' : 'ltr'}>
          <p className="font-sans tr-text-body text-center py-10" style={{ color: 'var(--color-tr-text-muted)' }}>{t('ato.notAuthorizedHint')}</p>
        </main>
      </TransportShell>
    )
  }

  const fleetName = new Map(fleets.map((f) => [f.id, f.name]))
  const worstDoc = new Map<string, 'expired' | 'expiring_soon' | 'valid'>()
  for (const d of docAlerts) {
    const cur = worstDoc.get(d.vehicle_id)
    if (d.status === 'expired' || (d.status === 'expiring_soon' && cur !== 'expired')) worstDoc.set(d.vehicle_id, d.status)
    else if (!cur) worstDoc.set(d.vehicle_id, d.status)
  }

  const filtered = vehicles
    .filter((v) => kindFilter === 'all' || v.vehicle_type === 'Bus' || v.vehicle_type === 'Coaster')
    .filter((v) => !search.trim() || (v.vehicle_number ?? '').toLowerCase().includes(search.trim().toLowerCase()) || (v.model ?? '').toLowerCase().includes(search.trim().toLowerCase()))

  const columns: ResponsiveTableColumn<VehicleRow>[] = [
    {
      key: 'photo', label: '', render: (v) => coverPhotos[v.id]
        ? <img src={coverPhotos[v.id]} alt="" className="w-10 h-10 rounded-lg object-cover" />
        : <div className="w-10 h-10 rounded-lg bg-[var(--color-tr-border)]" />,
    },
    { key: 'plate', label: t('atb.plateColumnLabel'), isTitle: true, render: (v) => <span className="font-bold ltr-num">{v.vehicle_number || '—'}</span> },
    { key: 'fleet', label: t('atb.fleetColumnLabel'), render: (v) => <span className="truncate">{v.fleet_id ? (fleetName.get(v.fleet_id) ?? '—') : '—'}</span> },
    { key: 'driver', label: t('atb.driverColumnLabel'), render: (v) => <span className="truncate">{drivers[v.id] ?? t('atb.noDriverLabel')}</span> },
    { key: 'gps', label: t('atb.lastGpsColumnLabel'), render: (v) => <span className="ltr-num">{timeAgo(v.current_location_updated_at, t)}</span> },
    {
      key: 'docs', label: t('atb.documentsColumnLabel'), render: (v) => {
        const status = worstDoc.get(v.id)
        if (!status) return <span className="status-pill status-pill-neutral">{t('atb.noDocsLabel')}</span>
        return <span className={`status-pill ${status === 'expired' ? 'status-pill-error' : status === 'expiring_soon' ? 'status-pill-warning' : 'status-pill-success'}`}>
          {status === 'expired' ? t('mv.docStatusExpired') : status === 'expiring_soon' ? t('mv.docStatusExpiringSoon') : t('mv.docStatusValid')}
        </span>
      },
    },
    {
      key: 'status', label: t('atb.statusColumnLabel'),
      render: (v) => <span className={`status-pill ${v.is_active ? 'status-pill-success' : 'status-pill-error'}`}>{v.is_active ? t('atb.activeStatusLabel') : t('atb.blockedStatusLabel')}</span>,
    },
    {
      key: 'actions', label: '', render: (v) => (
        <div className="flex items-center gap-2">
          <Link href={`/admin/fleet-map/bus/${v.id}`} aria-label={t('atb.viewBtn')} className="p-1.5 rounded-lg" style={{ color: 'var(--color-tr-text-muted)' }}><Eye size={16} /></Link>
          {v.is_active ? (
            <button onClick={() => setBlocking(v)} disabled={busyId === v.id} aria-label={t('atb.blockBtn')} className="p-1.5 rounded-lg cursor-pointer disabled:opacity-50 text-red-600"><Ban size={16} /></button>
          ) : (
            <button onClick={() => toggleUnblock(v)} disabled={busyId === v.id} aria-label={t('atb.unblockBtn')} className="p-1.5 rounded-lg cursor-pointer disabled:opacity-50 text-[#166534]"><CheckCircle2 size={16} /></button>
          )}
        </div>
      ),
    },
  ]

  return (
    <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
      <TransportTopBar title={t('atb.pageHeading')} search={{ value: search, onChange: setSearch, placeholder: t('atb.searchPlaceholder') }} />
      <main className="p-4 md:p-6 max-w-[1100px] mx-auto space-y-4" dir={isUrdu ? 'rtl' : 'ltr'}>
        <div className="flex gap-1.5 md:hidden">
          <input value={search} onChange={(e) => setSearch(e.target.value)} placeholder={t('atb.searchPlaceholder')}
            className="flex-1 px-3 py-2 rounded-lg border font-sans tr-text-body" style={{ borderColor: 'var(--color-tr-border)' }} />
        </div>
        <div className="flex gap-2">
          {(['bus_coaster', 'all'] as const).map((k) => (
            <button key={k} onClick={() => setKindFilter(k)}
              className={`px-3 py-1.5 rounded-full font-sans tr-text-label font-bold cursor-pointer ${kindFilter === k ? 'bg-[var(--color-tr-accent)] text-white' : ''}`}
              style={kindFilter !== k ? { border: '1px solid var(--color-tr-border)', color: 'var(--color-tr-text-muted)' } : undefined}>
              {k === 'bus_coaster' ? t('atb.kindFilterBusCoaster') : t('atb.kindFilterAll')}
            </button>
          ))}
        </div>
        <ResponsiveTable columns={columns} rows={filtered} rowKey={(v) => v.id} emptyMessage={t('atb.noVehiclesHint')} />
      </main>

      <ConfirmDialog open={!!blocking} title={blocking?.vehicle_number ?? t('action.confirm')} message={t('atb.confirmBlockHint')}
        confirmLabel={t('atb.blockBtn')} onConfirm={confirmBlock} onCancel={() => setBlocking(null)} />
    </TransportShell>
  )
}
