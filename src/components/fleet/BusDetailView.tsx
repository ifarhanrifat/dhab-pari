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
import Link from 'next/link'
import dynamic from 'next/dynamic'
import { Bus, Camera, Fuel, Gauge, History, Phone, Receipt, User, Wallet, Wrench, MoreVertical, LayoutGrid, FileText, Route as RouteIcon, Coins } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { BusPhotoManager, type BusPhoto } from '@/components/fleet/BusPhotoManager'
import type { MapPin } from '@/components/shared/LeafletMap'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

// Part I, overnight order Dec 28: the old vehicle_routes.amenities
// enum (886) had 7 values -- ac/wifi/charging/toilet already map onto
// the fixed has_* columns, water_bottle and entertainment_screen
// already cover water/tv here. 'meal' had no equivalent at all, added
// below. NOTE: the historical per-route meal/tv/water flags
// themselves could not be migrated -- migration 1305 already dropped
// vehicle_routes.amenities entirely when it was applied live, before
// this fix could run; this only closes the capability gap going
// forward; see the morning report for the full writeup.
const FEATURE_KEYS = ['reading_light', 'cctv', 'curtains', 'blanket', 'water_bottle', 'entertainment_screen', 'music_system', 'first_aid_kit', 'meal']

interface BusDetail {
  vehicle: {
    id: string; vehicle_number: string | null; vehicle_type: string; model: string | null; color: string | null
    total_seats: number | null; has_ac: boolean | null; is_sleeper: boolean | null; is_electric: boolean | null
    has_charging: boolean | null; has_wifi: boolean | null; has_toilet: boolean | null; seat_layout: string | null; other_features: string[]
    owner_name: string; owner_mobile: string | null; fleet_id: string; fleet_name: string
  }
  photos: BusPhoto[]
  route: { id: string; origin: string; destination: string; departure_time: string | null; is_active: boolean } | null
  today: { state: string; delay_minutes: number | null; not_run: boolean; not_run_reason: string | null; started_at: string | null; ended_at: string | null } | null
  live_position: { lat: number; lng: number; updated_at: string } | null
  driver: { name: string | null; mobile: string | null; fleet_staff_id: string | null } | null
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

// Part E Stage E6, D6.4: O-3's own tab list -- خلاصہ/سفر/کاغذات/
// مرمت/آمدنی (Overview/Trips/Documents/Repairs/Income). Groups the
// exact sections this view already renders; no section was dropped,
// none invented.
type BusTab = 'overview' | 'trips' | 'documents' | 'repairs' | 'income'

export function BusDetailView({ vehicleId, canEdit, backHref, backLabel }: { vehicleId: string; canEdit: boolean; backHref: string; backLabel: string }) {
  const { t } = useLocale()
  const supabase = createClient()
  const [detail, setDetail] = useState<BusDetail | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [editingAmenities, setEditingAmenities] = useState(false)
  const [savingAmenities, setSavingAmenities] = useState(false)
  const [amenityForm, setAmenityForm] = useState({ has_ac: false, has_charging: false, has_wifi: false, has_toilet: false, is_sleeper: false, seat_layout: '', other_features: [] as string[] })
  const [tab, setTab] = useState<BusTab>('overview')
  // O-3's own "more" menu: change driver, send to repair, remove bus.
  // All three RPCs already existed elsewhere in the app
  // (set_vehicle_primary_driver + my_fleet_drivers on fleet/vehicles,
  // create_maintenance_order on fleet/maintenance, retire_vehicle on
  // fleet/vehicles) -- none reachable from this specific bus's own
  // page before. Reused directly rather than duplicating any of that
  // logic a second time.
  const [showMoreMenu, setShowMoreMenu] = useState(false)
  const [changingDriver, setChangingDriver] = useState(false)
  const [fleetDrivers, setFleetDrivers] = useState<{ id: string; full_name: string }[]>([])
  const [reassigning, setReassigning] = useState(false)
  const [sendingToRepair, setSendingToRepair] = useState(false)
  const [repairForm, setRepairForm] = useState({ issue: '', workshop: '', estimate: '', dueDate: '' })
  const [savingRepair, setSavingRepair] = useState(false)
  const [removingBus, setRemovingBus] = useState(false)
  const [removePlateInput, setRemovePlateInput] = useState('')
  const [removing, setRemoving] = useState(false)
  const [removeRefundPrompt, setRemoveRefundPrompt] = useState(false)

  const load = async () => {
    const { data, error: err } = await supabase.rpc('fleet_bus_detail', { p_vehicle_id: vehicleId })
    if (err) { setError(err.message); setLoading(false); return }
    const d = data as BusDetail
    setDetail(d)
    setAmenityForm({
      has_ac: !!d.vehicle.has_ac, has_charging: !!d.vehicle.has_charging, has_wifi: !!d.vehicle.has_wifi,
      has_toilet: !!d.vehicle.has_toilet, is_sleeper: !!d.vehicle.is_sleeper,
      seat_layout: d.vehicle.seat_layout ?? '', other_features: d.vehicle.other_features ?? [],
    })
    setLoading(false)
  }
  useEffect(() => { load() }, [vehicleId]) // eslint-disable-line react-hooks/exhaustive-deps

  const saveAmenities = async () => {
    setSavingAmenities(true)
    const { error: err } = await supabase.rpc('set_vehicle_amenities', {
      p_vehicle_id: vehicleId, p_has_ac: amenityForm.has_ac, p_has_charging: amenityForm.has_charging,
      p_has_wifi: amenityForm.has_wifi, p_has_toilet: amenityForm.has_toilet, p_is_sleeper: amenityForm.is_sleeper,
      p_seat_layout: amenityForm.seat_layout || null, p_other_features: amenityForm.other_features,
    })
    setSavingAmenities(false)
    if (err) { toast.error(err.message); return }
    toast.success(t('bd.amenitiesSaved'))
    setEditingAmenities(false)
    await load()
  }

  const toggleFeature = (key: string) => {
    setAmenityForm((f) => ({ ...f, other_features: f.other_features.includes(key) ? f.other_features.filter((k) => k !== key) : [...f.other_features, key] }))
  }

  const openChangeDriver = async () => {
    setShowMoreMenu(false)
    setChangingDriver(true)
    if (detail) {
      const { data } = await supabase.rpc('my_fleet_drivers', { p_fleet_id: detail.vehicle.fleet_id })
      setFleetDrivers(((data ?? []) as { id: string; full_name: string }[]))
    }
  }
  const reassignDriver = async (fleetStaffId: string) => {
    setReassigning(true)
    const { error: err } = await supabase.rpc('set_vehicle_primary_driver', { p_vehicle_id: vehicleId, p_fleet_staff_id: fleetStaffId })
    setReassigning(false)
    if (err) { toast.error(err.message); return }
    toast.success(t('bd.driverChangedToast'))
    setChangingDriver(false)
    load()
  }

  const submitRepairOrder = async () => {
    if (!repairForm.issue.trim()) return
    setSavingRepair(true)
    const { error: err } = await supabase.rpc('create_maintenance_order', {
      p_vehicle_id: vehicleId, p_issue: repairForm.issue.trim(), p_workshop: repairForm.workshop.trim() || null,
      p_estimate_pkr: repairForm.estimate ? Number(repairForm.estimate) : null, p_due_date: repairForm.dueDate || null,
    })
    setSavingRepair(false)
    if (err) { toast.error(err.message); return }
    toast.success(t('bd.sentToRepairToast'))
    setSendingToRepair(false)
    setRepairForm({ issue: '', workshop: '', estimate: '', dueDate: '' })
    setTab('repairs')
    load()
  }

  const confirmRemoveBus = async () => {
    setRemoving(true)
    const { error: err } = await supabase.rpc('retire_vehicle', { p_vehicle_id: vehicleId, p_reason: t('bd.removedByOwnerReason') })
    setRemoving(false)
    if (err && /upcoming booked seat/i.test(err.message)) { setRemoveRefundPrompt(true); return }
    if (err) { toast.error(err.message); return }
    toast.success(t('bd.busRemovedToast'))
    setRemovingBus(false)
  }
  const confirmRemoveBusWithRefund = async () => {
    setRemoving(true)
    const { error: err } = await supabase.rpc('retire_vehicle', { p_vehicle_id: vehicleId, p_reason: t('bd.removedByOwnerReason'), p_handling: 'refund' })
    setRemoving(false)
    if (err) { toast.error(err.message); return }
    toast.success(t('bd.busRemovedToast'))
    setRemoveRefundPrompt(false)
    setRemovingBus(false)
  }

  if (loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (error || !detail) {
    return <div className="bg-white rounded-lg border border-dp-outline-variant p-8 text-center"><p className="font-sans text-[14px] text-dp-on-surface-variant">{error ?? t('bd.notFound')}</p></div>
  }

  const { vehicle: v, photos, route, today, live_position, driver, documents, trip_history, fuel_log, repairs, income } = detail
  const mapPins: MapPin[] = live_position ? [{ lat: live_position.lat, lng: live_position.lng, emoji: '🚌', color: '#166534' }] : []

  return (
    <div className="shop-ink-theme max-w-3xl">
      <Link href={backHref} className="font-sans text-[12.5px] text-dp-secondary font-semibold mb-3 inline-block">← {backLabel}</Link>

      <div className="flex items-center gap-2.5 mb-3">
        <span className="w-10 h-10 rounded-xl bg-dp-secondary-container/50 text-dp-secondary flex items-center justify-center shrink-0"><Bus size={18} /></span>
        <div className="min-w-0 flex-1">
          <h1 className="font-heading text-[18px] font-bold text-dp-primary truncate">{v.vehicle_number ?? v.vehicle_type}</h1>
          <p className="font-sans text-[12.5px] text-dp-on-surface-variant truncate">{v.fleet_name} · {v.owner_name}{v.model ? ` · ${v.model}` : ''}{v.color ? ` · ${v.color}` : ''}</p>
        </div>
        {canEdit && (
          <div className="relative shrink-0">
            <button type="button" onClick={() => setShowMoreMenu((s) => !s)} aria-label={t('bd.moreMenuLabel')}
              className="w-9 h-9 rounded-full flex items-center justify-center text-dp-on-surface-variant hover:bg-dp-surface-container-low"><MoreVertical size={18} /></button>
            {showMoreMenu && (
              <div className="absolute end-0 top-full mt-1 w-52 bg-white border border-dp-outline-variant rounded-xl shadow-lg py-1 z-10">
                <button type="button" onClick={openChangeDriver} className="w-full text-start px-3.5 py-2.5 font-sans text-[13px] text-dp-on-surface hover:bg-dp-surface-container-low">{t('bd.changeDriverBtn')}</button>
                <button type="button" onClick={() => { setShowMoreMenu(false); setSendingToRepair(true) }} className="w-full text-start px-3.5 py-2.5 font-sans text-[13px] text-dp-on-surface hover:bg-dp-surface-container-low">{t('bd.sendToRepairBtn')}</button>
                <button type="button" onClick={() => { setShowMoreMenu(false); setRemovePlateInput(''); setRemovingBus(true) }} className="w-full text-start px-3.5 py-2.5 font-sans text-[13px] text-red-700 hover:bg-red-50">{t('bd.removeBusBtn')}</button>
              </div>
            )}
          </div>
        )}
      </div>

      {/* O-3's own tab row. */}
      <div className="flex gap-1 mb-4 overflow-x-auto border-b border-dp-outline-variant">
        {([['overview', LayoutGrid, 'bd.tabOverview'], ['trips', RouteIcon, 'bd.tabTrips'], ['documents', FileText, 'bd.tabDocuments'], ['repairs', Wrench, 'bd.tabRepairs'], ['income', Coins, 'bd.tabIncome']] as const).map(([key, Icon, labelKey]) => (
          <button key={key} type="button" onClick={() => setTab(key)}
            className={`flex items-center gap-1.5 px-3 py-2 font-sans text-[12.5px] font-bold whitespace-nowrap shrink-0 border-b-2 -mb-px cursor-pointer ${tab === key ? 'border-dp-primary text-dp-primary' : 'border-transparent text-dp-on-surface-variant'}`}>
            <Icon size={13} /> {t(labelKey)}
          </button>
        ))}
      </div>

      {tab === 'overview' && (
      <>
      {/* Photos */}
      <section className="mb-5">
        <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2 flex items-center gap-1.5"><Camera size={13} /> {t('bd.photosHeading')}</h2>
        <BusPhotoManager vehicleId={vehicleId} photos={photos} canEdit={canEdit} onChange={(p) => setDetail((d) => (d ? { ...d, photos: p } : d))} />
      </section>

      {/* Seats / amenities */}
      <section className="mb-5 bg-white border border-dp-outline-variant rounded-xl p-3.5">
        <div className="flex items-center justify-between gap-2 mb-2">
          <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant flex items-center gap-1.5"><Gauge size={13} /> {t('bd.amenitiesHeading')}</h2>
          {canEdit && !editingAmenities && (
            <button type="button" onClick={() => setEditingAmenities(true)} className="font-sans text-[11.5px] font-bold text-dp-secondary">{t('bd.editAmenitiesBtn')}</button>
          )}
        </div>

        {!editingAmenities ? (
          <>
            <div className="flex flex-wrap gap-1.5">
              {/* H10, overnight order Dec 28: QA-BUS-01 is a real sleeper
                  (is_sleeper=true, 32 berths) but this badge always said
                  "seats" -- the fleet owner's own vehicles list page
                  already switches on is_sleeper (see fleet/vehicles/
                  page.tsx), this view just never matched it. */}
              {v.total_seats != null && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{v.total_seats} {t(v.is_sleeper ? 'bd.berthsLabel' : 'bd.seatsLabel')}</span>}
              {v.seat_layout && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{v.seat_layout}</span>}
              {v.has_ac && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.acLabel')}</span>}
              {v.is_sleeper && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.sleeperLabel')}</span>}
              {v.is_electric && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.electricLabel')}</span>}
              {v.has_charging && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.chargingLabel')}</span>}
              {v.has_wifi && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.wifiLabel')}</span>}
              {v.has_toilet && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.toiletLabel')}</span>}
            </div>
            {v.other_features.length > 0 && (
              <div className="mt-2.5 pt-2.5 border-t border-dp-outline-variant">
                <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-1.5">{t('bd.otherFeaturesHeading')}</p>
                <div className="flex flex-wrap gap-1.5">
                  {v.other_features.map((f) => (
                    <span key={f} className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.feature.' + f)}</span>
                  ))}
                </div>
              </div>
            )}
          </>
        ) : (
          <div className="space-y-2.5">
            <div className="flex flex-wrap gap-x-4 gap-y-1.5">
              {([['has_ac', 'bd.acLabel'], ['is_sleeper', 'bd.sleeperLabel'], ['has_charging', 'bd.chargingLabel'], ['has_wifi', 'bd.wifiLabel'], ['has_toilet', 'bd.toiletLabel']] as const).map(([key, labelKey]) => (
                <label key={key} className="flex items-center gap-1.5 font-sans text-[12.5px] text-dp-on-surface">
                  <input type="checkbox" checked={amenityForm[key]} onChange={(e) => setAmenityForm((f) => ({ ...f, [key]: e.target.checked }))} className="accent-dp-secondary" /> {t(labelKey)}
                </label>
              ))}
            </div>
            <div>
              <label className="font-sans text-[11px] font-bold text-dp-on-surface-variant block mb-1">{t('bd.seatLayoutLabel')}</label>
              <input value={amenityForm.seat_layout} onChange={(e) => setAmenityForm((f) => ({ ...f, seat_layout: e.target.value }))} placeholder={t('bd.seatLayoutPlaceholder')}
                className="w-full px-3 py-1.5 border border-dp-outline-variant rounded-lg font-sans text-[13px]" />
            </div>
            <div>
              <p className="font-sans text-[11px] font-bold text-dp-on-surface-variant mb-1.5">{t('bd.otherFeaturesHeading')}</p>
              <div className="flex flex-wrap gap-x-4 gap-y-1.5">
                {FEATURE_KEYS.map((key) => (
                  <label key={key} className="flex items-center gap-1.5 font-sans text-[12.5px] text-dp-on-surface">
                    <input type="checkbox" checked={amenityForm.other_features.includes(key)} onChange={() => toggleFeature(key)} className="accent-dp-secondary" /> {t('bd.feature.' + key)}
                  </label>
                ))}
              </div>
            </div>
            <div className="flex items-center gap-2 pt-1">
              <button type="button" onClick={saveAmenities} disabled={savingAmenities}
                className="px-3.5 py-1.5 rounded-lg bg-dp-secondary text-white font-sans text-[12.5px] font-bold disabled:opacity-60">{t('bd.saveAmenitiesBtn')}</button>
              <button type="button" onClick={() => setEditingAmenities(false)} className="px-3.5 py-1.5 rounded-lg bg-dp-surface-container-low text-dp-on-surface-variant font-sans text-[12.5px] font-bold">{t('bd.cancelBtn')}</button>
            </div>
          </div>
        )}
      </section>

      {/* Today's trip + live position */}
      <section className="mb-5 bg-white border border-dp-outline-variant rounded-xl p-3.5">
        <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2">{t('bd.todayHeading')}</h2>
        {route ? (
          <>
            <p className="font-sans text-[13.5px] text-dp-on-surface mb-1"><RouteLabel from={route.origin} to={route.destination} /> · {route.departure_time?.slice(0, 5)}</p>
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
            {/* Round 7, item 25/26: the driver's name here was plain
                text with no way to reach their profile -- canEdit-gated
                since /portal/fleet/drivers/[id] is a portal-only route
                the admin side of this shared view can't reach. */}
            {canEdit && driver?.fleet_staff_id ? (
              <Link href={`/portal/fleet/drivers/${driver.fleet_staff_id}`} className="font-sans text-[13.5px] text-dp-secondary font-semibold truncate block">{driver.name ?? t('bd.noDriver')}</Link>
            ) : (
              <p className="font-sans text-[13.5px] text-dp-on-surface truncate">{driver?.name ?? t('bd.noDriver')}</p>
            )}
          </div>
        </div>
        {driver?.mobile && (
          <a href={`tel:${driver.mobile}`} className="shrink-0 flex items-center justify-center w-9 h-9 rounded-full bg-dp-secondary-container/50 text-dp-secondary"><Phone size={15} /></a>
        )}
      </section>
      </>
      )}

      {tab === 'documents' && (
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
      )}

      {tab === 'income' && (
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
      )}

      {tab === 'trips' && (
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
      )}

      {tab === 'repairs' && (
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
      )}

      {changingDriver && (
        <MobilityBottomSheet title={t('bd.changeDriverBtn')} onClose={() => setChangingDriver(false)}>
          {fleetDrivers.length === 0 ? <p className="font-sans text-[12.5px] text-dp-on-surface-variant py-3">{t('bd.noDriversToAssignHint')}</p> : (
            <div className="flex flex-col divide-y divide-dp-outline-variant">
              {fleetDrivers.map((d) => (
                <button key={d.id} type="button" disabled={reassigning} onClick={() => reassignDriver(d.id)}
                  className="w-full text-start py-2.5 font-sans text-[13.5px] text-dp-on-surface disabled:opacity-50 cursor-pointer">{d.full_name}</button>
              ))}
            </div>
          )}
        </MobilityBottomSheet>
      )}

      {sendingToRepair && (
        <MobilityBottomSheet title={t('bd.sendToRepairBtn')} onClose={() => setSendingToRepair(false)}>
          <div className="flex flex-col gap-2.5">
            <input value={repairForm.issue} onChange={(e) => setRepairForm((f) => ({ ...f, issue: e.target.value }))} placeholder={t('bd.repairIssuePlaceholder')}
              className="w-full px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[13px]" />
            <input value={repairForm.workshop} onChange={(e) => setRepairForm((f) => ({ ...f, workshop: e.target.value }))} placeholder={t('bd.repairWorkshopPlaceholder')}
              className="w-full px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[13px]" />
            <input value={repairForm.estimate} onChange={(e) => setRepairForm((f) => ({ ...f, estimate: e.target.value.replace(/\D/g, '') }))} placeholder={t('bd.repairEstimatePlaceholder')} inputMode="numeric"
              className="w-full px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[13px] ltr-num" />
            <input type="date" value={repairForm.dueDate} onChange={(e) => setRepairForm((f) => ({ ...f, dueDate: e.target.value }))}
              className="w-full px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[13px] ltr-num" />
            <button type="button" onClick={submitRepairOrder} disabled={savingRepair || !repairForm.issue.trim()}
              className="w-full py-2.5 rounded-lg bg-dp-secondary text-white font-sans text-[13px] font-bold disabled:opacity-50 cursor-pointer">
              {savingRepair ? t('action.saving') : t('bd.sendToRepairBtn')}
            </button>
          </div>
        </MobilityBottomSheet>
      )}

      {removingBus && (
        <MobilityBottomSheet title={t('bd.removeBusBtn')} onClose={() => setRemovingBus(false)}>
          <p className="font-sans text-[12.5px] text-dp-on-surface-variant mb-3">{t('bd.removeBusTypePlateHint').replace('{plate}', v.vehicle_number ?? '')}</p>
          <input value={removePlateInput} onChange={(e) => setRemovePlateInput(e.target.value)} placeholder={v.vehicle_number ?? ''}
            className="w-full px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[13px] ltr-num mb-3" dir="ltr" />
          <button type="button" onClick={confirmRemoveBus} disabled={removing || !v.vehicle_number || removePlateInput.trim() !== v.vehicle_number}
            className="w-full py-2.5 rounded-lg bg-red-700 text-white font-sans text-[13px] font-bold disabled:opacity-40 cursor-pointer">
            {removing ? t('action.loading') : t('bd.removeBusBtn')}
          </button>
        </MobilityBottomSheet>
      )}

      <ConfirmDialog open={removeRefundPrompt} title={v.vehicle_number ?? t('action.confirm')} message={t('bd.removeBusRefundHint')}
        confirmLabel={t('bd.removeBusBtn')} onConfirm={confirmRemoveBusWithRefund} onCancel={() => setRemoveRefundPrompt(false)} />
    </div>
  )
}
