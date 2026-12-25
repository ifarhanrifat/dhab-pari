'use client'

// Dec 24 review, Plan 4, item 4.3: "A page for each bus." One shared
// view, embedded by both the admin shell (/admin/fleet-map/bus/[id])
// and the fleet owner/manager shell (/portal/fleet/bus/[id]) -- the
// review explicitly asked for the same page to work "for owner, fleet
// manager, AND admin" rather than three separate screens. Authorization
// itself lives entirely in fleet_bus_detail() (can_manage_vehicle OR
// admin manage_parties) -- this component just renders whatever it's
// allowed to see; a caller who isn't allowed gets the RPC's own
// "Not authorized"/"You do not manage this vehicle" error.

import { useEffect, useState } from 'react'
import dynamic from 'next/dynamic'
import { Bus, Camera, Fuel, Gauge, History, Phone, Receipt, User, Wallet, Wrench } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { MultiImageUpload } from '@/components/admin/MultiImageUpload'
import type { MapPin } from '@/components/shared/LeafletMap'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

interface BusDetail {
  vehicle: {
    id: string; vehicle_number: string | null; vehicle_type: string; model: string | null; color: string | null
    total_seats: number | null; has_ac: boolean | null; is_sleeper: boolean | null; is_electric: boolean | null
    owner_name: string; owner_mobile: string | null; photo_urls: string[]; fleet_id: string; fleet_name: string
  }
  route: { id: string; origin: string; destination: string; departure_time: string | null; is_active: boolean } | null
  today: { state: string; delay_minutes: number | null; not_run: boolean; not_run_reason: string | null; started_at: string | null; ended_at: string | null } | null
  live_position: { lat: number; lng: number; updated_at: string } | null
  driver: { name: string | null; mobile: string | null } | null
  documents: { document_type: string; expiry_date: string; file_url: string | null; days_remaining: number; status: 'expired' | 'expiring_soon' | 'valid' }[]
  trip_history: { direction: string; started_at: string; ended_at: string | null }[]
  fuel_log: { odometer_km: number | null; litres: number | null; rate_pkr: number | null; total_pkr: number; created_at: string }[]
  repairs: { amount_pkr: number; note: string | null; expense_date: string }[]
  income: { wallet_balance_pkr: number; commission_owed_pkr: number }
}

function fmtPKT(iso: string | null, opts: Intl.DateTimeFormatOptions = { hour: '2-digit', minute: '2-digit', day: '2-digit', month: 'short' }) {
  if (!iso) return null
  return new Date(iso).toLocaleString('en-US', { timeZone: 'Asia/Karachi', ...opts })
}
function fmtPkr(n: number) { return `₨${Math.round(n).toLocaleString()}` }

const DOC_STATUS_COLOR: Record<string, string> = { expired: '#b91c1c', expiring_soon: '#b45309', valid: '#166534' }

export function BusDetailView({ vehicleId, canEdit, backHref, backLabel }: { vehicleId: string; canEdit: boolean; backHref: string; backLabel: string }) {
  const { t } = useLocale()
  const supabase = createClient()
  const [detail, setDetail] = useState<BusDetail | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [savingPhotos, setSavingPhotos] = useState(false)

  const load = async () => {
    const { data, error: err } = await supabase.rpc('fleet_bus_detail', { p_vehicle_id: vehicleId })
    if (err) { setError(err.message); setLoading(false); return }
    setDetail(data as BusDetail)
    setLoading(false)
  }
  useEffect(() => { load() }, [vehicleId]) // eslint-disable-line react-hooks/exhaustive-deps

  const savePhotos = async (urls: string[]) => {
    setSavingPhotos(true)
    await supabase.rpc('set_vehicle_photos', { p_vehicle_id: vehicleId, p_photo_urls: urls })
    setDetail((d) => (d ? { ...d, vehicle: { ...d.vehicle, photo_urls: urls } } : d))
    setSavingPhotos(false)
  }

  if (loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (error || !detail) {
    return <div className="bg-white rounded-lg border border-dp-outline-variant p-8 text-center"><p className="font-sans text-[14px] text-dp-on-surface-variant">{error ?? t('bd.notFound')}</p></div>
  }

  const { vehicle: v, route, today, live_position, driver, documents, trip_history, fuel_log, repairs, income } = detail
  const mapPins: MapPin[] = live_position ? [{ lat: live_position.lat, lng: live_position.lng, emoji: '🚌', color: '#166534' }] : []

  return (
    <div className="shop-ink-theme max-w-3xl">
      <a href={backHref} className="font-sans text-[12.5px] text-dp-secondary font-semibold mb-3 inline-block">← {backLabel}</a>

      <div className="flex items-center gap-2.5 mb-5">
        <span className="w-10 h-10 rounded-xl bg-dp-secondary-container/50 text-dp-secondary flex items-center justify-center shrink-0"><Bus size={18} /></span>
        <div className="min-w-0">
          <h1 className="font-heading text-[18px] font-bold text-dp-primary truncate">{v.vehicle_number ?? v.vehicle_type}</h1>
          <p className="font-sans text-[12.5px] text-dp-on-surface-variant truncate">{v.fleet_name} · {v.owner_name}{v.model ? ` · ${v.model}` : ''}{v.color ? ` · ${v.color}` : ''}</p>
        </div>
      </div>

      {/* Photos */}
      <section className="mb-5">
        <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2 flex items-center gap-1.5"><Camera size={13} /> {t('bd.photosHeading')}</h2>
        {canEdit ? (
          <MultiImageUpload bucket="images" onUpload={savePhotos} currentUrls={v.photo_urls} label={t('bd.photosHeading')} max={8} />
        ) : v.photo_urls.length === 0 ? (
          <p className="font-sans text-[13px] text-dp-on-surface-variant">{t('bd.noPhotos')}</p>
        ) : (
          <div className="grid grid-cols-3 gap-2">
            {v.photo_urls.map((url, i) => (
              <img key={i} src={url} alt="" className="aspect-square object-cover rounded-lg border border-dp-outline-variant" />
            ))}
          </div>
        )}
        {savingPhotos && <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('bd.savingPhotos')}</p>}
      </section>

      {/* Seats / amenities */}
      <section className="mb-5 bg-white border border-dp-outline-variant rounded-xl p-3.5">
        <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2 flex items-center gap-1.5"><Gauge size={13} /> {t('bd.amenitiesHeading')}</h2>
        <div className="flex flex-wrap gap-1.5">
          {v.total_seats != null && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{v.total_seats} {t('bd.seatsLabel')}</span>}
          {v.has_ac && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.acLabel')}</span>}
          {v.is_sleeper && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.sleeperLabel')}</span>}
          {v.is_electric && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.electricLabel')}</span>}
        </div>
      </section>

      {/* Today's trip + live position */}
      <section className="mb-5 bg-white border border-dp-outline-variant rounded-xl p-3.5">
        <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2">{t('bd.todayHeading')}</h2>
        {route ? (
          <>
            <p className="font-sans text-[13.5px] text-dp-on-surface mb-1">{route.origin} → {route.destination} · {route.departure_time?.slice(0, 5)}</p>
            <p className="font-sans text-[12.5px] text-dp-on-surface-variant mb-2">
              {t('bd.state.' + (today?.state ?? 'no_route'))}
              {today?.delay_minutes ? ` · ${t('bd.lateBy')} ${today.delay_minutes} ${t('bd.minutesSuffix')}` : ''}
            </p>
            {live_position ? (
              <>
                <LeafletMap pins={mapPins} height={220} className="rounded-lg border border-dp-outline-variant mb-1.5" />
                <p className="font-sans text-[11px] text-dp-on-surface-variant">{t('fm.lastPing')}: {fmtPKT(live_position.updated_at)}</p>
              </>
            ) : (
              <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{t('fm.neverSeen')}</p>
            )}
          </>
        ) : (
          <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{t('bd.noRoute')}</p>
        )}
      </section>

      {/* Driver */}
      <section className="mb-5 bg-white border border-dp-outline-variant rounded-xl p-3.5 flex items-center justify-between gap-3">
        <div className="flex items-center gap-2.5 min-w-0">
          <span className="w-8 h-8 rounded-full bg-dp-secondary-container/50 text-dp-secondary flex items-center justify-center shrink-0"><User size={14} /></span>
          <div className="min-w-0">
            <p className="font-sans text-[11px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant">{t('bd.driverHeading')}</p>
            <p className="font-sans text-[13.5px] text-dp-on-surface truncate">{driver?.name ?? t('bd.noDriver')}</p>
          </div>
        </div>
        {driver?.mobile && (
          <a href={`tel:${driver.mobile}`} className="shrink-0 flex items-center justify-center w-9 h-9 rounded-full bg-dp-secondary-container/50 text-dp-secondary"><Phone size={15} /></a>
        )}
      </section>

      {/* Documents */}
      <section className="mb-5">
        <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2">{t('bd.documentsHeading')}</h2>
        {documents.length === 0 ? (
          <p className="font-sans text-[13px] text-dp-on-surface-variant">{t('bd.noDocuments')}</p>
        ) : (
          <div className="space-y-1.5">
            {documents.map((d) => (
              <div key={d.document_type} className="bg-white border border-dp-outline-variant rounded-lg p-2.5 flex items-center justify-between gap-2">
                <span className="font-sans text-[13px] text-dp-on-surface">{t('bd.docType.' + d.document_type)}</span>
                <span className="font-sans text-[11.5px] font-bold" style={{ color: DOC_STATUS_COLOR[d.status] }}>
                  {fmtPKT(d.expiry_date, { day: '2-digit', month: 'short', year: 'numeric' })} · {t('bd.docStatus.' + d.status)}
                </span>
              </div>
            ))}
          </div>
        )}
      </section>

      {/* Income */}
      <section className="mb-5 grid grid-cols-2 gap-2.5">
        <div className="bg-white border border-dp-outline-variant rounded-xl p-3">
          <p className="font-sans text-[10px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant flex items-center gap-1"><Wallet size={11} /> {t('bd.walletBalanceLabel')}</p>
          <p className="font-sans text-[16px] font-extrabold text-dp-primary mt-1 ltr-num">{fmtPkr(income.wallet_balance_pkr)}</p>
        </div>
        <div className="bg-white border border-dp-outline-variant rounded-xl p-3">
          <p className="font-sans text-[10px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant flex items-center gap-1"><Receipt size={11} /> {t('bd.commissionOwedLabel')}</p>
          <p className="font-sans text-[16px] font-extrabold text-dp-primary mt-1 ltr-num">{fmtPkr(income.commission_owed_pkr)}</p>
        </div>
      </section>

      {/* Trip history */}
      <section className="mb-5">
        <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2 flex items-center gap-1.5"><History size={13} /> {t('bd.tripHistoryHeading')}</h2>
        {trip_history.length === 0 ? (
          <p className="font-sans text-[13px] text-dp-on-surface-variant">{t('bd.noTripHistory')}</p>
        ) : (
          <div className="space-y-1">
            {trip_history.map((r, i) => (
              <p key={i} className="font-sans text-[12.5px] text-dp-on-surface-variant">
                {fmtPKT(r.started_at)} · {t('bd.direction.' + r.direction)}{!r.ended_at ? ` (${t('bd.inProgress')})` : ''}
              </p>
            ))}
          </div>
        )}
      </section>

      {/* Fuel + repairs */}
      <div className="grid grid-cols-1 sm:grid-cols-2 gap-5">
        <section>
          <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2 flex items-center gap-1.5"><Fuel size={13} /> {t('bd.fuelHeading')}</h2>
          {fuel_log.length === 0 ? <p className="font-sans text-[13px] text-dp-on-surface-variant">{t('bd.noFuelLog')}</p> : (
            <div className="space-y-1">
              {fuel_log.map((f, i) => (
                <p key={i} className="font-sans text-[12.5px] text-dp-on-surface-variant">{fmtPKT(f.created_at)} · {fmtPkr(f.total_pkr)}{f.litres ? ` · ${f.litres}L` : ''}</p>
              ))}
            </div>
          )}
        </section>
        <section>
          <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2 flex items-center gap-1.5"><Wrench size={13} /> {t('bd.repairsHeading')}</h2>
          {repairs.length === 0 ? <p className="font-sans text-[13px] text-dp-on-surface-variant">{t('bd.noRepairs')}</p> : (
            <div className="space-y-1">
              {repairs.map((r, i) => (
                <p key={i} className="font-sans text-[12.5px] text-dp-on-surface-variant">{fmtPKT(r.expense_date, { day: '2-digit', month: 'short', year: 'numeric' })} · {fmtPkr(r.amount_pkr)}{r.note ? ` · ${r.note}` : ''}</p>
              ))}
            </div>
          )}
        </section>
      </div>
    </div>
  )
}
