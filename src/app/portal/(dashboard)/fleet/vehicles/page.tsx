'use client'

// 864/865: "Bus Management" — a fleet owner/staff member could only ever
// edit the catalog settings (color/model/AC/sleeper/hourly-shadi-rental
// toggles, photos) of a vehicle they personally drive, through any
// screen, confirmed live. This lists every fleet vehicle and links each
// into catalog/page.tsx's now-widened ?vehicle=<id> fetch-by-id path.

import Link from 'next/link'
import { useEffect, useState } from 'react'
import { Bus, Plus, Milestone, Settings2, Snowflake, Search, Layers, ShieldAlert, Zap, Wifi, Droplets } from 'lucide-react'
import { FleetPanel, FleetPanelHead, FleetFormGrid, FleetFormField, FleetStat, FleetStatusPill, FleetNoAccess } from '@/components/portal/FleetPanel'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { VehicleCatalogForm } from '@/components/mobility/VehicleCatalogForm'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { DonationReceiptUpload } from '@/components/public/DonationReceiptUpload'
import { SeatPicker } from '@/components/mobility/SeatPicker'
import { BusPhotoManager, type BusPhoto } from '@/components/fleet/BusPhotoManager'

// B13, Dec 29 fix order: "no fitness certificate, route permit,
// insurance or tracker fields with expiry dates" on the add-bus form --
// this reuses the exact document-expiry system fleet/machinery already
// built (vehicle_document_status/set_vehicle_document/
// DonationReceiptUpload), per that page's own comment anticipating this
// reuse; only the DOC_TYPES list differs for a bus/coaster.
const BUS_DOC_TYPES = ['route_permit', 'fitness_certificate', 'insurance', 'tracker_certificate'] as const
interface DocStatus { document_type: string; expiry_date: string; file_url: string | null; status: 'valid' | 'expiring_soon' | 'expired' }

// Same list as BusDetailView.tsx's own FEATURE_KEYS (D6.3) -- kept as a
// separate local copy rather than a shared export since the two files
// don't otherwise share state or a component boundary worth coupling.
const FEATURE_KEYS = ['reading_light', 'cctv', 'curtains', 'blanket', 'water_bottle', 'entertainment_screen', 'music_system', 'first_aid_kit', 'meal']

// D6.4 step 1's "layout cards with a small drawing" -- three tiny
// seat-row glyphs distinguishing 2+2 / 2+1 / sleeper at a glance,
// since the words alone (already shown as the card's label) don't
// convey the actual seating difference to someone who hasn't seen it.
function SeatLayoutGlyph({ layout }: { layout: '2+2' | '2+1' | 'sleeper' }) {
  if (layout === 'sleeper') {
    return (
      <div className="flex gap-1">
        {[0, 1].map((i) => <div key={i} className="w-3 h-5 rounded-sm bg-[#166534]/40" />)}
      </div>
    )
  }
  const rightCount = layout === '2+2' ? 2 : 1
  return (
    <div className="flex items-center gap-1.5">
      <div className="flex gap-0.5">{[0, 1].map((i) => <div key={i} className="w-2 h-2.5 rounded-[1px] bg-[#166534]/40" />)}</div>
      <div className="w-0.5 h-2.5 bg-[#e5e2d0]" />
      <div className="flex gap-0.5">{Array.from({ length: rightCount }).map((_, i) => <div key={i} className="w-2 h-2.5 rounded-[1px] bg-[#166534]/40" />)}</div>
    </div>
  )
}

interface FleetVehicle {
  id: string; owner_name: string; vehicle_type: string; vehicle_number: string | null; portal_user_id: string
  category_name: string | null; category_name_ur?: string | null; vehicle_kind: string | null; total_seats: number | null; is_sleeper: boolean
  model: string | null; model_year: number | null; has_ac: boolean
}
interface VehicleCategory { id: string; name: string; name_ur: string | null }
interface FleetDriver { id: string; portal_user_id: string; full_name: string; routes_assigned_count: number; primary_vehicle_number: string | null; primary_route_label: string | null }
interface ScheduleRow { vehicle_id: string; state: string }
interface MaintenanceOrder { vehicle_id: string; status: string }
interface VehicleDocRow { vehicle_id: string; status: 'valid' | 'expiring_soon' | 'expired' }

// 2026-11-17: Vehicles screen rebuild (design-first plan, screen 3) —
// the mockup's fleet-register table shows a real Availability pill per
// bus. fleet_vehicle_schedule (903) and fleet_maintenance_orders (892)
// already carry this fleet-wide; no new backend concept, just real
// derived state, never fabricated.
// Section 3, overnight order Dec 28 (Rizwan's own ask): 'retired' is
// the one genuinely new state here -- checked first since it
// overrides everything else (a retired bus has no meaningful trip/
// maintenance state anymore). 'maintenance' keeps its existing, wider
// meaning (any open work order, including a merely 'scheduled' future
// visit) -- this pill was always advisory-only; whether a bus in an
// 'in_progress'/'hold' order is actually blocked from new bookings is
// now real (migration 1323's vehicle_is_in_workshop/is_active
// recompute), just not re-derived a second time here.
type Availability = 'retired' | 'on_trip' | 'at_terminal' | 'maintenance' | 'available' | 'no_route'
function availabilityFor(vehicleId: string, schedule: ScheduleRow[], openMaintenance: Set<string>, retiredIds: Set<string>): Availability {
  if (retiredIds.has(vehicleId)) return 'retired'
  if (openMaintenance.has(vehicleId)) return 'maintenance'
  const row = schedule.find((s) => s.vehicle_id === vehicleId)
  if (!row) return 'no_route'
  if (row.state === 'outbound_in_progress' || row.state === 'return_in_progress') return 'on_trip'
  if (row.state === 'waiting_at_destination') return 'at_terminal'
  return 'available'
}
const AVAIL_TONE: Record<Availability, 'blue' | 'red' | 'green' | 'gray'> = {
  retired: 'gray', on_trip: 'blue', at_terminal: 'blue', maintenance: 'red', available: 'green', no_route: 'gray',
}
const AVAIL_LABEL_KEY: Record<Availability, string> = {
  retired: 'mv.availRetiredLabel', on_trip: 'mv.availOnTripLabel', at_terminal: 'mv.availAtTerminalLabel', maintenance: 'mv.availMaintenanceLabel',
  available: 'mv.availAvailableLabel', no_route: 'mv.availNoRouteLabel',
}

// Worst status wins: expired > expiring_soon > valid > not set.
type DocState = 'expired' | 'expiring_soon' | 'valid' | 'not_set'
function docStateFor(vehicleId: string, docs: VehicleDocRow[]): DocState {
  const rows = docs.filter((d) => d.vehicle_id === vehicleId)
  if (rows.some((r) => r.status === 'expired')) return 'expired'
  if (rows.some((r) => r.status === 'expiring_soon')) return 'expiring_soon'
  if (rows.length > 0) return 'valid'
  return 'not_set'
}
const DOC_TONE: Record<DocState, 'red' | 'amber' | 'green' | 'gray'> = { expired: 'red', expiring_soon: 'amber', valid: 'green', not_set: 'gray' }
const DOC_LABEL_KEY: Record<DocState, string> = {
  expired: 'mv.docStatusExpired', expiring_soon: 'mv.docStatusExpiringSoon', valid: 'mv.docStatusValid', not_set: 'mv.docStatusNotSet',
}

const emptyBusForm = { category_id: '', model: '', color: '', vehicle_number: '', total_seats: '', has_ac: false, model_year: '', primary_driver_fleet_staff_id: '', seat_layout: '' }

// 2026-11-17: real complaint — "how to know which driver is where
// from this window during selecting driver?" A bare name + a route
// count gave no indication of which vehicle a driver actually drives
// or what route it's currently running.
function driverWhereLabel(d: FleetDriver, t: (k: string) => string): string {
  // 2026-12-23: second fix-list item 8 — this borrowed the driver's own
  // first-person "No vehicle is assigned to you yet." sentence as a
  // dropdown option qualifier ("QA Driver X · No vehicle is assigned to
  // you yet."), a sentence written for a very different screen. A short
  // third-person phrase fits an option label instead.
  if (!d.primary_vehicle_number) return t('mv.driverUnassignedOptionHint')
  return d.primary_route_label ? `${d.primary_vehicle_number} · ${d.primary_route_label}` : `${d.primary_vehicle_number} · ${t('mv.noActiveRouteHint')}`
}

export default function FleetVehiclesPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [isOwner, setIsOwner] = useState(false)
  const [staffRole, setStaffRole] = useState<string | null>(null)
  const [vehicles, setVehicles] = useState<FleetVehicle[]>([])
  const [settingsVehicle, setSettingsVehicle] = useState<FleetVehicle | null>(null)
  const [categories, setCategories] = useState<VehicleCategory[]>([])
  const [drivers, setDrivers] = useState<FleetDriver[]>([])
  const [showAddBus, setShowAddBus] = useState(false)
  const [busForm, setBusForm] = useState(emptyBusForm)
  const [savingBus, setSavingBus] = useState(false)
  // D6.4, Dec 28 design order, O-4: "Add / edit bus wizard... 5 steps."
  // Only the bus/coaster categories get the wizard -- same gate as
  // busCategoryNeedsSeatLayout below, since the backend's own
  // create_fleet_vehicle_direct (1310) already only requires seat_layout
  // for those two kinds, and every other category (van/sedan/etc) has
  // no seats/ladies-seats/documents concept worth a 5-step flow for.
  // Steps 2-5 all need a real vehicle id first -- create_fleet_vehicle_direct
  // already returns one (confirmed from its own RETURNS uuid signature,
  // 1310), the frontend had just never captured it before now.
  const [wizardStep, setWizardStep] = useState(1)
  const [wizardVehicleId, setWizardVehicleId] = useState<string | null>(null)
  const [wizardLadiesSeats, setWizardLadiesSeats] = useState<number[]>([])
  const [savingWizardSeats, setSavingWizardSeats] = useState(false)
  const [wizardAmenities, setWizardAmenities] = useState({ has_charging: false, has_wifi: false, has_toilet: false, other_features: [] as string[] })
  const [savingWizardAmenities, setSavingWizardAmenities] = useState(false)
  const [wizardPhotos, setWizardPhotos] = useState<BusPhoto[]>([])
  const [wizardDocs, setWizardDocs] = useState<DocStatus[]>([])
  const [wizardDocDraftDate, setWizardDocDraftDate] = useState<Record<string, string>>({})
  const [savingWizardDoc, setSavingWizardDoc] = useState<string | null>(null)
  const [schedule, setSchedule] = useState<ScheduleRow[]>([])
  const [openMaintenance, setOpenMaintenance] = useState<Set<string>>(new Set())
  const [retiredIds, setRetiredIds] = useState<Set<string>>(new Set())
  const [pendingRetire, setPendingRetire] = useState<FleetVehicle | null>(null)
  const [retireRefundPrompt, setRetireRefundPrompt] = useState<FleetVehicle | null>(null)
  const [retiring, setRetiring] = useState(false)
  const [docs, setDocs] = useState<VehicleDocRow[]>([])
  // 2026-11-18: real gap caught on review — the mockup's Fleet register
  // panel has a search box + vehicle-type filter; this page had neither.
  const [searchQuery, setSearchQuery] = useState('')
  const [kindFilter, setKindFilter] = useState('')
  // Part E Stage E6, D6.2: spec's own filter-chip row -- سب/سڑک پر/
  // ٹرمینل پر/مرمت میں/کاغذات ختم. Every underlying state already
  // existed (availabilityFor/docStateFor, built for the stat row
  // above and the pills on each card) -- this just exposes it as a
  // filter instead of only a read-only label.
  const [statusFilter, setStatusFilter] = useState<'all' | 'on_trip' | 'at_terminal' | 'maintenance' | 'docs_expired'>('all')
  const [pendingReassign, setPendingReassign] = useState<{ vehicle: FleetVehicle; fromDriverName: string; toDriverId: string; toDriverName: string } | null>(null)
  const [reassigning, setReassigning] = useState(false)
  const [docsVehicle, setDocsVehicle] = useState<{ vehicle_id: string; label: string } | null>(null)
  const [vehicleDocs, setVehicleDocs] = useState<DocStatus[]>([])
  const [docDraftDate, setDocDraftDate] = useState<Record<string, string>>({})
  const [savingDoc, setSavingDoc] = useState<string | null>(null)

  const loadVehicleDocs = async (vehicleId: string) => {
    const { data } = await supabase.rpc('vehicle_document_status', { p_vehicle_id: vehicleId })
    setVehicleDocs((data ?? []) as DocStatus[])
  }
  const openDocs = (vehicleId: string, label: string) => {
    setDocsVehicle({ vehicle_id: vehicleId, label })
    setDocDraftDate({})
    loadVehicleDocs(vehicleId)
  }
  const saveVehicleDoc = async (docType: string) => {
    if (!docsVehicle) return
    const date = docDraftDate[docType]
    if (!date) { toast.error(t('mv.enterExpiryDateError')); return }
    setSavingDoc(docType)
    const { error } = await supabase.rpc('set_vehicle_document', { p_vehicle_id: docsVehicle.vehicle_id, p_document_type: docType, p_expiry_date: date })
    setSavingDoc(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('g.saveChanges'))
    setDocDraftDate((d) => ({ ...d, [docType]: '' }))
    loadVehicleDocs(docsVehicle.vehicle_id)
  }
  const saveVehicleDocFile = async (docType: string, path: string) => {
    if (!docsVehicle || !path) return
    const existing = vehicleDocs.find((d) => d.document_type === docType)
    const expiryDate = existing?.expiry_date ?? docDraftDate[docType]
    if (!expiryDate) { toast.error(t('mv.enterExpiryDateFirstError')); return }
    const { error } = await supabase.rpc('set_vehicle_document', { p_vehicle_id: docsVehicle.vehicle_id, p_document_type: docType, p_expiry_date: expiryDate, p_file_url: path })
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.documentUploadedToast'))
    loadVehicleDocs(docsVehicle.vehicle_id)
  }

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner?: boolean; role?: string | null } | null
    setFleetId(f?.fleet_id ?? null)
    setIsOwner(!!f?.is_owner)
    setStaffRole(f?.role ?? null)
    // 1.1, 2026-12-24: terminal staff could still open this page by
    // link and see every fleet vehicle, driver and document -- only
    // the write buttons (add/reassign/settings) were ever hidden.
    // Skip the data entirely for this role.
    if (f && f.role !== 'terminal_staff' && f.role !== 'driver' && f.role !== 'accountant') {
      const [{ data: v }, { data: cats }, { data: drv }, { data: sched }, { data: maint }, { data: docRows }] = await Promise.all([
        supabase.rpc('my_fleet_vehicles'),
        supabase.from('vehicle_categories').select('id, name, name_ur').eq('is_active', true).in('name', ['Bus', 'Coaster']),
        supabase.rpc('my_fleet_drivers', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_vehicle_schedule', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_maintenance_orders', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_vehicle_documents', { p_fleet_id: f.fleet_id }),
      ])
      setVehicles((v ?? []) as FleetVehicle[])
      setCategories((cats ?? []) as VehicleCategory[])
      setDrivers((drv ?? []) as FleetDriver[])
      setSchedule((sched ?? []) as ScheduleRow[])
      setOpenMaintenance(new Set(((maint ?? []) as MaintenanceOrder[]).filter((m) => m.status !== 'completed').map((m) => m.vehicle_id)))
      setDocs((docRows ?? []) as VehicleDocRow[])
      // Section 3, Dec 28: retired_at isn't on my_fleet_vehicles' own
      // return shape -- a separate, narrow read rather than widening
      // that RPC for one new field this page alone needs so far.
      const vehicleIds = ((v ?? []) as FleetVehicle[]).map((row) => row.id)
      if (vehicleIds.length > 0) {
        const { data: retiredRows } = await supabase.from('vehicles').select('id, retired_at').in('id', vehicleIds).not('retired_at', 'is', null)
        setRetiredIds(new Set(((retiredRows ?? []) as Array<{ id: string }>).map((r) => r.id)))
      }
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  // 888: "Add a bus" used to link to the driver-invite page — confirmed
  // live, that only lets someone ELSE self-register their own vehicle.
  // This creates the vehicle directly, right now, owner-authored.
  const selectedBusCategoryName = categories.find((c) => c.id === busForm.category_id)?.name
  const busCategoryNeedsSeatLayout = selectedBusCategoryName === 'Bus' || selectedBusCategoryName === 'Coaster'

  const createBus = async () => {
    if (!busForm.category_id || !busForm.total_seats) { toast.error(t('mv.busCategorySeatsRequiredError')); return }
    // D, Dec 27 fix order: registration number was optional here even
    // though the table already enforces it's unique (mig 1131) -- a
    // bus with no plate on file couldn't be told apart from another.
    if (!busForm.vehicle_number.trim()) { toast.error(t('mv.busVehicleNumberRequiredError')); return }
    // D continuation, Dec 28: a bus/coaster's seating can't be told
    // apart from total_seats alone (2+1 business class vs a sleeper
    // coach of the same count) -- required at creation, same as the
    // backend's own check in create_fleet_vehicle_direct (1310).
    if (busCategoryNeedsSeatLayout && !busForm.seat_layout) { toast.error(t('mv.seatLayoutRequiredError')); return }
    setSavingBus(true)
    const { data: newId, error } = await supabase.rpc('create_fleet_vehicle_direct', {
      p_fleet_id: fleetId, p_category_id: busForm.category_id, p_model: busForm.model || null, p_color: busForm.color || null,
      p_vehicle_number: busForm.vehicle_number || null, p_total_seats: Number(busForm.total_seats), p_has_ac: busForm.has_ac,
      p_model_year: busForm.model_year ? Number(busForm.model_year) : null, p_primary_driver_fleet_staff_id: busForm.primary_driver_fleet_staff_id || null,
      p_seat_layout: busForm.seat_layout || null,
    })
    setSavingBus(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.busAddedToast'))
    // D6.4: a bus/coaster walks into the rest of the 5-step wizard
    // (seats -> amenities -> photos -> documents) on this same vehicle
    // id -- create_fleet_vehicle_direct already returns it (1310's own
    // RETURNS uuid), this is the first call site to actually use it.
    // Every other category finishes here exactly as before.
    if (busCategoryNeedsSeatLayout && newId) {
      setWizardVehicleId(newId as string)
      setWizardStep(2)
      load()
      return
    }
    setShowAddBus(false)
    setBusForm(emptyBusForm)
    load()
  }

  const finishBusWizard = () => {
    setShowAddBus(false)
    setBusForm(emptyBusForm)
    setWizardStep(1)
    setWizardVehicleId(null)
    setWizardLadiesSeats([])
    setWizardAmenities({ has_charging: false, has_wifi: false, has_toilet: false, other_features: [] })
    setWizardPhotos([])
    setWizardDocs([])
    setWizardDocDraftDate({})
    load()
  }

  const saveWizardLadiesSeats = async () => {
    if (!wizardVehicleId) return
    setSavingWizardSeats(true)
    const { error } = await supabase.rpc('set_vehicle_ladies_seats', { p_vehicle_id: wizardVehicleId, p_seat_numbers: wizardLadiesSeats })
    setSavingWizardSeats(false)
    if (error) { toast.error(friendlyError(error)); return }
    setWizardStep(3)
  }

  const saveWizardAmenities = async () => {
    if (!wizardVehicleId) return
    setSavingWizardAmenities(true)
    const { error } = await supabase.rpc('set_vehicle_amenities', {
      p_vehicle_id: wizardVehicleId, p_has_ac: busForm.has_ac, p_has_charging: wizardAmenities.has_charging,
      p_has_wifi: wizardAmenities.has_wifi, p_has_toilet: wizardAmenities.has_toilet, p_is_sleeper: busForm.seat_layout === 'sleeper',
      // Keeps the seat_layout this bus was created with -- set_vehicle_amenities
      // (1206) unconditionally overwrites the column, a null here would
      // silently wipe out what step 1 just set.
      p_seat_layout: busForm.seat_layout || null, p_other_features: wizardAmenities.other_features,
    })
    setSavingWizardAmenities(false)
    if (error) { toast.error(friendlyError(error)); return }
    setWizardStep(4)
  }

  const toggleWizardFeature = (key: string) => {
    setWizardAmenities((f) => ({ ...f, other_features: f.other_features.includes(key) ? f.other_features.filter((k) => k !== key) : [...f.other_features, key] }))
  }

  const saveWizardDoc = async (docType: string) => {
    if (!wizardVehicleId) return
    const date = wizardDocDraftDate[docType]
    if (!date) return
    setSavingWizardDoc(docType)
    const { error } = await supabase.rpc('set_vehicle_document', { p_vehicle_id: wizardVehicleId, p_document_type: docType, p_expiry_date: date })
    setSavingWizardDoc(null)
    if (error) { toast.error(friendlyError(error)); return }
    const { data } = await supabase.rpc('vehicle_document_status', { p_vehicle_id: wizardVehicleId })
    setWizardDocs((data ?? []) as DocStatus[])
  }

  const saveWizardDocFile = async (docType: string, path: string) => {
    if (!wizardVehicleId) return
    const expiryDate = wizardDocDraftDate[docType] || wizardDocs.find((d) => d.document_type === docType)?.expiry_date
    if (!expiryDate) { toast.error(t('mv.setExpiryDateFirstError')); return }
    const { error } = await supabase.rpc('set_vehicle_document', { p_vehicle_id: wizardVehicleId, p_document_type: docType, p_expiry_date: expiryDate, p_file_url: path })
    if (error) { toast.error(friendlyError(error)); return }
    const { data } = await supabase.rpc('vehicle_document_status', { p_vehicle_id: wizardVehicleId })
    setWizardDocs((data ?? []) as DocStatus[])
  }

  // 893: the actual fix for "there is no way staff can add the driver
  // for a route" — a vehicle's driver was previously fixed forever to
  // whoever happened to self-register it. Now a real, repeatable
  // reassignment, owner/non-driver-staff only (can_administer_vehicle).
  const reassignDriver = async (vehicleId: string, fleetStaffId: string) => {
    if (!fleetStaffId) return
    const { error } = await supabase.rpc('set_vehicle_primary_driver', { p_vehicle_id: vehicleId, p_fleet_staff_id: fleetStaffId })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.driverReassignedToast'))
    load()
  }

  // 1.3, 2026-12-24: this dropdown reassigned the instant a new name was
  // picked -- a confirm step first, spelling out the change. The RPC
  // itself already writes to the fleet's own audit log (893), so no
  // backend change was needed for this part.
  const confirmReassign = async () => {
    if (!pendingReassign) return
    setReassigning(true)
    await reassignDriver(pendingReassign.vehicle.id, pendingReassign.toDriverId)
    setReassigning(false)
    setPendingReassign(null)
  }

  // Section 3, Dec 28: retiring a bus with real future bookings asks
  // for a handling choice (migration 1323) -- no "swap to another bus"
  // picker built yet in this pass (that's a bigger, separate UI; the
  // backend primitive, swap_route_vehicle, is ready for it), so this
  // screen offers the other real option a bus owner can act on alone
  // right now: cancel and refund those seats, with its own separate
  // confirmation before actually doing that.
  const confirmRetire = async () => {
    if (!pendingRetire) return
    setRetiring(true)
    const { error } = await supabase.rpc('retire_vehicle', { p_vehicle_id: pendingRetire.id, p_reason: t('mv.retiredByOwnerReason') })
    setRetiring(false)
    if (error && /upcoming booked seat/i.test(error.message)) {
      setRetireRefundPrompt(pendingRetire)
      return
    }
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.vehicleRetiredToast'))
    setPendingRetire(null)
    load()
  }

  const confirmRetireWithRefund = async () => {
    if (!retireRefundPrompt) return
    setRetiring(true)
    const { error } = await supabase.rpc('retire_vehicle', {
      p_vehicle_id: retireRefundPrompt.id, p_reason: t('mv.retiredByOwnerReason'), p_handling: 'refund',
    })
    setRetiring(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.vehicleRetiredToast'))
    setRetireRefundPrompt(null)
    setPendingRetire(null)
    load()
  }

  const returnToService = async (v: FleetVehicle) => {
    setRetiring(true)
    const { error } = await supabase.rpc('unretire_vehicle', { p_vehicle_id: v.id })
    setRetiring(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.vehicleReturnedToServiceToast'))
    load()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>
  if (staffRole === 'terminal_staff') return <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.terminalStaffNoVehiclesAccessHint')} backLabel={t('mv.backToBoardBtn')} />
  // D5, Dec 27 fix order: driver and accountant could still open this
  // page by link and see every fleet vehicle, driver and document --
  // neither role has this link in their own nav (ACCOUNTANT_ALLOWED_
  // HREFS/fleetChildrenForRole in PortalSidebar.tsx), only the write
  // buttons were gated via canAdminister below.
  if (staffRole === 'driver' || staffRole === 'accountant') {
    return <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.noVehiclesAccessHint')} backLabel={t('mv.backToBoardBtn')} />
  }

  // S1 fix, 2026-12-24: zero role gating existed on this page — a
  // terminal_staff could trigger "Add a bus," reassign any vehicle's
  // driver, or open any vehicle's settings. Those writes were already
  // blocked server-side (can_administer_vehicle / real-owner-only), but
  // the buttons themselves rendered regardless.
  const canAdminister = isOwner || staffRole === 'fleet_manager'

  const q = searchQuery.trim().toLowerCase()
  // G8, Dec 27 fix order: this filtered (and the dropdown below
  // listed) vehicle_kind -- a broad backend grouping shared by every
  // van, hiace, coaster AND bus alike (all booked with seat numbers
  // the same way), never meant as a user-facing "what kind of vehicle
  // is this" label. A 32-seat bus sorted into the same bucket as a
  // 7-seat van and showed its raw, untranslated value ("van") in the
  // filter. category_name is what the vehicle's own card already
  // correctly shows (line ~280) -- filtering by that instead gives
  // each category its own real, specific option.
  const filteredVehicles = vehicles.filter((v) =>
    (!kindFilter || (v.category_name ?? v.vehicle_type) === kindFilter) &&
    (!q || (v.vehicle_number ?? '').toLowerCase().includes(q) || v.owner_name.toLowerCase().includes(q) || (v.category_name ?? v.vehicle_type).toLowerCase().includes(q)) &&
    (statusFilter === 'all'
      || (statusFilter === 'docs_expired' ? docStateFor(v.id, docs) === 'expired' : availabilityFor(v.id, schedule, openMaintenance, retiredIds) === statusFilter))
  )
  const STATUS_CHIPS: { key: typeof statusFilter; labelKey: string }[] = [
    { key: 'all', labelKey: 'mv.statusFilterAll' },
    { key: 'on_trip', labelKey: 'mv.statusFilterOnTrip' },
    { key: 'at_terminal', labelKey: 'mv.statusFilterAtTerminal' },
    { key: 'maintenance', labelKey: 'mv.statusFilterMaintenance' },
    { key: 'docs_expired', labelKey: 'mv.statusFilterDocsExpired' },
  ]
  const vehicleKinds = Array.from(new Set(vehicles.map((v) => v.category_name ?? v.vehicle_type).filter((k): k is string => !!k)))
  const vehicleKindLabel = (k: string) => {
    const v = vehicles.find((v) => (v.category_name ?? v.vehicle_type) === k)
    return (isUrdu && v?.category_name_ur ? v.category_name_ur : k)
  }

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center justify-between gap-2">
        <h1 className="t-title text-dp-primary flex items-center gap-2"><Bus size={19} /> {t('mv.busManagementHeading')}</h1>
        <div className="flex items-center gap-1.5 shrink-0">
          <Link href="/portal/fleet/offers" className="flex items-center gap-1.5 px-3 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#166534]">
            <Layers size={13} /> {t('mv.serviceCatalogueLink')}
          </Link>
          {canAdminister && (
            <button onClick={() => setShowAddBus(true)} className="flex items-center gap-1.5 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer">
              <Plus size={13} /> {t('mv.addBusBtn')}
            </button>
          )}
        </div>
      </div>
      <p className="font-sans text-[11px] text-[#64748b] -mt-2">{t('mv.addBusHint')}</p>
      <Link href="/portal/fleet/invite" className="font-sans text-[11.5px] font-semibold text-[#166534] -mt-1.5">{t('mv.inviteDriverHeading')} →</Link>

      <div className="grid grid-cols-2 gap-2.5">
        <FleetStat label={t('mv.statTotalVehiclesLabel')} value={vehicles.length} icon={<Bus size={12} />} />
        <FleetStat label={t('mv.statAvailableForScheduleLabel')} value={vehicles.filter((v) => availabilityFor(v.id, schedule, openMaintenance, retiredIds) === 'available').length} />
        <FleetStat label={t('mv.statInMaintenanceLabel')} value={vehicles.filter((v) => openMaintenance.has(v.id)).length} valueClassName="text-[#b45309]" />
        <FleetStat label={t('mv.statDocsExpiringLabel')} value={vehicles.filter((v) => ['expiring_soon', 'expired'].includes(docStateFor(v.id, docs))).length} valueClassName="text-[#b91c1c]" />
      </div>

      <FleetPanel>
        <FleetPanelHead icon={<Bus size={14} />} title={t('mv.busManagementHeading')} description={t('mv.panelDesc.vehicles')}
          action={<span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10px] font-bold ltr-num">{vehicles.length}</span>} />
      {vehicles.length > 0 && (
        <div className="flex gap-1.5 p-3 pb-0">
          <div className="relative flex-1">
            <Search size={13} className="absolute top-1/2 -translate-y-1/2 start-2.5 text-[#94a3b8]" />
            <input value={searchQuery} onChange={(e) => setSearchQuery(e.target.value)} placeholder={t('mv.searchVehiclesPlaceholder')}
              className="w-full ps-8 pe-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]" />
          </div>
          {vehicleKinds.length > 1 && (
            <select value={kindFilter} onChange={(e) => setKindFilter(e.target.value)} className="px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] shrink-0">
              <option value="">{t('mv.allVehicleKindsOption')}</option>
              {vehicleKinds.map((k) => <option key={k} value={k}>{vehicleKindLabel(k)}</option>)}
            </select>
          )}
        </div>
      )}
      {vehicles.length > 0 && (
        <div className="flex gap-1.5 px-3 pb-3 pt-2 overflow-x-auto">
          {STATUS_CHIPS.map((c) => (
            <button key={c.key} onClick={() => setStatusFilter(c.key)}
              className={`px-2.5 py-1 rounded-full font-sans text-[11px] font-semibold whitespace-nowrap shrink-0 cursor-pointer ${statusFilter === c.key ? 'bg-[#166534] text-white' : 'bg-[#F9F9F6] text-[#64748b] border border-[#e5e2d0]'}`}>
              {t(c.labelKey)}
            </button>
          ))}
        </div>
      )}
      {vehicles.length === 0 ? (
        <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noVehiclesYetHint')}</p>
      ) : filteredVehicles.length === 0 ? (
        <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noMatchingVehiclesHint')}</p>
      ) : (
        <div className="flex flex-col divide-y divide-[#f1f5f9]">
          {filteredVehicles.map((v) => (
            <div key={v.id} className="px-3.5 py-3">
              {/* 2026-11-16: real complaint — "Bus Management" showed the
                  driver's personal name as the bus's primary identifier.
                  A bus is identified by its registration first, same
                  rule fleet/drivers (875) already follows; the driver's
                  name moves to the secondary line. */}
              <div className="flex items-center gap-2.5">
                <span className="w-8 h-8 rounded-lg bg-[#F0FDF4] text-[#166534] flex items-center justify-center shrink-0"><Bus size={15} /></span>
                <div className="min-w-0 flex-1">
                  <p className="font-sans text-[13.5px] font-bold text-[#1e293b] truncate">{v.vehicle_number ? <bdi dir="ltr" className="ltr-num">{v.vehicle_number}</bdi> : (isUrdu && v.category_name_ur ? v.category_name_ur : v.vehicle_type)}</p>
                  <p className="font-sans text-[11.5px] text-[#64748b]">
                    {/* B12, Dec 29 fix order: "type 'Bus/Coaster' English" -- my_fleet_vehicles() (1347) now also selects category_name_ur. */}
                    {(isUrdu && v.category_name_ur ? v.category_name_ur : v.category_name) || v.vehicle_type} · {v.owner_name}
                    {v.total_seats != null && ` · ${t(v.is_sleeper ? 'mv.berthsSleeperSuffixLabel' : 'mv.seatsSuffixLabel').replace('{n}', String(v.total_seats))}`}
                    {v.has_ac && <span className="inline-flex items-center gap-0.5 ms-1 text-[#1d4ed8]"><Snowflake size={10} className="inline" /> {t('mv.acBadgeLabel')}</span>}
                  </p>
                </div>
              </div>
              <div className="flex items-center gap-1.5 mt-2">
                <FleetStatusPill tone={DOC_TONE[docStateFor(v.id, docs)]}>{t(DOC_LABEL_KEY[docStateFor(v.id, docs)])}</FleetStatusPill>
                <FleetStatusPill tone={AVAIL_TONE[availabilityFor(v.id, schedule, openMaintenance, retiredIds)]}>{t(AVAIL_LABEL_KEY[availabilityFor(v.id, schedule, openMaintenance, retiredIds)])}</FleetStatusPill>
                {canAdminister && (
                  <button onClick={() => openDocs(v.id, v.vehicle_number || v.vehicle_type)}
                    className="flex items-center gap-1 px-1.5 py-0.5 rounded-lg border border-[#e5e2d0] font-sans text-[10px] font-semibold text-[#166534] cursor-pointer">
                    <ShieldAlert size={10} /> {t('mv.manageDocumentsBtn')}
                  </button>
                )}
                <Link href={`/portal/fleet/bus/${v.id}`} className="ms-auto font-sans text-[11px] font-bold text-dp-secondary">{t('mv.viewBusPageLink')}</Link>
              </div>
              {drivers.length > 0 && (
                canAdminister ? (
                  <select value={drivers.find((d) => d.portal_user_id === v.portal_user_id)?.id ?? ''} onChange={(e) => {
                      const toDriver = drivers.find((d) => d.id === e.target.value)
                      if (!toDriver) return
                      const fromDriverName = drivers.find((d) => d.portal_user_id === v.portal_user_id)?.full_name ?? t('mv.noDriverYetOption')
                      setPendingReassign({ vehicle: v, fromDriverName, toDriverId: toDriver.id, toDriverName: toDriver.full_name })
                    }}
                    className="mt-2 w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px]">
                    <option value="">{t('mv.noDriverYetOption')}</option>
                    {drivers.map((d) => <option key={d.id} value={d.id}>{d.full_name} · {driverWhereLabel(d, t)}</option>)}
                  </select>
                ) : (
                  <p className="mt-2 font-sans text-[11.5px] text-[#64748b]">
                    {drivers.find((d) => d.portal_user_id === v.portal_user_id)?.full_name ?? t('mv.noDriverYetOption')}
                  </p>
                )
              )}
              <div className="flex gap-2 mt-2.5">
                {/* Real bug reported live: this used to navigate clean out
                    of the Fleet shell into my-vehicle's own layout — a
                    different bottom nav entirely — for what's really just
                    a settings form. Opens in place now. "Routes" stays a
                    real page link: that destination is a 1300+ line
                    multi-section screen (stops, schedule, bookings,
                    luggage, ride-group) too large to fold into a popup
                    responsibly in this pass. */}
                {canAdminister && (
                  <button onClick={() => setSettingsVehicle(v)} className="flex-1 flex items-center justify-center gap-1.5 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer">
                    <Settings2 size={13} /> {t('mv.vehicleSettingsBtn')}
                  </button>
                )}
                <Link href={`/portal/my-vehicle/routes?vehicle=${v.id}`} className="flex-1 flex items-center justify-center gap-1.5 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#166534]">
                  <Milestone size={13} /> {t('mv.manageRoutesBtn')}
                </Link>
              </div>
              {canAdminister && (
                retiredIds.has(v.id) ? (
                  <button onClick={() => returnToService(v)} disabled={retiring} className="mt-1.5 w-full py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer disabled:opacity-50">
                    {t('mv.returnToServiceBtn')}
                  </button>
                ) : (
                  <button onClick={() => setPendingRetire(v)} disabled={retiring} className="mt-1.5 w-full py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#b91c1c] cursor-pointer disabled:opacity-50">
                    {t('mv.retireVehicleBtn')}
                  </button>
                )
              )}
            </div>
          ))}
        </div>
      )}
      </FleetPanel>

      {settingsVehicle && (
        <MobilityBottomSheet title={`${t('mv.vehicleSettingsBtn')} · ${settingsVehicle.owner_name}`} onClose={() => setSettingsVehicle(null)}>
          <VehicleCatalogForm vehicleId={settingsVehicle.id} showHeading={false} />
        </MobilityBottomSheet>
      )}

      {pendingReassign && (
        <MobilityBottomSheet title={t('mv.confirmReassignTitle')} onClose={() => setPendingReassign(null)}>
          <p className="font-sans text-[13px] text-[#1e293b] mb-4">
            {t('mv.confirmReassignMessage')
              .replace('{vehicle}', pendingReassign.vehicle.vehicle_number || pendingReassign.vehicle.vehicle_type)
              .replace('{from}', pendingReassign.fromDriverName)
              .replace('{to}', pendingReassign.toDriverName)}
          </p>
          <div className="flex gap-2">
            <button onClick={() => setPendingReassign(null)} disabled={reassigning}
              className="flex-1 py-2 rounded-lg border border-[#e5e2d0] font-sans text-[12.5px] font-semibold text-[#64748b] cursor-pointer disabled:opacity-50">{t('action.cancel')}</button>
            <button onClick={confirmReassign} disabled={reassigning}
              className="flex-1 py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">{reassigning ? t('action.loading') : t('mv.confirmReassignBtn')}</button>
          </div>
        </MobilityBottomSheet>
      )}

      {docsVehicle && (
        <MobilityBottomSheet title={`${t('mv.complianceDocsHeading')} · ${docsVehicle.label}`} onClose={() => setDocsVehicle(null)}>
          <div className="flex flex-col gap-3">
            {BUS_DOC_TYPES.map((docType) => {
              const existing = vehicleDocs.find((d) => d.document_type === docType)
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
                    <button onClick={() => saveVehicleDoc(docType)} disabled={savingDoc === docType} className="shrink-0 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                      {savingDoc === docType ? t('action.loading') : t('action.save')}
                    </button>
                  </div>
                  <DonationReceiptUpload bucket="vehicle_compliance_documents" label={t('mv.uploadDocumentLabel')} required={false} onUpload={(path) => saveVehicleDocFile(docType, path)} />
                </div>
              )
            })}
          </div>
        </MobilityBottomSheet>
      )}

      {showAddBus && (wizardStep === 1 || !wizardVehicleId) && (
        <MobilityBottomSheet title={t('mv.addBusBtn')} onClose={() => setShowAddBus(false)}>
          <FleetFormGrid>
            <FleetFormField label={t('mv.vehicleCategoryLabel')} full>
              <select value={busForm.category_id} onChange={(e) => setBusForm({ ...busForm, category_id: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                <option value="">—</option>
                {/* B13, Dec 29 fix order: "type options English" -- vehicle_categories is already SELECT-granted to authenticated; just never selected name_ur here. */}
                {categories.map((c) => <option key={c.id} value={c.id}>{isUrdu && c.name_ur ? c.name_ur : c.name}</option>)}
              </select>
            </FleetFormField>
            {busCategoryNeedsSeatLayout && (
              <FleetFormField label={`${t('mv.seatLayoutLabel')} *`} full>
                {/* D6.4 step 1: O-4's own "نشستیں" step wants layout
                    CARDS with a drawing -- but create_fleet_vehicle_direct
                    (1310) requires seat_layout in the SAME call that
                    creates the vehicle row, so it can't wait for a later
                    step the way the spec's step split implies. Shown
                    here, in step 1, instead; step 2 below is then free
                    to be exactly what the spec asks for it: the
                    ladies-seat tap-picker on the now-real seat map. */}
                <div className="grid grid-cols-3 gap-2">
                  {([['2+2', 'mv.seatLayout2plus2'], ['2+1', 'mv.seatLayout2plus1'], ['sleeper', 'mv.seatLayoutSleeper']] as const).map(([key, labelKey]) => (
                    <button key={key} type="button" onClick={() => setBusForm({ ...busForm, seat_layout: key })}
                      className={`flex flex-col items-center gap-1.5 rounded-xl border-2 p-2.5 cursor-pointer ${busForm.seat_layout === key ? 'border-[#166534] bg-[#166534]/5' : 'border-[#e5e2d0]'}`}>
                      <SeatLayoutGlyph layout={key} />
                      <span className="font-sans text-[10.5px] font-bold text-[#1e293b] text-center">{t(labelKey)}</span>
                    </button>
                  ))}
                </div>
              </FleetFormField>
            )}
            <FleetFormField label={t('vr.modelSearchPlaceholder')}>
              <input value={busForm.model} onChange={(e) => setBusForm({ ...busForm, model: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('vr.colorPlaceholder')} optional>
              <input value={busForm.color} onChange={(e) => setBusForm({ ...busForm, color: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            {/* B13, Dec 29 fix order: "(اختیاری) *" -- reused vr.vehicleNumberPlaceholder (written for the driver self-registration flow, where this genuinely is optional) with a required-asterisk appended, so the label claimed optional and required in the same breath. This field became mandatory here at fix D (Dec 27); own label instead of reusing a contradictory one. */}
            <FleetFormField label={`${t('mv.vehicleNumberRequiredLabel')} *`}>
              <input value={busForm.vehicle_number} onChange={(e) => setBusForm({ ...busForm, vehicle_number: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <FleetFormField label={t('mv.modelYearLabel')}>
              <input type="number" value={busForm.model_year} onChange={(e) => setBusForm({ ...busForm, model_year: e.target.value })} placeholder="2022" className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <FleetFormField label={t('vr.totalSeatsPlaceholder')}>
              <input type="number" value={busForm.total_seats} onChange={(e) => setBusForm({ ...busForm, total_seats: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <div className="flex items-end min-w-0">
              <label className="flex items-center gap-2 font-sans text-[12.5px] text-[#1e293b] pb-2.5">
                <input type="checkbox" checked={busForm.has_ac} onChange={(e) => setBusForm({ ...busForm, has_ac: e.target.checked })} className="accent-[#166534]" /> {t('mv.hasAcLabel')}
              </label>
            </div>
            <FleetFormField label={t('mv.primaryDriverLabel')} full>
              <select value={busForm.primary_driver_fleet_staff_id} onChange={(e) => setBusForm({ ...busForm, primary_driver_fleet_staff_id: e.target.value })} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                <option value="">{t('mv.noDriverYetOption')}</option>
                {/* D, Dec 27 fix order: this picker listed every driver,
                    including those already primary on another vehicle --
                    picking one here silently left their real bus
                    driverless. A new bus can only start with a driver
                    who isn't already running one; reassigning an
                    existing vehicle's driver is still the separate
                    control above (line ~301), which intentionally shows
                    everyone. */}
                {drivers.filter((d) => !d.primary_vehicle_number).map((d) => <option key={d.id} value={d.id}>{d.full_name}</option>)}
              </select>
              {drivers.filter((d) => !d.primary_vehicle_number).length === 0 && (
                <p className="font-sans text-[10px] text-[#94a3b8] mt-1">{t('mv.addDriverFirstHint')}</p>
              )}
            </FleetFormField>
            <button onClick={createBus} disabled={savingBus} className="col-span-2 w-full bg-[#166534] text-white rounded-xl py-2.5 font-sans font-semibold text-[13.5px] cursor-pointer disabled:opacity-50">
              {savingBus ? t('action.saving') : busCategoryNeedsSeatLayout ? t('mv.wizardNextBtn') : t('action.save')}
            </button>
          </FleetFormGrid>
        </MobilityBottomSheet>
      )}

      {showAddBus && wizardVehicleId && wizardStep > 1 && (
        <MobilityBottomSheet title={`${t('mv.addBusBtn')} · ${wizardStep}/5`} onClose={finishBusWizard}>
          <div className="flex gap-1 mb-4">
            {[1, 2, 3, 4, 5].map((n) => (
              <div key={n} className={`h-1.5 flex-1 rounded-full ${n <= wizardStep ? 'bg-[#166534]' : 'bg-[#e5e2d0]'}`} />
            ))}
          </div>

          {wizardStep === 2 && (
            <div className="flex flex-col gap-3">
              <div>
                <p className="font-sans text-[13.5px] font-bold text-[#1e293b] mb-1">{t('mv.ladiesSeatsOwnerLabel')}</p>
                <p className="font-sans text-[11px] text-[#64748b] mb-3">{t('mv.ladiesSeatsOwnerHint')}</p>
                <SeatPicker totalSeats={Number(busForm.total_seats)} takenSeatNumbers={[]} seatsNeeded={Number(busForm.total_seats)}
                  selected={wizardLadiesSeats} onChange={setWizardLadiesSeats} isSleeper={busForm.seat_layout === 'sleeper'} hideSeatCountLabel />
              </div>
              <button onClick={saveWizardLadiesSeats} disabled={savingWizardSeats} className="w-full bg-[#166534] text-white rounded-xl py-2.5 font-sans font-semibold text-[13.5px] cursor-pointer disabled:opacity-50">
                {savingWizardSeats ? t('action.saving') : t('mv.wizardNextBtn')}
              </button>
            </div>
          )}

          {wizardStep === 3 && (
            <div className="flex flex-col gap-3">
              <div className="flex flex-wrap gap-2">
                {([['has_charging', 'bd.chargingLabel', Zap], ['has_wifi', 'bd.wifiLabel', Wifi], ['has_toilet', 'bd.toiletLabel', Droplets]] as const).map(([key, labelKey, Icon]) => (
                  <button key={key} type="button" onClick={() => setWizardAmenities((f) => ({ ...f, [key]: !f[key] }))}
                    className={`flex items-center gap-1.5 px-3 py-2 rounded-full border font-sans text-[12px] font-bold cursor-pointer ${wizardAmenities[key] ? 'border-[#166534] bg-[#166534]/10 text-[#166534]' : 'border-[#e5e2d0] text-[#64748b]'}`}>
                    <Icon size={13} /> {t(labelKey)}
                  </button>
                ))}
              </div>
              <div>
                <p className="font-sans text-[11px] font-bold text-[#64748b] mb-1.5">{t('bd.otherFeaturesHeading')}</p>
                <div className="flex flex-wrap gap-2">
                  {FEATURE_KEYS.map((key) => (
                    <button key={key} type="button" onClick={() => toggleWizardFeature(key)}
                      className={`px-3 py-1.5 rounded-full border font-sans text-[11.5px] font-bold cursor-pointer ${wizardAmenities.other_features.includes(key) ? 'border-[#166534] bg-[#166534]/10 text-[#166534]' : 'border-[#e5e2d0] text-[#64748b]'}`}>
                      {t('bd.feature.' + key)}
                    </button>
                  ))}
                </div>
              </div>
              <button onClick={saveWizardAmenities} disabled={savingWizardAmenities} className="w-full bg-[#166534] text-white rounded-xl py-2.5 font-sans font-semibold text-[13.5px] cursor-pointer disabled:opacity-50">
                {savingWizardAmenities ? t('action.saving') : t('mv.wizardNextBtn')}
              </button>
            </div>
          )}

          {wizardStep === 4 && (
            <div className="flex flex-col gap-3">
              <BusPhotoManager vehicleId={wizardVehicleId} photos={wizardPhotos} canEdit onChange={setWizardPhotos} />
              <button onClick={() => setWizardStep(5)} className="w-full bg-[#166534] text-white rounded-xl py-2.5 font-sans font-semibold text-[13.5px] cursor-pointer">
                {t('mv.wizardNextBtn')}
              </button>
            </div>
          )}

          {wizardStep === 5 && (
            <div className="flex flex-col gap-3">
              <div className="bg-[#f8f6ee] rounded-xl p-3">
                <p className="font-sans text-[11px] font-bold text-[#64748b] uppercase tracking-[0.04em] mb-1.5">{t('mv.wizardReviewHeading')}</p>
                <p className="font-sans text-[13px] text-[#1e293b]">
                  {busForm.vehicle_number} · {busForm.model || '—'} · {busForm.total_seats} {t('vr.totalSeatsPlaceholder')} · {t(`mv.seatLayout${busForm.seat_layout === '2+2' ? '2plus2' : busForm.seat_layout === '2+1' ? '2plus1' : 'Sleeper'}`)}
                </p>
                <p className="font-sans text-[11px] text-[#64748b] mt-1">
                  {t('mv.wizardReviewPhotosCount').replace('{n}', String(wizardPhotos.length))} · {t('mv.wizardReviewLadiesSeatsCount').replace('{n}', String(wizardLadiesSeats.length))}
                </p>
              </div>
              {BUS_DOC_TYPES.map((docType) => {
                const existing = wizardDocs.find((d) => d.document_type === docType)
                return (
                  <div key={docType} className="border border-[#e5e2d0] rounded-xl p-3">
                    <div className="flex items-center justify-between gap-2 mb-2">
                      <span className="font-sans text-[13px] font-semibold text-[#1e293b]">{t(`mv.docType.${docType}`)}</span>
                      {existing && <p className="font-sans text-[11px] text-[#64748b] ltr-num">{existing.expiry_date}</p>}
                    </div>
                    <div className="flex gap-2 mb-2">
                      <input type="date" value={wizardDocDraftDate[docType] ?? ''} onChange={(e) => setWizardDocDraftDate((d) => ({ ...d, [docType]: e.target.value }))}
                        className="flex-1 px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
                      <button onClick={() => saveWizardDoc(docType)} disabled={savingWizardDoc === docType} className="shrink-0 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                        {savingWizardDoc === docType ? t('action.loading') : t('action.save')}
                      </button>
                    </div>
                    <DonationReceiptUpload bucket="vehicle_compliance_documents" label={t('mv.uploadDocumentLabel')} required={false} onUpload={(path) => saveWizardDocFile(docType, path)} />
                  </div>
                )
              })}
              <button onClick={finishBusWizard} className="w-full bg-[#166534] text-white rounded-xl py-2.5 font-sans font-semibold text-[13.5px] cursor-pointer">
                {t('mv.saveBusWizardBtn')}
              </button>
            </div>
          )}
        </MobilityBottomSheet>
      )}
      <ConfirmDialog open={!!pendingRetire} title={pendingRetire?.vehicle_number ?? t('action.confirm')} message={t('mv.confirmRetireHint')}
        confirmLabel={t('mv.retireVehicleBtn')} onConfirm={confirmRetire} onCancel={() => setPendingRetire(null)} />
      <ConfirmDialog open={!!retireRefundPrompt} title={retireRefundPrompt?.vehicle_number ?? t('action.confirm')} message={t('mv.retireRefundInsteadHint')}
        confirmLabel={t('mv.retireRefundInsteadBtn')} onConfirm={confirmRetireWithRefund} onCancel={() => setRetireRefundPrompt(null)} />
    </div>
  )
}
