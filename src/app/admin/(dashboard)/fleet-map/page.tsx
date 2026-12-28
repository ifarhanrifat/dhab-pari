'use client'

// Dec 24 review, Plan 4, item 4.2: "A live map that always shows the
// fleet." admin_fleet_locations_guarded() only ever returned a GPS
// ping from the last 5 minutes -- with no bus moving, this page was
// simply empty, and a near-identical map sat on marketplace-overview
// too (that one now links here instead of rendering its own). The new
// admin_fleet_live_map() RPC (1181) always returns every active bus,
// at its last known position (falling back to the route's own origin
// point if a vehicle has never once transmitted GPS), colored by
// state. Tapping a pin opens the one bus page (4.3, same migration
// batch, fleet_bus_detail()).

import { useEffect, useState } from 'react'
import dynamic from 'next/dynamic'
import { createClient } from '@/lib/supabase/client'
import { Radio } from 'lucide-react'
import { useSystemAccess } from '@/hooks/useSystemAccess'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import type { MapPin } from '@/components/shared/LeafletMap'
import { RouteLabel } from '@/components/transport/RouteLabel'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

interface FleetMapRow {
  vehicle_id: string; owner_name: string; vehicle_number: string | null; vehicle_type: string
  fleet_id: string; fleet_name: string
  route_id: string | null; origin: string | null; destination: string | null
  lat: number | null; lng: number | null; last_seen_at: string | null; delay_minutes: number | null
  state: 'closed' | 'moving' | 'late' | 'at_terminal' | 'offline'
}

const STATE_COLOR: Record<FleetMapRow['state'], string> = {
  moving: '#166534', late: '#b45309', at_terminal: '#0369a1', offline: '#6b7280', closed: '#9ca3af',
}

function fmtPKT(iso: string | null) {
  if (!iso) return null
  return new Date(iso).toLocaleString('en-US', { timeZone: 'Asia/Karachi', hour: '2-digit', minute: '2-digit', day: '2-digit', month: 'short' })
}

export default function AdminFleetMapPage() {
  const { t } = useLocale()
  const access = useSystemAccess()
  const supabase = createClient()

  const [rows, setRows] = useState<FleetMapRow[]>([])
  const [loading, setLoading] = useState(true)

  const load = async () => {
    const { data } = await supabase.rpc('admin_fleet_live_map')
    setRows((data ?? []) as FleetMapRow[])
    setLoading(false)
  }
  useEffect(() => {
    load()
    const id = setInterval(load, 15000)
    return () => clearInterval(id)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  if (access.loading) return <div className="text-center py-12 text-dp-on-surface-variant font-sans"><LoadingDots /></div>
  if (!access.canDonorsProjects) {
    return <div className="bg-white rounded-lg border border-dp-outline-variant p-8 text-center"><p className="font-sans text-[14px] text-dp-on-surface-variant">{t('fm.noAccessMessage')}</p></div>
  }

  const withPosition = rows.filter((r) => r.lat != null && r.lng != null)
  const mapPins: MapPin[] = withPosition.map((r) => ({
    lat: r.lat as number, lng: r.lng as number, emoji: '🚌', color: STATE_COLOR[r.state],
    popupHtml: `<strong>${r.owner_name}</strong> · ${r.vehicle_number ?? r.vehicle_type}<br/>${r.origin ?? ''}${r.origin ? ' → ' : ''}${r.destination ?? ''}<br/>${t('fm.state.' + r.state)}${r.last_seen_at ? ' · ' + fmtPKT(r.last_seen_at) : ''}<br/><a href="/admin/fleet-map/bus/${r.vehicle_id}" style="color:#0369a1;font-weight:600">${t('fm.viewBusLink')} →</a>`,
  }))

  return (
    <div className="shop-ink-theme">
      <div className="mb-6">
        <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2"><Radio size={15} /> {t('fm.pageTitle')}</h1>
        <p className="font-sans text-[13.5px] text-dp-on-surface-variant mt-1">{t('fm.pageSubtitle')}</p>
      </div>

      {loading ? (
        <p className="font-sans text-[13.5px] text-dp-on-surface-variant"><LoadingDots /></p>
      ) : rows.length === 0 ? (
        <p className="font-sans text-[13.5px] text-dp-on-surface-variant">{t('fm.noVehiclesLive')}</p>
      ) : (
        <>
          <LeafletMap pins={mapPins} height={420} className="rounded-lg border border-dp-outline-variant mb-4" />
          <div className="flex items-center gap-4 mb-3 flex-wrap">
            {(['moving', 'late', 'at_terminal', 'offline'] as const).map((s) => (
              <span key={s} className="flex items-center gap-1.5 font-sans text-[12px] text-dp-on-surface-variant">
                <span className="w-2.5 h-2.5 rounded-full inline-block" style={{ background: STATE_COLOR[s] }} /> {t('fm.state.' + s)}
              </span>
            ))}
          </div>
          <div className="space-y-2">
            {rows.map((r) => (
              <a key={r.vehicle_id} href={`/admin/fleet-map/bus/${r.vehicle_id}`} className="block bg-white border border-dp-outline-variant rounded-lg p-3.5 hover:border-dp-secondary transition-colors">
                <div className="flex items-center justify-between gap-3">
                  <div className="min-w-0">
                    <p className="font-sans text-[13.5px] font-semibold text-dp-on-surface truncate">
                      {r.owner_name} <span className="font-normal text-dp-on-surface-variant">· {r.vehicle_number ?? r.vehicle_type}</span>
                    </p>
                    <p className="font-sans text-[12px] text-dp-on-surface-variant truncate">{r.fleet_name} · <RouteLabel from={r.origin ?? ''} to={r.destination ?? ''} /></p>
                    <p className="font-sans text-[11px] text-dp-on-surface-variant">
                      {r.last_seen_at ? `${t('fm.lastPing')}: ${fmtPKT(r.last_seen_at)}` : t('fm.neverSeen')}
                    </p>
                  </div>
                  <span className="shrink-0 px-2.5 py-1 rounded-full font-sans text-[11px] font-bold text-white" style={{ background: STATE_COLOR[r.state] }}>
                    {t('fm.state.' + r.state)}
                  </span>
                </div>
              </a>
            ))}
          </div>
        </>
      )}
    </div>
  )
}
