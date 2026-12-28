'use client'

// 2026-11-17: dedicated "Offers, services & amenities" screen (SAFAR
// reference's service-packages table). Frontend-only — reuses
// vehicle_routes' own service_class (883) column directly (that table
// is publicly readable, see 388's "public_read_vehicle_routes"
// policy), no new RPC.
//
// Part I, overnight order Dec 28: amenities moved off vehicle_routes
// (886, now dropped) onto vehicles' own has_ac/has_wifi/has_charging/
// has_toilet (1206) -- a fact about the physical bus, not any one
// route it runs, edited from Bus Management now instead of a route's
// own edit sheet under Routes.
//
// Deliberately does NOT include SAFAR's "offer rules"/redemption
// tracking (one-time free meal, return-journey discount, etc.) —
// nothing in this app tracks a redemption event anywhere, so this
// screen shows only what's real: which routes carry which named
// service class and which amenities, not a promotions engine that
// doesn't exist yet.

import { useEffect, useState } from 'react'
import { Sparkles } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { FleetPanel, FleetPanelHead, FleetStat, FleetStatusPill, FleetNoAccess } from '@/components/portal/FleetPanel'
import { RouteLabel } from '@/components/transport/RouteLabel'

const AMENITIES = ['has_ac', 'has_wifi', 'has_charging', 'has_toilet'] as const
const AMENITY_LABEL_KEY: Record<(typeof AMENITIES)[number], string> = {
  has_ac: 'bd.acLabel', has_wifi: 'bd.wifiLabel', has_charging: 'bd.chargingLabel', has_toilet: 'bd.toiletLabel',
}

interface RouteOffer {
  id: string; origin: string; destination: string; service_class: string | null
  fare_per_seat_pkr: number | null; is_active: boolean
  vehicle: { id: string; vehicle_number: string | null; vehicle_type: string | null; owner_name: string; has_ac: boolean; has_wifi: boolean; has_charging: boolean; has_toilet: boolean } | null
}

export default function FleetOffersPage() {
  const { t } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [staffRole, setStaffRole] = useState<string | null>(null)
  const [routes, setRoutes] = useState<RouteOffer[]>([])

  useEffect(() => {
    if (!user) return
    (async () => {
      const { data: mine } = await supabase.rpc('my_managed_fleet')
      const f = mine as { fleet_id: string; role?: string | null } | null
      setFleetId(f?.fleet_id ?? null)
      setStaffRole(f?.role ?? null)
      // 1.1, 2026-12-24: terminal staff could still open this page by
      // link and see every route's fare/amenities. Skip the data
      // entirely for this role.
      if (f && f.role !== 'terminal_staff') {
        // 2.2, 2026-12-24: fare_per_seat_pkr is the raw column -- stale
        // for terminal_zone/stop_pair routes, which real bookings never
        // actually charge off it. route_headline_fare_per_seat computes
        // the real end-to-end fare the same way a booking would.
        // C2, Dec 27 fix order: real bug found live — a route's own
        // is_active flag never followed its vehicle's. A retired test
        // vehicle (vehicles.is_active = false) with its route left at
        // true kept showing up here as if the fleet still ran it.
        const { data } = await supabase
          .from('vehicle_routes')
          .select('id, origin, destination, service_class, fare_per_seat_pkr:route_headline_fare_per_seat, is_active, vehicle:vehicles!inner(id, vehicle_number, vehicle_type, owner_name, fleet_id, is_active, has_ac, has_wifi, has_charging, has_toilet)')
          .eq('vehicle.fleet_id', f.fleet_id).eq('vehicle.is_active', true)
        setRoutes(((data ?? []) as unknown[]).map((r) => r as unknown as RouteOffer))
      }
      setLoading(false)
    })()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>
  if (staffRole === 'terminal_staff') return <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.terminalStaffNoOffersAccessHint')} backLabel={t('mv.backToBoardBtn')} />

  const activeRoutes = routes.filter((r) => r.is_active)
  const withClass = activeRoutes.filter((r) => r.service_class)
  // Counts distinct vehicles, not routes -- amenities live on the bus
  // now, so the same bus running two routes should only count once.
  const vehiclesSeen = new Map(activeRoutes.filter((r) => r.vehicle).map((r) => [r.vehicle!.id, r.vehicle!]))
  const amenityUsage = AMENITIES.map((a) => ({ key: a, count: Array.from(vehiclesSeen.values()).filter((v) => v[a]).length })).filter((x) => x.count > 0)

  return (
    <div className="flex flex-col gap-3">
      <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary flex items-center gap-2"><Sparkles size={19} /> {t('mv.offersHeading')}</h1>

      <div className="grid grid-cols-2 gap-2">
        <FleetStat label={t('mv.routesWithClassLabel')} icon={<Sparkles size={12} />} value={`${withClass.length} / ${activeRoutes.length}`} foot={t('mv.routesLabel')} />
        <FleetStat label={t('mv.amenitiesInUseLabel')} icon={<Sparkles size={12} />} value={amenityUsage.length} valueClassName="text-[#1e293b]" foot={t('mv.amenityTypesLabel')} />
      </div>

      {amenityUsage.length > 0 && (
        <FleetPanel>
          <FleetPanelHead icon={<Sparkles size={14} />} title={t('mv.amenitiesInUseLabel')} description={t('mv.amenitiesInUseDesc')} />
          <div className="flex flex-wrap gap-1.5 p-3.5">
            {amenityUsage.map((a) => (
              <span key={a.key} className="px-2.5 py-1 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[11.5px] font-semibold">
                {t(AMENITY_LABEL_KEY[a.key])} <span className="text-[#94a3b8] ltr-num">· {a.count}</span>
              </span>
            ))}
          </div>
        </FleetPanel>
      )}

      <FleetPanel>
        <FleetPanelHead icon={<Sparkles size={14} />} title={t('mv.servicePackagesHeading')} description={t('mv.servicePackagesDesc')}
          action={<FleetStatusPill tone="green">{activeRoutes.length} {t('mv.routesLabel')}</FleetStatusPill>} />
        {activeRoutes.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noFleetYetHint')}</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-start border-collapse">
              <thead>
                <tr className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] bg-[#F9F9F6] border-b border-[#f1f5f9]">
                  <th className="px-3.5 py-1.5 text-start whitespace-nowrap">{t('mv.vehicleColumnLabel')}</th>
                  <th className="px-3.5 py-1.5 text-start whitespace-nowrap">{t('mv.routeContextLabel')}</th>
                  <th className="px-3.5 py-1.5 text-start whitespace-nowrap">{t('mv.serviceClassLabel')}</th>
                  <th className="px-3.5 py-1.5 text-start whitespace-nowrap">{t('mv.amenitiesLabel')}</th>
                  <th className="px-3.5 py-1.5 text-end whitespace-nowrap">{t('mk.totalFareLabel')}</th>
                </tr>
              </thead>
              <tbody>
                {activeRoutes.map((r) => (
                  <tr key={r.id} className="border-t border-[#f1f5f9] align-top">
                    <td className="px-3.5 py-2.5">
                      <p className="font-sans text-[13px] font-extrabold text-[#1e293b] ltr-num whitespace-nowrap">{r.vehicle?.vehicle_number || r.vehicle?.vehicle_type || r.vehicle?.owner_name}</p>
                      <p className="font-sans text-[10.5px] text-[#94a3b8] whitespace-nowrap">{r.vehicle?.vehicle_type}</p>
                    </td>
                    <td className="px-3.5 py-2.5 font-sans text-[11.5px] text-[#64748b] whitespace-nowrap"><RouteLabel from={r.origin} to={r.destination} /></td>
                    <td className="px-3.5 py-2.5">
                      {r.service_class ? (
                        <span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10.5px] font-bold whitespace-nowrap">{t(`mv.serviceClass.${r.service_class}`)}</span>
                      ) : <span className="font-sans text-[11px] text-[#cbd5e1]">—</span>}
                    </td>
                    <td className="px-3.5 py-2.5">
                      <div className="flex flex-wrap gap-1">
                        {AMENITIES.filter((a) => r.vehicle?.[a]).length === 0 ? <span className="font-sans text-[11px] text-[#cbd5e1]">—</span> :
                          AMENITIES.filter((a) => r.vehicle?.[a]).map((a) => (
                            <span key={a} className="px-1.5 py-0.5 rounded-full bg-[#F9F9F6] text-[#64748b] font-sans text-[9.5px] font-bold whitespace-nowrap">{t(AMENITY_LABEL_KEY[a])}</span>
                          ))}
                      </div>
                    </td>
                    <td className="px-3.5 py-2.5 text-end font-sans text-[12px] font-semibold text-[#1e293b] whitespace-nowrap">
                      <span className="ltr-num">{r.fare_per_seat_pkr ? `₨${r.fare_per_seat_pkr.toLocaleString()}` : '—'}</span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </FleetPanel>

      <div className="bg-[#F9F9F6] border border-[#e5e2d0] rounded-xl p-3">
        <p className="font-sans text-[11px] text-[#64748b]">{t('mv.setClassAmenitiesHint')}</p>
      </div>
    </div>
  )
}
