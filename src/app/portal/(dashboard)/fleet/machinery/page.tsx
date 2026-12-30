'use client'

// 980: the machinery operational layer — a fleet admin running several
// machines (excavators, loaders, tractors) couldn't see requests across
// the whole fleet (only the one specific machine's own bound driver
// account ever got notified), had no live "which machine is free, which
// is busy until when" board, and had no self-service way to add a new
// machine the way a bus fleet owner already can. Mirrors fleet/vehicles'
// own "Add a bus" pattern exactly, for machinery instead.

import { useEffect, useState } from 'react'
import { Construction, Plus, Clock3, CircleDot, Settings2, Trash2, Wallet, ShieldAlert, PauseCircle, PlayCircle, UserCog } from 'lucide-react'
import { FleetPanel, FleetPanelHead, FleetFormGrid, FleetFormField, FleetStat, FleetStatusPill } from '@/components/portal/FleetPanel'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { formatTime12, formatUrduTime12, formatPkr } from '@/lib/urduFormat'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { BookingLifecycleSheet } from '@/components/mobility/BookingLifecycleSheet'
import { DonationReceiptUpload } from '@/components/public/DonationReceiptUpload'

interface Category { id: string; key: string; name: string }
interface Driver { id: string; portal_user_id: string; full_name: string }
interface AvailabilityRow {
  vehicle_id: string; owner_name: string; vehicle_type: string; model: string | null; vehicle_number: string | null
  offers_machinery: boolean; offers_tractor: boolean; offers_loader: boolean
  status: 'free' | 'in_progress' | 'committed' | 'unavailable'
  unavailable_reason: string | null
  current_booking: { id: string; kind: string; site_address: string; customer_name: string; started_at: string; estimated_free_at: string | null } | null
  next_scheduled: { id: string; kind: string; site_address: string; customer_name: string; scheduled_date: string; scheduled_time: string | null } | null
}
interface FinanceData {
  total_wallet_balance_pkr: number; month_earnings_pkr: number; month_jobs: number
  per_vehicle: { vehicle_id: string; label: string; month_earnings_pkr: number; month_jobs: number; month_working_days: number }[]
}
interface DocStatus { document_type: string; expiry_date: string; file_url: string | null; status: 'valid' | 'expiring_soon' | 'expired' }
const DOC_TYPES = ['insurance', 'fitness_certificate', 'driver_licence'] as const
interface RequestRow {
  id: string; vehicle_id: string; vehicle_label: string; kind: string; site_address: string; requested_hours: number | null
  rate_pkr: number; mobilization_fee_pkr: number; customer_name: string; scheduled_date: string | null; scheduled_time: string | null; requested_at: string
}
interface TractorService { id: string; service_key: string; name_en: string; name_ur: string; rate_pkr: number; unit: string }
const emptyService = { name_en: '', name_ur: '', rate_pkr: '' }

const emptyMachineForm = {
  category_id: '', model: '', color: '', vehicle_number: '', model_year: '', primary_driver_fleet_staff_id: '',
  offers_machinery: false, machinery_hourly_rate_pkr: '', machinery_min_hours: '', machinery_mobilization_fee_pkr: '',
  offers_tractor: false, offers_loader: false, loader_trip_rate_pkr: '',
}

// Real ask: give the admin a ready set of real, white-background machine
// photos to pick from when adding a machine, instead of leaving every new
// listing photo-less (there was previously no photo step on this page at
// all). Sourced as real Pixabay-licensed photos (free for commercial use,
// no attribution required) and re-hosted in our own "images" storage
// bucket under machinery_defaults/ so they don't depend on pixabay.com
// staying up. Picking one just inserts a normal vehicle_media row with
// is_cover:true — exactly the same row a manually uploaded photo would
// create — so nothing downstream needs to know the photo came from a preset.
const DEFAULT_IMAGE_BASE = `${process.env.NEXT_PUBLIC_SUPABASE_URL}/storage/v1/object/public/images/machinery_defaults`
const DEFAULT_MACHINE_IMAGES: { key: string; url: string; labelKey: string; categoryKeys: string[] }[] = [
  { key: 'excavator', url: `${DEFAULT_IMAGE_BASE}/excavator.jpg`, labelKey: 'mv.defaultImgExcavator', categoryKeys: ['machinery'] },
  { key: 'crane', url: `${DEFAULT_IMAGE_BASE}/crane.jpg`, labelKey: 'mv.defaultImgCrane', categoryKeys: ['machinery'] },
  { key: 'loader_machine', url: `${DEFAULT_IMAGE_BASE}/loader.jpg`, labelKey: 'mv.defaultImgLoaderMachine', categoryKeys: ['machinery'] },
  { key: 'water_tanker', url: `${DEFAULT_IMAGE_BASE}/water_tanker.png`, labelKey: 'mv.defaultImgWaterTanker', categoryKeys: ['machinery'] },
  { key: 'bulldozer', url: `${DEFAULT_IMAGE_BASE}/bulldozer.png`, labelKey: 'mv.defaultImgBulldozer', categoryKeys: ['machinery'] },
  { key: 'road_roller', url: `${DEFAULT_IMAGE_BASE}/road_roller.png`, labelKey: 'mv.defaultImgRoadRoller', categoryKeys: ['machinery'] },
  { key: 'backhoe_loader', url: `${DEFAULT_IMAGE_BASE}/backhoe_loader.png`, labelKey: 'mv.defaultImgBackhoeLoader', categoryKeys: ['machinery'] },
  { key: 'loading_truck', url: `${DEFAULT_IMAGE_BASE}/loading_truck.jpg`, labelKey: 'mv.defaultImgLoadingTruck', categoryKeys: ['loader'] },
  { key: 'tractor', url: `${DEFAULT_IMAGE_BASE}/tractor.png`, labelKey: 'mv.defaultImgTractor', categoryKeys: ['tractor'] },
]

const STATUS_TONE: Record<string, 'green' | 'blue' | 'amber' | 'gray'> = { free: 'green', in_progress: 'blue', committed: 'amber', unavailable: 'gray' }
const STATUS_KEY: Record<string, string> = { free: 'mv.machineFreeLabel', in_progress: 'mv.machineBusyLabel', committed: 'mv.machineCommittedLabel', unavailable: 'mv.machineUnavailableLabel' }

function fmt(n: number) { return Number(n).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

export default function FleetMachineryPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [categories, setCategories] = useState<Category[]>([])
  const [drivers, setDrivers] = useState<Driver[]>([])
  const [availability, setAvailability] = useState<AvailabilityRow[]>([])
  const [requests, setRequests] = useState<RequestRow[]>([])
  const [openBooking, setOpenBooking] = useState<{ id: string; vehicleId: string } | null>(null)

  const [showAddMachine, setShowAddMachine] = useState(false)
  const [machineForm, setMachineForm] = useState(emptyMachineForm)
  const [savingMachine, setSavingMachine] = useState(false)
  const [selectedDefaultImage, setSelectedDefaultImage] = useState<string | null>(null)

  // 982: tractor_services RLS now also allows can_manage_vehicle(), so a
  // fleet owner can set a tractor's per-service rates themselves — the
  // exact same upsert pattern the admin page's own saveTractorService
  // already uses, just reachable from the portal now.
  const [servicesVehicle, setServicesVehicle] = useState<{ vehicle_id: string; label: string } | null>(null)
  const [services, setServices] = useState<TractorService[]>([])
  const [newService, setNewService] = useState(emptyService)
  const [savingService, setSavingService] = useState(false)

  // 983: fleet-wide finance — hidden rather than erroring when the
  // caller's own access was restricted by the owner (set_fleet_staff_
  // finance_access); a flat "you're not authorized" toast on every page
  // load would be the wrong signal for something the owner did on purpose.
  const [finance, setFinance] = useState<FinanceData | null>(null)

  // 983: document-expiry tracking, reusing the exact system the bus
  // fleet already has (vehicle_document_status/set_vehicle_document/
  // DonationReceiptUpload) — only the DOC_TYPES list differs.
  const [docsVehicle, setDocsVehicle] = useState<{ vehicle_id: string; label: string } | null>(null)
  const [docs, setDocs] = useState<DocStatus[]>([])
  const [docDraftDate, setDocDraftDate] = useState<Record<string, string>>({})
  const [savingDoc, setSavingDoc] = useState<string | null>(null)

  const loadDocs = async (vehicleId: string) => {
    const { data } = await supabase.rpc('vehicle_document_status', { p_vehicle_id: vehicleId })
    setDocs((data ?? []) as DocStatus[])
  }
  const openDocs = (vehicleId: string, label: string) => {
    setDocsVehicle({ vehicle_id: vehicleId, label })
    setDocDraftDate({})
    loadDocs(vehicleId)
  }
  const saveDoc = async (docType: string) => {
    if (!docsVehicle) return
    const date = docDraftDate[docType]
    if (!date) { toast.error(t('mv.enterExpiryDateError')); return }
    setSavingDoc(docType)
    const { error } = await supabase.rpc('set_vehicle_document', { p_vehicle_id: docsVehicle.vehicle_id, p_document_type: docType, p_expiry_date: date })
    setSavingDoc(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('g.saveChanges'))
    setDocDraftDate((d) => ({ ...d, [docType]: '' }))
    loadDocs(docsVehicle.vehicle_id)
  }
  const saveDocFile = async (docType: string, path: string) => {
    if (!docsVehicle || !path) return
    const existing = docs.find((d) => d.document_type === docType)
    const expiryDate = existing?.expiry_date ?? docDraftDate[docType]
    if (!expiryDate) { toast.error(t('mv.enterExpiryDateFirstError')); return }
    const { error } = await supabase.rpc('set_vehicle_document', { p_vehicle_id: docsVehicle.vehicle_id, p_document_type: docType, p_expiry_date: expiryDate, p_file_url: path })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.documentUploadedToast'))
    loadDocs(docsVehicle.vehicle_id)
  }

  // 986: real gap — the primary-driver picker only ever existed on the
  // "Add a machine" sheet at creation time. A fleet admin who adds a
  // machine first and hires an operator later (or wants to swap one out)
  // had no way back into that assignment at all. Reuses the exact same
  // set_vehicle_primary_driver RPC fleet/vehicles' bus-side picker
  // already calls, and the same `drivers` list already loaded above —
  // now also surfaced here, per machine.
  const [assignDriverVehicle, setAssignDriverVehicle] = useState<{ vehicle_id: string; label: string } | null>(null)
  const [assignDriverChoice, setAssignDriverChoice] = useState('')
  const [savingDriver, setSavingDriver] = useState(false)
  const openAssignDriver = (vehicleId: string, label: string) => {
    setAssignDriverVehicle({ vehicle_id: vehicleId, label })
    setAssignDriverChoice('')
  }
  const saveAssignDriver = async () => {
    if (!assignDriverVehicle || !assignDriverChoice) return
    setSavingDriver(true)
    const { error } = await supabase.rpc('set_vehicle_primary_driver', { p_vehicle_id: assignDriverVehicle.vehicle_id, p_fleet_staff_id: assignDriverChoice })
    setSavingDriver(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.driverAssignedToast'))
    setAssignDriverVehicle(null)
    load()
  }

  const loadServices = async (vehicleId: string) => {
    const { data } = await supabase.from('tractor_services').select('id, service_key, name_en, name_ur, rate_pkr, unit').eq('vehicle_id', vehicleId)
    setServices((data ?? []) as TractorService[])
  }
  const openServices = (vehicleId: string, label: string) => {
    setServicesVehicle({ vehicle_id: vehicleId, label })
    setNewService(emptyService)
    loadServices(vehicleId)
  }
  const saveService = async () => {
    if (!servicesVehicle || !newService.name_en.trim() || !newService.name_ur.trim() || !newService.rate_pkr) return
    setSavingService(true)
    const serviceKey = newService.name_en.trim().toLowerCase().replace(/[^a-z0-9]+/g, '_')
    const { error } = await supabase.from('tractor_services')
      .upsert({ vehicle_id: servicesVehicle.vehicle_id, service_key: serviceKey, name_en: newService.name_en.trim(), name_ur: newService.name_ur.trim(), rate_pkr: Number(newService.rate_pkr), unit: 'hour' }, { onConflict: 'vehicle_id,service_key' })
    setSavingService(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.serviceAddedToast'))
    setNewService(emptyService)
    loadServices(servicesVehicle.vehicle_id)
  }
  const deleteService = async (id: string) => {
    if (!servicesVehicle) return
    await supabase.from('tractor_services').delete().eq('id', id)
    loadServices(servicesVehicle.vehicle_id)
  }

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string } | null
    setFleetId(f?.fleet_id ?? null)
    if (f) {
      const [{ data: cats }, { data: drv }, { data: avail }, { data: reqs }] = await Promise.all([
        supabase.from('vehicle_categories').select('id, key, name').eq('is_active', true).in('key', ['machinery', 'tractor', 'loader']),
        supabase.rpc('my_fleet_drivers', { p_fleet_id: f.fleet_id }),
        supabase.rpc('equipment_fleet_availability', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_equipment_bookings', { p_fleet_id: f.fleet_id, p_status: 'requested' }),
      ])
      setCategories((cats ?? []) as Category[])
      setDrivers((drv ?? []) as Driver[])
      setAvailability((avail ?? []) as AvailabilityRow[])
      setRequests((reqs ?? []) as RequestRow[])
      // Not Promise.all'd with the rest — a restricted staff member
      // getting this one call denied shouldn't hide the board/requests
      // above it, just the finance panel this call feeds.
      const { data: fin, error: finErr } = await supabase.rpc('equipment_fleet_finance', { p_fleet_id: f.fleet_id })
      setFinance(finErr ? null : (fin as FinanceData))
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const selectedCategory = categories.find((c) => c.id === machineForm.category_id)

  const createMachine = async () => {
    if (!machineForm.category_id) { toast.error(t('mv.busCategorySeatsRequiredError')); return }
    setSavingMachine(true)
    const { data: newVehicleId, error } = await supabase.rpc('create_fleet_vehicle_direct', {
      p_fleet_id: fleetId, p_category_id: machineForm.category_id, p_model: machineForm.model || null, p_color: machineForm.color || null,
      p_vehicle_number: machineForm.vehicle_number || null, p_total_seats: 1, p_has_ac: false,
      p_model_year: machineForm.model_year ? Number(machineForm.model_year) : null, p_primary_driver_fleet_staff_id: machineForm.primary_driver_fleet_staff_id || null,
      p_offers_machinery: selectedCategory?.key === 'machinery', p_machinery_hourly_rate_pkr: machineForm.machinery_hourly_rate_pkr ? Number(machineForm.machinery_hourly_rate_pkr) : null,
      p_machinery_min_hours: machineForm.machinery_min_hours ? Number(machineForm.machinery_min_hours) : null,
      p_machinery_mobilization_fee_pkr: machineForm.machinery_mobilization_fee_pkr ? Number(machineForm.machinery_mobilization_fee_pkr) : null,
      p_offers_tractor: selectedCategory?.key === 'tractor', p_offers_loader: selectedCategory?.key === 'loader',
      p_loader_trip_rate_pkr: machineForm.loader_trip_rate_pkr ? Number(machineForm.loader_trip_rate_pkr) : null,
    })
    setSavingMachine(false)
    if (error) { toast.error(friendlyError(error)); return }
    if (selectedDefaultImage && typeof newVehicleId === 'string') {
      await supabase.from('vehicle_media').insert({ vehicle_id: newVehicleId, url: selectedDefaultImage, is_cover: true })
    }
    toast.success(t('mv.machineAddedToast'))
    setShowAddMachine(false)
    const addedTractor = selectedCategory?.key === 'tractor'
    const addedModel = machineForm.model
    setMachineForm(emptyMachineForm)
    setSelectedDefaultImage(null)
    load()
    // A brand-new tractor has zero services and can't be booked at all
    // until at least one is added — open that sheet immediately instead
    // of leaving it to a separate, easy-to-forget step.
    if (addedTractor && typeof newVehicleId === 'string') openServices(newVehicleId, addedModel || t('mv.fleetMachineryHeading'))
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center justify-between gap-2">
        <h1 className="t-title text-dp-primary flex items-center gap-2"><Construction size={19} /> {t('mv.fleetMachineryHeading')}</h1>
        <button onClick={() => setShowAddMachine(true)} className="flex items-center gap-1.5 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer shrink-0">
          <Plus size={13} /> {t('mv.addMachineBtn')}
        </button>
      </div>

      <div className="grid grid-cols-3 gap-2.5">
        <FleetStat label={t('mv.statTotalMachinesLabel')} value={availability.length} icon={<Construction size={12} />} />
        <FleetStat label={t('mv.statMachinesFreeLabel')} value={availability.filter((a) => a.status === 'free').length} valueClassName="text-[#166534]" />
        <FleetStat label={t('mv.statPendingRequestsLabel')} value={requests.length} valueClassName={requests.length > 0 ? 'text-[#b45309]' : undefined} />
      </div>

      {finance && (
        <FleetPanel>
          <FleetPanelHead icon={<Wallet size={14} />} title={t('mv.financeHeading')} description={t('mv.panelDesc.finance')} />
          <div className="grid grid-cols-3 gap-2.5 p-3.5 pt-0">
            <div>
              <p className="font-sans text-[10.5px] text-[#64748b]">{t('mv.fleetWalletBalanceLabel')}</p>
              <p className={`font-sans text-[15px] font-bold ltr-num ${finance.total_wallet_balance_pkr < 0 ? 'text-[#b91c1c]' : 'text-[#1e293b]'}`}>{formatPkr(finance.total_wallet_balance_pkr)}</p>
            </div>
            <div>
              <p className="font-sans text-[10.5px] text-[#64748b]">{t('mv.monthEarningsLabel')}</p>
              <p className="font-sans text-[15px] font-bold text-[#166534] ltr-num">₨{fmt(finance.month_earnings_pkr)}</p>
            </div>
            <div>
              <p className="font-sans text-[10.5px] text-[#64748b]">{t('mv.monthJobsLabel')}</p>
              <p className="font-sans text-[15px] font-bold text-[#1e293b] ltr-num">{finance.month_jobs}</p>
            </div>
          </div>
          {finance.per_vehicle.length > 0 && (
            <div className="flex flex-col divide-y divide-[#f1f5f9] border-t border-[#f1f5f9]">
              {finance.per_vehicle.map((pv) => (
                <div key={pv.vehicle_id} className="px-3.5 py-2 flex items-center justify-between gap-2">
                  <div className="min-w-0">
                    <p className="font-sans text-[12.5px] font-semibold text-[#1e293b] truncate">{pv.label}</p>
                    <p className="font-sans text-[10.5px] text-[#94a3b8]">{t('mv.workingDaysLabel').replace('{n}', String(pv.month_working_days))}</p>
                  </div>
                  <span className="font-sans text-[12.5px] font-bold text-[#166534] ltr-num shrink-0">₨{fmt(pv.month_earnings_pkr)}</span>
                </div>
              ))}
            </div>
          )}
        </FleetPanel>
      )}

      <FleetPanel>
        <FleetPanelHead icon={<CircleDot size={14} />} title={t('mv.machineryBoardHeading')} description={t('mv.panelDesc.machineryBoard')} />
        {availability.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noMachinesYetHint')}</p>
        ) : (
          <div className="flex flex-col divide-y divide-[#f1f5f9]">
            {availability.map((a) => (
              <div key={a.vehicle_id} className="px-3.5 py-3">
                <div className="flex items-center justify-between gap-2">
                  <div className="min-w-0 flex-1">
                    <p className="font-sans text-[13.5px] font-bold text-[#1e293b] truncate">{a.model || a.vehicle_type}</p>
                    <p className="font-sans text-[11.5px] text-[#64748b]">{a.vehicle_type} · {a.owner_name}</p>
                  </div>
                  <FleetStatusPill tone={STATUS_TONE[a.status]}>{t(STATUS_KEY[a.status])}</FleetStatusPill>
                </div>
                {a.status === 'unavailable' && a.unavailable_reason && (
                  <p className="font-sans text-[11.5px] text-[#94a3b8] mt-1.5 italic">&ldquo;{a.unavailable_reason}&rdquo;</p>
                )}
                {/* Real gap caught live: once a request is accepted it
                    drops off the Requests panel below (status is no
                    longer 'requested'), and this line used to be plain
                    text — on a fresh page load there was then no way
                    back into that booking's sheet at all to reassign,
                    report a delay, or chat. Both lines now reopen the
                    same BookingLifecycleSheet the Requests panel uses. */}
                {a.current_booking && (
                  <button onClick={() => setOpenBooking({ id: a.current_booking!.id, vehicleId: a.vehicle_id })}
                    className="w-full text-left font-sans text-[11.5px] text-[#64748b] mt-1.5 flex items-center gap-1 cursor-pointer hover:text-[#166534]">
                    <Clock3 size={11} />
                    {a.current_booking.site_address} · {a.current_booking.customer_name}
                    {/* Recheck, 2026-12-23, item 7.8: raw English AM/PM
                        via the browser locale even on the Urdu interface. */}
                    {a.current_booking.estimated_free_at && ` · ${t('mv.freeAroundLabel')} ${isUrdu ? formatUrduTime12(new Date(a.current_booking.estimated_free_at).toTimeString().slice(0, 8)) : formatTime12(new Date(a.current_booking.estimated_free_at))}`}
                  </button>
                )}
                {!a.current_booking && a.next_scheduled && (
                  <button onClick={() => setOpenBooking({ id: a.next_scheduled!.id, vehicleId: a.vehicle_id })}
                    className="w-full text-left font-sans text-[11.5px] text-[#64748b] mt-1.5 flex items-center gap-1 cursor-pointer hover:text-[#166534]">
                    <Clock3 size={11} />
                    {t('mv.nextJobLabel')}: {a.next_scheduled.site_address} — {a.next_scheduled.scheduled_date}{a.next_scheduled.scheduled_time ? ` ${a.next_scheduled.scheduled_time.slice(0, 5)}` : ''}
                  </button>
                )}
                <div className="flex items-center gap-1.5 mt-2 flex-wrap">
                  {a.offers_tractor && (
                    <button onClick={() => openServices(a.vehicle_id, a.model || a.vehicle_type)}
                      className="flex items-center gap-1.5 px-2.5 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">
                      <Settings2 size={11} /> {t('mv.manageServicesBtn')}
                    </button>
                  )}
                  <button onClick={() => openDocs(a.vehicle_id, a.model || a.vehicle_type)}
                    className="flex items-center gap-1.5 px-2.5 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">
                    <ShieldAlert size={11} /> {t('mv.manageDocumentsBtn')}
                  </button>
                  <button onClick={() => openAssignDriver(a.vehicle_id, a.model || a.vehicle_type)}
                    className="flex items-center gap-1.5 px-2.5 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">
                    <UserCog size={11} /> {t('mv.assignDriverBtn')}
                  </button>
                </div>
              </div>
            ))}
          </div>
        )}
      </FleetPanel>

      <FleetPanel>
        <FleetPanelHead icon={<Construction size={14} />} title={t('mv.machineryPendingRequestsHeading')} description={t('mv.panelDesc.machineryRequests')}
          action={requests.length > 0 ? <span className="px-2 py-0.5 rounded-full bg-amber-50 text-amber-700 font-sans text-[10px] font-bold ltr-num">{requests.length}</span> : undefined} />
        {requests.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noPendingRequestsHint')}</p>
        ) : (
          <div className="flex flex-col divide-y divide-[#f1f5f9]">
            {requests.map((r) => (
              <button key={r.id} onClick={() => setOpenBooking({ id: r.id, vehicleId: r.vehicle_id })}
                className="px-3.5 py-3 text-left cursor-pointer flex items-center justify-between gap-2">
                <div className="min-w-0 flex-1">
                  <p className="font-sans text-[13px] font-bold text-[#1e293b] truncate">{r.vehicle_label} · {r.customer_name}</p>
                  <p className="font-sans text-[11.5px] text-[#64748b] truncate">{r.site_address}</p>
                </div>
                <span className="font-sans text-[13px] font-bold text-[#166534] ltr-num shrink-0">₨{fmt(r.rate_pkr)}</span>
              </button>
            ))}
          </div>
        )}
      </FleetPanel>

      {openBooking && (
        <BookingLifecycleSheet kind="equipment" bookingId={openBooking.id} vehicleId={openBooking.vehicleId} commissionMode="per_order"
          onClose={() => setOpenBooking(null)} onChanged={load} />
      )}

      {servicesVehicle && (
        <MobilityBottomSheet title={`${t('mv.tractorServicesHeading')} · ${servicesVehicle.label}`} onClose={() => setServicesVehicle(null)}>
          <div className="flex flex-col gap-3">
            {services.length === 0 ? (
              <p className="font-sans text-[12.5px] text-[#94a3b8] text-center py-4">{t('mv.noServicesYetHint')}</p>
            ) : (
              <div className="flex flex-col divide-y divide-[#f1f5f9]">
                {services.map((s) => (
                  <div key={s.id} className="flex items-center justify-between gap-2 py-2">
                    <div className="min-w-0">
                      <p className="font-sans text-[13px] font-semibold text-[#1e293b] truncate">{s.name_en}</p>
                      <p className="font-sans text-[11px] text-[#64748b] ltr-num">₨{fmt(s.rate_pkr)} / {s.unit}</p>
                    </div>
                    <button onClick={() => deleteService(s.id)} className="p-1.5 rounded-lg text-[#b91c1c] cursor-pointer shrink-0"><Trash2 size={14} /></button>
                  </div>
                ))}
              </div>
            )}
            <div className="flex flex-col gap-2 pt-2 border-t border-[#f1f5f9]">
              <div className="flex gap-2">
                <input value={newService.name_en} onChange={(e) => setNewService({ ...newService, name_en: e.target.value })} placeholder={t('mk.tractorServiceNamePlaceholder')} className="flex-1 min-w-0 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
                <input value={newService.name_ur} onChange={(e) => setNewService({ ...newService, name_ur: e.target.value })} placeholder={t('mk.tractorServiceNameUrPlaceholder')} dir="rtl" className="flex-1 min-w-0 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
              </div>
              <div className="flex gap-2">
                <input type="number" value={newService.rate_pkr} onChange={(e) => setNewService({ ...newService, rate_pkr: e.target.value })} placeholder={t('mk.tractorServiceRatePlaceholder')} className="flex-1 min-w-0 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                <button onClick={saveService} disabled={savingService || !newService.name_en.trim() || !newService.name_ur.trim() || !newService.rate_pkr}
                  className="px-4 py-2 rounded-lg bg-[#166534] text-white font-sans text-[13px] font-semibold cursor-pointer disabled:opacity-50 shrink-0">
                  {t('action.save')}
                </button>
              </div>
            </div>
          </div>
        </MobilityBottomSheet>
      )}

      {docsVehicle && (
        <MobilityBottomSheet title={`${t('mv.complianceDocsHeading')} · ${docsVehicle.label}`} onClose={() => setDocsVehicle(null)}>
          <div className="flex flex-col gap-3">
            {DOC_TYPES.map((docType) => {
              const existing = docs.find((d) => d.document_type === docType)
              return (
                <div key={docType} className="border border-[#e5e2d0] rounded-xl p-3">
                  <div className="flex items-center justify-between gap-2 mb-2">
                    <span className="font-sans text-[13px] font-semibold text-[#1e293b]">{t(`mv.docType.${docType}`)}</span>
                    {existing && (
                      <span className="shrink-0 px-2 py-0.5 rounded-full font-sans text-[9.5px] font-bold"
                        style={{
                          background: existing.status === 'expired' ? '#FEF2F2' : existing.status === 'expiring_soon' ? '#FFFBEB' : '#F0FDF4',
                          color: existing.status === 'expired' ? '#b91c1c' : existing.status === 'expiring_soon' ? '#b45309' : '#166534',
                        }}>
                        {existing.status === 'expired' ? t('mv.docStatusExpired') : existing.status === 'expiring_soon' ? t('mv.docStatusExpiringSoon') : t('mv.docStatusValid')}
                      </span>
                    )}
                  </div>
                  {existing && <p className="font-sans text-[11px] text-[#64748b] mb-2">{t('mv.expiresOnLabel')}: <bdi dir="ltr" className="ltr-num">{existing.expiry_date}</bdi></p>}
                  <div className="flex gap-2 mb-2">
                    <input type="date" value={docDraftDate[docType] ?? ''} onChange={(e) => setDocDraftDate((d) => ({ ...d, [docType]: e.target.value }))}
                      className="flex-1 px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
                    <button onClick={() => saveDoc(docType)} disabled={savingDoc === docType} className="shrink-0 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                      {savingDoc === docType ? t('action.loading') : t('action.save')}
                    </button>
                  </div>
                  <DonationReceiptUpload bucket="vehicle_compliance_documents" label={t('mv.uploadDocumentLabel')} required={false} onUpload={(path) => saveDocFile(docType, path)} />
                </div>
              )
            })}
          </div>
        </MobilityBottomSheet>
      )}

      {assignDriverVehicle && (
        <MobilityBottomSheet title={`${t('mv.assignDriverBtn')} · ${assignDriverVehicle.label}`} onClose={() => setAssignDriverVehicle(null)}>
          {drivers.length === 0 ? (
            <p className="font-sans text-[12.5px] text-[#94a3b8] text-center py-6">{t('mv.noFleetDriversHint')}</p>
          ) : (
            <>
              <label className="block font-sans text-[11px] font-bold text-[#64748b] mb-1.5 uppercase tracking-[0.05em]">{t('mv.primaryDriverLabel')}</label>
              <select value={assignDriverChoice} onChange={(e) => setAssignDriverChoice(e.target.value)}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-3">
                <option value="">—</option>
                {drivers.map((d) => <option key={d.id} value={d.id}>{d.full_name}</option>)}
              </select>
              <button onClick={saveAssignDriver} disabled={savingDriver || !assignDriverChoice}
                className="w-full px-4 py-2.5 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
                {savingDriver ? t('action.loading') : t('action.save')}
              </button>
            </>
          )}
        </MobilityBottomSheet>
      )}

      {showAddMachine && (
        <MobilityBottomSheet title={t('mv.addMachineBtn')} onClose={() => { setShowAddMachine(false); setSelectedDefaultImage(null) }}>
          <FleetFormGrid>
            <FleetFormField label={t('mv.vehicleCategoryLabel')} full>
              <select value={machineForm.category_id} onChange={(e) => { setMachineForm({ ...machineForm, category_id: e.target.value }); setSelectedDefaultImage(null) }} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                <option value="">—</option>
                {categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </FleetFormField>
            {selectedCategory && DEFAULT_MACHINE_IMAGES.some((d) => d.categoryKeys.includes(selectedCategory.key)) && (
              <FleetFormField label={t('mv.chooseMachinePhotoLabel')} optional full>
                <div className="grid grid-cols-3 gap-2">
                  {DEFAULT_MACHINE_IMAGES.filter((d) => d.categoryKeys.includes(selectedCategory.key)).map((d) => (
                    <button key={d.key} type="button" onClick={() => setSelectedDefaultImage(selectedDefaultImage === d.url ? null : d.url)}
                      className={`rounded-lg border-2 overflow-hidden cursor-pointer bg-white ${selectedDefaultImage === d.url ? 'border-[#166534]' : 'border-[#e5e2d0]'}`}>
                      <div className="aspect-square flex items-center justify-center overflow-hidden p-1">
                        {/* eslint-disable-next-line @next/next/no-img-element */}
                        <img src={d.url} alt="" className="w-full h-full object-contain" />
                      </div>
                      <p className="font-sans text-[10px] text-center py-1 text-[#64748b]">{t(d.labelKey)}</p>
                    </button>
                  ))}
                </div>
              </FleetFormField>
            )}
            <FleetFormField label={t('vr.modelSearchPlaceholder')}>
              <input value={machineForm.model} onChange={(e) => setMachineForm({ ...machineForm, model: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('vr.vehicleNumberPlaceholder')} optional>
              <input value={machineForm.vehicle_number} onChange={(e) => setMachineForm({ ...machineForm, vehicle_number: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>

            {selectedCategory?.key === 'machinery' && (
              <>
                <FleetFormField label={t('mv.machineryHourlyRateLabel')}>
                  <input type="number" value={machineForm.machinery_hourly_rate_pkr} onChange={(e) => setMachineForm({ ...machineForm, machinery_hourly_rate_pkr: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                </FleetFormField>
                <FleetFormField label={t('mv.machineryMinHoursLabel')}>
                  <input type="number" value={machineForm.machinery_min_hours} onChange={(e) => setMachineForm({ ...machineForm, machinery_min_hours: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                </FleetFormField>
                <FleetFormField label={t('mv.machineryMobilizationFeeLabel')} full>
                  <input type="number" value={machineForm.machinery_mobilization_fee_pkr} onChange={(e) => setMachineForm({ ...machineForm, machinery_mobilization_fee_pkr: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                </FleetFormField>
              </>
            )}
            {selectedCategory?.key === 'loader' && (
              <FleetFormField label={t('mv.loaderTripRateLabel')} full>
                <input type="number" value={machineForm.loader_trip_rate_pkr} onChange={(e) => setMachineForm({ ...machineForm, loader_trip_rate_pkr: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
              </FleetFormField>
            )}
            {selectedCategory?.key === 'tractor' && (
              <p className="col-span-2 font-sans text-[11px] text-[#94a3b8]">{t('mv.tractorServicesAfterAddHint')}</p>
            )}

            <FleetFormField label={t('mv.primaryDriverLabel')} full>
              <select value={machineForm.primary_driver_fleet_staff_id} onChange={(e) => setMachineForm({ ...machineForm, primary_driver_fleet_staff_id: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                <option value="">{t('mv.noDriverYetOption')}</option>
                {drivers.map((d) => <option key={d.id} value={d.id}>{d.full_name}</option>)}
              </select>
              <p className="font-sans text-[10px] text-[#94a3b8] mt-1">{t('mv.addDriverFirstHint')}</p>
            </FleetFormField>
            <button onClick={createMachine} disabled={savingMachine} className="col-span-2 w-full bg-[#166534] text-white rounded-xl py-2.5 font-sans font-semibold text-[13.5px] cursor-pointer disabled:opacity-50">
              {savingMachine ? t('action.saving') : t('action.save')}
            </button>
          </FleetFormGrid>
        </MobilityBottomSheet>
      )}
    </div>
  )
}
