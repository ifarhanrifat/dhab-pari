'use client'

// Marketplace phase 2 — admin catalog CRUD for vehicles + their routes.
// A vehicle is staff-listed (a driver/owner asks the committee to be
// listed). Booking/checkout land in phase 3 once place_ride_booking()/
// confirm_ride_booking() exist. Same two-level shape as shops/page.tsx and
// academy-fees/page.tsx: one `selected` piece of state switches between
// the parent grid and the detail panel, everything else is a modal.
//
// A route has no trip/calendar table of its own — it's a recurring
// schedule (which days it runs); how many seats are left on any given
// travel date is computed live from ride_bookings once phase 3 exists,
// the same way training_batches_for_join() already computes spots_left.
// This page only manages the schedule itself, not bookings against it.

import { Suspense, useEffect, useState } from 'react'
import { useSearchParams } from 'next/navigation'
import dynamic from 'next/dynamic'
import { createClient } from '@/lib/supabase/client'
import { Bus, PlusCircle, X, Pencil, Trash2, Archive, MapPin, CheckCircle2, XCircle, Clock, Percent, Signpost, ChevronRight, LogOut, SkipForward, Timer, Ban, Star, Search, Plus } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { useSystemAccess } from '@/hooks/useSystemAccess'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { RouteLabel } from '@/components/transport/RouteLabel'

const LeafletPinPicker = dynamic(() => import('@/components/shared/LeafletPinPicker'), { ssr: false })
const LeafletSinglePinPicker = dynamic(() => import('@/components/shared/LeafletSinglePinPicker'), { ssr: false })

interface Vehicle {
  id: string; owner_name: string; owner_mobile: string | null; owner_whatsapp: string | null
  vehicle_type: string; vehicle_number: string | null; total_seats: number; is_active: boolean
  category_id: string | null; model: string | null; color: string | null; has_ac: boolean; model_year: number | null
  portal_user_id: string | null; commission_mode: string; lumpsum_fee_pkr: number | null; night_booking_enabled: boolean
  allows_out_of_city: boolean; per_km_pkr: number | null; is_online: boolean
  hourly_rate_pkr: number | null; hourly_included_km: number | null; hourly_overage_per_km_pkr: number | null
  shadi_full_day_rate_pkr: number | null
  rental_tier: string | null
  offers_machinery: boolean; machinery_hourly_rate_pkr: number | null; machinery_min_hours: number | null; machinery_mobilization_fee_pkr: number | null
  machinery_hourly_rate_min_pkr: number | null; machinery_hourly_rate_max_pkr: number | null
  offers_tractor: boolean
  offers_loader: boolean; loader_trip_rate_pkr: number | null
  fleet_id: string | null
}
interface Fleet { id: string; name: string; owning_portal_user_id: string; owner_name?: string | null }
interface TractorService { id: string; vehicle_id: string; service_key: string; name_en: string; name_ur: string; rate_pkr: number; unit: string }
interface Route {
  id: string; vehicle_id: string; origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  classification: string; fare_mode: string; total_fare_pkr: number | null; fare_per_seat_pkr: number; headline_fare_per_seat: number | null; departure_time: string | null; days_of_week: number[]; is_active: boolean
  origin_lat: number | null; origin_lng: number | null; destination_lat: number | null; destination_lng: number | null
}
interface Booking {
  id: string; status: string; total_amount_pkr: number; seats: number; travel_date: string; rejected_reason: string | null
  vehicle_routes: { origin: string; origin_ur: string | null; destination: string; destination_ur: string | null } | null
}
interface LumpsumCharge { id: string; period: string; amount_pkr: number }
interface WalletTopup { id: string; amount_pkr: number; status: string; announced_method: string; announced_at: string; rejected_reason: string | null }
interface TypeRate { id: string; vehicle_type: string; classification: string; commission_pct: number }
interface DispatchBand { id: string; min_distance_km: number; max_distance_km: number | null; commission_pct: number }
interface ShareAgreement { id: string; category: string; target_tenant_id: string; is_active: boolean }
interface OtherTenant { id: string; name: string; name_ur: string | null }
interface VehicleCategory { id: string; key: string; name: string; name_ur: string | null; emoji: string; per_km_pkr: number; intercity_commission_pct: number }
interface VehicleModel { id: string; make: string; model: string }
const SHARE_CATEGORIES = ['hourly', 'shadi', 'rental', 'machinery', 'tractor', 'loader', 'route', 'adda', 'trip_share'] as const
interface Adda {
  id: string; name: string; name_ur: string | null; lat: number | null; lng: number | null; pair_adda_id: string | null
  classification: string; turn_minutes: number; is_active: boolean; fixed_fare_per_seat_pkr: number | null
  operating_start_time: string | null; operating_end_time: string | null
}
interface AddaBoardEntry {
  entry_id: string; status: string; position: number; lap: number
  turn_started_at: string | null; turn_expires_at: string | null
  seats_total: number; seats_available: number; fare_mode: string; fixed_fare_per_seat_pkr: number | null; trip_offer_id: string | null
  vehicle_id: string; owner_name: string; owner_mobile: string | null; vehicle_type: string; vehicle_number: string | null
}
interface AddaBoard { adda: Adda; pair_adda: Adda | null; entries: AddaBoardEntry[] }

const emptyVehicle = {
  owner_name: '', owner_mobile: '', owner_whatsapp: '', vehicle_type: '', vehicle_number: '', total_seats: 4, is_active: true,
  category_id: null as string | null, model: '', color: '', has_ac: false, model_year: null as number | null,
  portal_user_id: null as string | null, commission_mode: 'per_order' as string, lumpsum_fee_pkr: 0, night_booking_enabled: false,
  allows_out_of_city: true, per_km_pkr: null as number | null,
  hourly_rate_pkr: null as number | null, hourly_included_km: null as number | null, hourly_overage_per_km_pkr: null as number | null,
  shadi_full_day_rate_pkr: null as number | null,
  rental_tier: '' as string,
  offers_machinery: false, machinery_hourly_rate_pkr: null as number | null, machinery_min_hours: null as number | null, machinery_mobilization_fee_pkr: null as number | null,
  machinery_hourly_rate_min_pkr: null as number | null, machinery_hourly_rate_max_pkr: null as number | null,
  offers_tractor: false,
  offers_loader: false, loader_trip_rate_pkr: null as number | null,
  fleet_id: null as string | null,
}
const emptyTractorService = { service_key: '', name_en: '', name_ur: '', rate_pkr: 0, unit: 'hour' }
const emptyRoute = {
  origin: '', origin_ur: '', destination: '', destination_ur: '', classification: 'intercity',
  fare_mode: 'fixed' as string, total_fare_pkr: 0, fare_per_seat_pkr: 0, departure_time: '', days_of_week: [0, 1, 2, 3, 4, 5, 6] as number[], is_active: true,
  origin_lat: null as number | null, origin_lng: null as number | null, destination_lat: null as number | null, destination_lng: null as number | null,
}

const DAY_KEYS = ['af.daySun', 'af.dayMon', 'af.dayTue', 'af.dayWed', 'af.dayThu', 'af.dayFri', 'af.daySat']

function fmt(n: number) {
  return Number(n).toLocaleString(undefined, { maximumFractionDigits: 0 })
}

export default function AdminVehiclesPage() {
  const { t } = useLocale()
  return (
    <Suspense fallback={<div className="text-center py-12 text-dp-on-surface-variant font-sans"><LoadingDots /></div>}>
      <AdminVehiclesInner />
    </Suspense>
  )
}

const MODEL_YEAR_OPTIONS = Array.from({ length: 27 }, (_, i) => new Date().getFullYear() + 1 - i)

function AdminVehiclesInner() {
  const { t, isUrdu } = useLocale()
  const searchParams = useSearchParams()
  const access = useSystemAccess()
  const supabase = createClient()

  const [vehicles, setVehicles] = useState<Vehicle[]>([])
  // Real gap found 2026-12-22: the vehicle list had no search or filter
  // of any kind -- every vehicle in the tenant rendered in one long grid.
  const [vehicleQuery, setVehicleQuery] = useState('')
  const [vehicleStatusFilter, setVehicleStatusFilter] = useState<'all' | 'active' | 'blocked'>('all')
  // Fix-list, 2026-12-22, section 9: "filter by type/fleet" on the Buses
  // list -- '' means "any" for both, matching vehicleStatusFilter's own
  // 'all' convention.
  const [vehicleTypeFilter, setVehicleTypeFilter] = useState('')
  const [vehicleFleetFilter, setVehicleFleetFilter] = useState('')
  const visibleVehicles = vehicles.filter((v) => {
    if (vehicleStatusFilter === 'active' && !v.is_active) return false
    if (vehicleStatusFilter === 'blocked' && v.is_active) return false
    if (vehicleTypeFilter && v.vehicle_type !== vehicleTypeFilter) return false
    if (vehicleFleetFilter === '__none__' && v.fleet_id) return false
    if (vehicleFleetFilter && vehicleFleetFilter !== '__none__' && v.fleet_id !== vehicleFleetFilter) return false
    const q = vehicleQuery.trim().toLowerCase()
    if (!q) return true
    return v.owner_name.toLowerCase().includes(q) || v.vehicle_type.toLowerCase().includes(q) || (v.vehicle_number ?? '').toLowerCase().includes(q)
  })
  const distinctVehicleTypes = Array.from(new Set(vehicles.map((v) => v.vehicle_type))).sort()
  const [routeCountByVehicle, setRouteCountByVehicle] = useState<Record<string, number>>({})
  const [trustByVehicle, setTrustByVehicle] = useState<Record<string, { score: number; tier: string; avg_stars: number; rating_count: number; complaints: number; urgent_upheld: number }>>({})
  const [loading, setLoading] = useState(true)
  const [selected, setSelected] = useState<Vehicle | null>(null)
  const [routes, setRoutes] = useState<Route[]>([])
  const [bookings, setBookings] = useState<Booking[]>([])
  const [bookingActionId, setBookingActionId] = useState<string | null>(null)
  const [charges, setCharges] = useState<LumpsumCharge[]>([])
  const [topups, setTopups] = useState<WalletTopup[]>([])
  const [topupActionId, setTopupActionId] = useState<string | null>(null)
  const [keeperMobile, setKeeperMobile] = useState('')
  const [keeperName, setKeeperName] = useState<string | null>(null)
  const [linkingKeeper, setLinkingKeeper] = useState(false)

  const [showVehicleForm, setShowVehicleForm] = useState(false)
  const [editingVehicle, setEditingVehicle] = useState<Vehicle | null>(null)
  const [vehicleForm, setVehicleForm] = useState(emptyVehicle)
  const [serviceClasses, setServiceClasses] = useState<{ id: string; name: string; name_ur: string | null }[]>([])
  const [vehicleClassIds, setVehicleClassIds] = useState<string[]>([])
  const [tractorServices, setTractorServices] = useState<TractorService[]>([])
  const [newTractorService, setNewTractorService] = useState(emptyTractorService)
  const [savingTractorService, setSavingTractorService] = useState(false)
  useEffect(() => {
    supabase.from('service_classes').select('id, name, name_ur').eq('is_active', true).order('display_order').then(({ data }) => setServiceClasses(data ?? []))
  }, []) // eslint-disable-line react-hooks/exhaustive-deps

  // Same category/model picker the driver self-registration form uses
  // (707/708) — the admin's own manual add/edit form never got wired up
  // to it, so an admin adding a vehicle directly was still typing a
  // free-text vehicle_type with no rate/commission preview and no model
  // search — a real gap, not a stylistic choice.
  const [categories, setCategories] = useState<VehicleCategory[]>([])
  const [modelQuery, setModelQuery] = useState('')
  const [modelResults, setModelResults] = useState<VehicleModel[]>([])
  const [showAddModel, setShowAddModel] = useState(false)
  const [newMake, setNewMake] = useState('')
  const [newModel, setNewModel] = useState('')
  const [addingModel, setAddingModel] = useState(false)
  useEffect(() => {
    supabase.from('vehicle_categories').select('id, key, name, name_ur, emoji, per_km_pkr, intercity_commission_pct').eq('is_active', true).order('display_order').then(({ data }) => setCategories(data ?? []))
  }, []) // eslint-disable-line react-hooks/exhaustive-deps
  // Minimal fleet-booker support (844): assigning a vehicle to a fleet
  // is the one admin-side piece of this — no fleet dashboard, just this
  // dropdown plus a quick inline "+ new fleet" the same shape as the
  // model quick-add right below it.
  const [fleets, setFleets] = useState<Fleet[]>([])
  const [showAddFleet, setShowAddFleet] = useState(false)
  const [newFleetName, setNewFleetName] = useState('')
  const [addingFleet, setAddingFleet] = useState(false)
  useEffect(() => {
    // Fix-list, 2026-12-22, section 9: "show fleet+owner (not driver)" --
    // vehicles.owner_name is a free-text column that, for a fleet
    // vehicle, actually holds whoever is currently assigned to drive it
    // (same dual meaning vehicles.portal_user_id has — see
    // create_fleet_vehicle_direct's own comment), not the fleet's real
    // owner. owning_portal_user_id resolves that for real.
    supabase.from('fleets').select('id, name, owning_portal_user_id, portal_users(full_name)').order('name').then(({ data }) =>
      setFleets(((data ?? []) as unknown as (Fleet & { portal_users: { full_name: string } | null })[]).map((f) => ({ ...f, owner_name: f.portal_users?.full_name ?? null }))))
  }, []) // eslint-disable-line react-hooks/exhaustive-deps
  const fleetById = Object.fromEntries(fleets.map((f) => [f.id, f]))
  const addNewFleet = async () => {
    if (!newFleetName.trim() || !vehicleForm.portal_user_id) return
    setAddingFleet(true)
    const { data, error } = await supabase.from('fleets').insert({ name: newFleetName.trim(), owning_portal_user_id: vehicleForm.portal_user_id }).select('id, name, owning_portal_user_id').single()
    setAddingFleet(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    setFleets((f) => [...f, data as Fleet])
    setVehicleForm((f) => ({ ...f, fleet_id: (data as Fleet).id }))
    setNewFleetName(''); setShowAddFleet(false)
    toast.success(t('mk.fleetAddedToast'))
  }
  // Real ask, 2026-11-03: "please setup the fare of all categories
  // according to Pakistani market like base fare, waiting, per km fare
  // etc." — rental_tier_fare_guides (786) is the real, committee-
  // editable reference; this just surfaces it as a suggestion next to
  // the blank rate boxes below instead of a blank box with no context.
  const [fareGuides, setFareGuides] = useState<{ tier_key: string; hourly_rate_pkr: number; hourly_included_km_per_hour: number; hourly_overage_per_km_pkr: number; rental_base_pkr: number; rental_per_km_pkr: number; rental_wait_hour_pkr: number }[]>([])
  useEffect(() => {
    supabase.rpc('rental_tier_fare_guides_list').then(({ data }) => setFareGuides((data ?? []) as typeof fareGuides))
  }, []) // eslint-disable-line react-hooks/exhaustive-deps
  const selectedFareGuide = fareGuides.find((g) => g.tier_key === vehicleForm.rental_tier)
  useEffect(() => {
    const handle = setTimeout(() => {
      if (!modelQuery.trim()) { setModelResults([]); return }
      supabase.rpc('vehicle_models_search', { p_query: modelQuery, p_category_id: vehicleForm.category_id || null }).then(({ data }) => setModelResults((data ?? []) as VehicleModel[]))
    }, 250)
    return () => clearTimeout(handle)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [modelQuery, vehicleForm.category_id])
  const pickModel = (m: VehicleModel) => {
    setVehicleForm((f) => ({ ...f, model: `${m.make} ${m.model}` }))
    setModelQuery(''); setModelResults([])
  }
  const addNewModel = async () => {
    if (!newMake.trim() || !newModel.trim()) return
    setAddingModel(true)
    const { error } = await supabase.rpc('add_vehicle_model', { p_make: newMake.trim(), p_model: newModel.trim(), p_category_id: vehicleForm.category_id || null })
    setAddingModel(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('vr.modelAddedToast'))
    setVehicleForm((f) => ({ ...f, model: `${newMake.trim()} ${newModel.trim()}` }))
    setNewMake(''); setNewModel(''); setShowAddModel(false)
  }
  const pickCategory = (c: VehicleCategory) => {
    setVehicleForm((f) => ({ ...f, category_id: c.id, vehicle_type: c.name, per_km_pkr: f.per_km_pkr == null ? c.per_km_pkr : f.per_km_pkr }))
  }
  const selectedVehicleCategory = categories.find((c) => c.id === vehicleForm.category_id) ?? null
  // Seats/AC/service-classes/per-km/hourly/shadi/rental-tier are all
  // passenger-vehicle concepts — meaningless on a crane or tractor, and
  // total_seats/has_ac specifically get silently overwritten anyway
  // (create_fleet_vehicle_direct hardcodes seats=1 for this category
  // group, same key list used everywhere else this session).
  const isEquipmentCategory = ['machinery', 'tractor', 'loader'].includes(selectedVehicleCategory?.key ?? '')

  const [rates, setRates] = useState<TypeRate[]>([])
  const [showRates, setShowRates] = useState(false)
  const [newRate, setNewRate] = useState({ vehicle_type: '', classification: 'intercity', commission_pct: 0 })
  const [savingRate, setSavingRate] = useState(false)

  const [showRouteForm, setShowRouteForm] = useState(false)
  const [editingRoute, setEditingRoute] = useState<Route | null>(null)
  const [routeForm, setRouteForm] = useState(emptyRoute)

  const [saving, setSaving] = useState(false)
  // Fix-list, 2026-12-22, section 9: "paper/permit/fitness validity+
  // expiry warnings" on the Buses list -- worst status per vehicle
  // (expired beats expiring_soon beats valid), from the same
  // fleet_vehicle_documents status computation the fleet owner's own
  // page already uses, widened in migration 1143 for admin access.
  const [docStatusByVehicle, setDocStatusByVehicle] = useState<Record<string, 'expired' | 'expiring_soon'>>({})

  const load = async () => {
    setLoading(true)
    const { data: rawData } = await supabase.rpc('admin_vehicles_list')
    const data = (rawData ?? []) as Vehicle[]
    // 5.5, Dec 24 review (AD1): this list sorted owner_name only, so buses
    // sat scattered among bikes/rickshaws/cars instead of leading — this is
    // the admin's main transport fleet list, buses are the point of it.
    const sorted = [...data].sort((a, b) => {
      const aBus = a.vehicle_type === 'bus' ? 0 : 1
      const bBus = b.vehicle_type === 'bus' ? 0 : 1
      return aBus - bBus
    })
    setVehicles(sorted)
    if (data && data.length > 0) {
      const { data: allRoutes } = await supabase.from('vehicle_routes').select('id, vehicle_id').in('vehicle_id', data.map((v) => v.id))
      const counts: Record<string, number> = {}
      for (const r of allRoutes ?? []) counts[r.vehicle_id] = (counts[r.vehicle_id] ?? 0) + 1
      setRouteCountByVehicle(counts)
      supabase.rpc('vehicle_trust_bulk', { p_vehicle_ids: data.map((v) => v.id) }).then(({ data: trust }) => setTrustByVehicle(trust ?? {}))
    }
    supabase.rpc('admin_vehicle_documents').then(({ data: docs }) => {
      const worst: Record<string, 'expired' | 'expiring_soon'> = {}
      for (const d of (docs ?? []) as { vehicle_id: string; status: string }[]) {
        if (d.status === 'expired') worst[d.vehicle_id] = 'expired'
        else if (d.status === 'expiring_soon' && worst[d.vehicle_id] !== 'expired') worst[d.vehicle_id] = 'expiring_soon'
      }
      setDocStatusByVehicle(worst)
    })
    setLoading(false)
  }
  useEffect(() => { load() }, [])

  const loadRates = async () => {
    const { data } = await supabase.from('vehicle_type_commission_rates').select('*').order('vehicle_type')
    setRates(data ?? [])
  }
  useEffect(() => { loadRates() }, []) // eslint-disable-line react-hooks/exhaustive-deps

  const saveRate = async () => {
    if (!newRate.vehicle_type.trim()) return
    setSavingRate(true)
    const { error } = await supabase.from('vehicle_type_commission_rates')
      .upsert({ vehicle_type: newRate.vehicle_type.trim(), classification: newRate.classification, commission_pct: newRate.commission_pct }, { onConflict: 'vehicle_type,classification' })
    setSavingRate(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('cm.rateSaved'))
    setNewRate({ vehicle_type: '', classification: 'intercity', commission_pct: 0 })
    loadRates()
  }
  const deleteRate = async (id: string) => {
    await supabase.from('vehicle_type_commission_rates').delete().eq('id', id)
    loadRates()
  }

  const [dispatchBands, setDispatchBands] = useState<DispatchBand[]>([])
  const [showDispatchBands, setShowDispatchBands] = useState(false)
  const [newBand, setNewBand] = useState({ min_distance_km: 0, max_distance_km: '' as number | '', commission_pct: 0 })
  const [savingBand, setSavingBand] = useState(false)

  const loadDispatchBands = async () => {
    const { data } = await supabase.from('dispatch_commission_bands').select('*').order('min_distance_km')
    setDispatchBands(data ?? [])
  }
  useEffect(() => { loadDispatchBands() }, []) // eslint-disable-line react-hooks/exhaustive-deps

  const saveBand = async () => {
    setSavingBand(true)
    const { error } = await supabase.from('dispatch_commission_bands').insert({
      min_distance_km: newBand.min_distance_km, max_distance_km: newBand.max_distance_km === '' ? null : newBand.max_distance_km, commission_pct: newBand.commission_pct,
    })
    setSavingBand(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('cm.rateSaved'))
    setNewBand({ min_distance_km: 0, max_distance_km: '', commission_pct: 0 })
    loadDispatchBands()
  }
  const deleteBand = async (id: string) => {
    await supabase.from('dispatch_commission_bands').delete().eq('id', id)
    loadDispatchBands()
  }

  const [shareAgreements, setShareAgreements] = useState<ShareAgreement[]>([])
  const [otherTenants, setOtherTenants] = useState<OtherTenant[]>([])
  const [showShareAgreements, setShowShareAgreements] = useState(false)
  const [showNotStarted, setShowNotStarted] = useState(false)
  const [notStarted, setNotStarted] = useState<{ route_id: string; origin: string; destination: string; departure_time: string | null; is_monthly_fixed: boolean; owner_name: string; rider_count: number }[]>([])
  const [subFor, setSubFor] = useState<string | null>(null)
  const [subSearch, setSubSearch] = useState('')
  const [subResults, setSubResults] = useState<{ id: string; owner_name: string; vehicle_number: string | null; vehicle_type: string }[]>([])
  const [assigningSub, setAssigningSub] = useState(false)

  const loadNotStarted = async () => {
    const { data } = await supabase.rpc('admin_routes_not_started_today')
    setNotStarted(data ?? [])
  }
  useEffect(() => { if (showNotStarted) loadNotStarted() }, [showNotStarted]) // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    if (!subFor || !subSearch.trim()) { setSubResults([]); return }
    const handle = setTimeout(() => {
      supabase.from('vehicles').select('id, owner_name, vehicle_number, vehicle_type').eq('is_active', true)
        .or(`owner_name.ilike.%${subSearch.trim()}%,vehicle_number.ilike.%${subSearch.trim()}%`).limit(8)
        .then(({ data }) => setSubResults(data ?? []))
    }, 300)
    return () => clearTimeout(handle)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [subSearch, subFor])

  const confirmAssignSubstitute = async (vehicleId: string) => {
    if (!subFor) return
    setAssigningSub(true)
    const { error } = await supabase.rpc('admin_assign_route_substitute', { p_route_id: subFor, p_substitute_vehicle_id: vehicleId })
    setAssigningSub(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.handOffDoneToast'))
    setSubFor(null); setSubSearch(''); setSubResults([])
    loadNotStarted()
  }
  const [newShare, setNewShare] = useState({ category: 'hourly' as string, target_tenant_id: '' })
  const [savingShare, setSavingShare] = useState(false)

  const loadShareAgreements = async () => {
    const { data } = await supabase.from('marketplace_share_agreements').select('*').order('category')
    setShareAgreements(data ?? [])
  }
  const loadOtherTenants = async () => {
    const { data: myId } = await supabase.rpc('my_tenant_id')
    const { data } = await supabase.from('tenants').select('id, name, name_ur').eq('is_active', true).order('name')
    setOtherTenants((data ?? []).filter((tn) => tn.id !== myId))
  }
  useEffect(() => { loadShareAgreements(); loadOtherTenants() }, []) // eslint-disable-line react-hooks/exhaustive-deps

  const saveShare = async () => {
    if (!newShare.target_tenant_id) return
    setSavingShare(true)
    const { error } = await supabase.from('marketplace_share_agreements')
      .upsert({ category: newShare.category, target_tenant_id: newShare.target_tenant_id, is_active: true }, { onConflict: 'owner_tenant_id,category,target_tenant_id' })
    setSavingShare(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('cm.rateSaved'))
    setNewShare({ category: 'hourly', target_tenant_id: '' })
    loadShareAgreements()
  }
  const deleteShare = async (id: string) => {
    await supabase.from('marketplace_share_agreements').delete().eq('id', id)
    loadShareAgreements()
  }

  // ═══ Adda queue ═══ two fixed stands (409's seed), a real table so a
  // third stand later is just a new row — CRUD on the table directly
  // (manage_parties has a write policy on it), but every queue state
  // change goes through the RPCs, same discipline as everywhere else.
  const [addas, setAddas] = useState<Adda[]>([])
  const [showAddaPanel, setShowAddaPanel] = useState(false)
  const [addaBoards, setAddaBoards] = useState<Record<string, AddaBoard>>({})
  const [addaActionId, setAddaActionId] = useState<string | null>(null)
  const [showAddaForm, setShowAddaForm] = useState(false)
  const [editingAdda, setEditingAdda] = useState<Adda | null>(null)
  const emptyAddaForm = {
    name: '', name_ur: '', classification: 'intercity', turn_minutes: 30, pair_adda_id: null as string | null,
    lat: null as number | null, lng: null as number | null, fixed_fare_per_seat_pkr: 0,
    operating_start_time: '', operating_end_time: '',
  }
  const [addaForm, setAddaForm] = useState(emptyAddaForm)
  const [checkInVehicleId, setCheckInVehicleId] = useState<Record<string, string>>({})
  const [checkInFareMode, setCheckInFareMode] = useState<Record<string, string>>({})
  const [checkInSeats, setCheckInSeats] = useState<Record<string, number>>({})
  const [now, setNow] = useState(() => Date.now())

  const loadAddas = async () => {
    const { data } = await supabase.from('addas').select('*').order('name')
    setAddas(data ?? [])
  }
  const loadAddaBoard = async (addaId: string) => {
    const { data } = await supabase.rpc('adda_board', { p_adda_id: addaId })
    if (data) setAddaBoards((b) => ({ ...b, [addaId]: data }))
  }
  useEffect(() => { loadAddas() }, []) // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => {
    if (!showAddaPanel) return
    addas.forEach((a) => loadAddaBoard(a.id))
    const iv = setInterval(() => addas.forEach((a) => loadAddaBoard(a.id)), 15000)
    return () => clearInterval(iv)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [showAddaPanel, addas.length])
  useEffect(() => {
    if (!showAddaPanel) return
    const iv = setInterval(() => setNow(Date.now()), 1000)
    return () => clearInterval(iv)
  }, [showAddaPanel])

  const openNewAdda = () => { setEditingAdda(null); setAddaForm(emptyAddaForm); setShowAddaForm(true) }
  const openEditAdda = (a: Adda) => {
    setEditingAdda(a)
    setAddaForm({
      name: a.name, name_ur: a.name_ur ?? '', classification: a.classification, turn_minutes: a.turn_minutes, pair_adda_id: a.pair_adda_id,
      lat: a.lat, lng: a.lng, fixed_fare_per_seat_pkr: a.fixed_fare_per_seat_pkr ?? 0,
      operating_start_time: a.operating_start_time?.slice(0, 5) ?? '', operating_end_time: a.operating_end_time?.slice(0, 5) ?? '',
    })
    setShowAddaForm(true)
  }
  const saveAdda = async () => {
    if (!addaForm.name.trim()) { toast.error(t('mk.nameRequired')); return }
    setSaving(true)
    const payload = {
      name: addaForm.name, name_ur: addaForm.name_ur || null, classification: addaForm.classification, turn_minutes: addaForm.turn_minutes,
      pair_adda_id: addaForm.pair_adda_id, lat: addaForm.lat, lng: addaForm.lng,
      fixed_fare_per_seat_pkr: addaForm.fixed_fare_per_seat_pkr || null,
      operating_start_time: addaForm.operating_start_time || null, operating_end_time: addaForm.operating_end_time || null,
    }
    const { error } = editingAdda
      ? await supabase.from('addas').update(payload).eq('id', editingAdda.id)
      : await supabase.from('addas').insert(payload)
    setSaving(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mk.vehicleSaved'))
    setShowAddaForm(false)
    loadAddas()
  }

  const doCheckIn = async (addaId: string) => {
    const vehicleId = checkInVehicleId[addaId]
    if (!vehicleId) { toast.error(t('af.pickVehicleFirst')); return }
    const fareMode = checkInFareMode[addaId] ?? 'fixed'
    setAddaActionId(addaId)
    // No lat/lng here — an admin checking a vehicle in on someone's
    // behalf is exempt from the location/hours checks (409/415/416),
    // same as the rest of this panel's staff-coordinated flow.
    const { error } = await supabase.rpc('adda_check_in', {
      p_adda_id: addaId, p_vehicle_id: vehicleId, p_fare_mode: fareMode,
      p_share_location_on_depart: false, p_seats_available: checkInSeats[addaId] || null,
    })
    setAddaActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('af.checkedInToast'))
    setCheckInVehicleId((s) => ({ ...s, [addaId]: '' }))
    setCheckInSeats((s) => ({ ...s, [addaId]: 0 }))
    loadAddaBoard(addaId)
  }
  const doDeparted = async (addaId: string, entryId: string) => {
    setAddaActionId(entryId)
    const { error } = await supabase.rpc('adda_mark_departed', { p_entry_id: entryId })
    setAddaActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('af.departedToast'))
    loadAddaBoard(addaId)
  }
  const doPass = async (addaId: string, entryId: string) => {
    setAddaActionId(entryId)
    const { error } = await supabase.rpc('adda_pass_turn', { p_entry_id: entryId })
    setAddaActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('af.passedToast'))
    loadAddaBoard(addaId)
  }
  const doClaim = async (addaId: string, entryId: string) => {
    setAddaActionId(entryId)
    const { error } = await supabase.rpc('adda_claim_front', { p_entry_id: entryId })
    setAddaActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('af.claimedToast'))
    loadAddaBoard(addaId)
  }
  const doLeave = async (addaId: string, entryId: string) => {
    setAddaActionId(entryId)
    const { error } = await supabase.rpc('adda_leave_queue', { p_entry_id: entryId })
    setAddaActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('af.leftQueueToast'))
    loadAddaBoard(addaId)
  }

  const secondsLeft = (expiresAt: string | null) => {
    if (!expiresAt) return null
    return Math.max(0, Math.floor((new Date(expiresAt).getTime() - now) / 1000))
  }
  const fmtCountdown = (secs: number) => `${Math.floor(secs / 60)}:${String(secs % 60).padStart(2, '0')}`

  useEffect(() => {
    const vehicleParam = searchParams.get('vehicle')
    if (!vehicleParam || vehicles.length === 0) return
    const v = vehicles.find((x) => x.id === vehicleParam)
    if (v) openVehicle(v)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [vehicles.length, searchParams])

  const loadRoutes = async (vehicleId: string) => {
    // 2.2, 2026-12-24: the route card showed the raw fare_per_seat_pkr
    // column -- stale for terminal_zone/stop_pair routes, since this
    // admin form stamps it with total_fare_pkr/seats on every save
    // regardless of fare_mode, and no booking actually charges off it
    // for those modes. headline_fare_per_seat is the real figure.
    const { data } = await supabase.from('vehicle_routes').select('*, headline_fare_per_seat:route_headline_fare_per_seat').eq('vehicle_id', vehicleId).order('origin')
    setRoutes(data ?? [])
  }

  const loadBookings = async (vehicleId: string) => {
    const { data } = await supabase.from('ride_bookings')
      .select('id, status, total_amount_pkr, seats, travel_date, rejected_reason, vehicle_routes!inner(vehicle_id, origin, origin_ur, destination, destination_ur)')
      .eq('vehicle_routes.vehicle_id', vehicleId).order('created_at', { ascending: false })
    setBookings((data ?? []) as unknown as Booking[])
  }

  const loadCharges = async (vehicleId: string) => {
    const { data } = await supabase.from('vehicle_lumpsum_charges').select('id, period, amount_pkr').eq('vehicle_id', vehicleId).order('period', { ascending: false })
    setCharges(data ?? [])
  }
  const loadTopups = async (vehicleId: string) => {
    const { data } = await supabase.from('vehicle_wallet_topups').select('id, amount_pkr, status, announced_method, announced_at, rejected_reason').eq('vehicle_id', vehicleId).order('announced_at', { ascending: false })
    setTopups(data ?? [])
  }

  const openVehicle = (v: Vehicle) => { setSelected(v); loadRoutes(v.id); loadBookings(v.id); loadCharges(v.id); loadTopups(v.id) }

  // Blocking a vehicle already stops it everywhere that checks is_active
  // (adda check-in 409/410, dispatch invitations 423, hourly/shadi/pro
  // 475/478/426, out-of-city/negotiation gates 421/422/429) — the real
  // gap was just that reaching the toggle meant opening the full edit
  // form. One click here does the same thing the checkbox in that form
  // already did.
  //
  // 1.3, 2026-12-24: this used to write straight to the table from the
  // client with no audit trail (and only confirmed before blocking, not
  // unblocking). Routed through admin_toggle_vehicle_active, which logs
  // who/when/what to the platform audit_log and the vehicle's own
  // fleet_audit_log -- the confirm step now covers both directions.
  const [confirmToggle, setConfirmToggle] = useState<Vehicle | null>(null)
  const [toggling, setToggling] = useState(false)
  const runToggleVehicleActive = async () => {
    if (!confirmToggle) return
    setToggling(true)
    const { data, error } = await supabase.rpc('admin_toggle_vehicle_active', { p_vehicle_id: confirmToggle.id })
    setToggling(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(data ? t('mk.vehicleUnblockedToast') : t('mk.vehicleBlockedToast'))
    setSelected((s) => (s && s.id === confirmToggle.id ? { ...s, is_active: data as boolean } : s))
    setConfirmToggle(null)
    load()
  }

  const confirmTopup = async (id: string) => {
    setTopupActionId(id)
    const { error } = await supabase.rpc('confirm_vehicle_wallet_topup', { p_topup_id: id })
    setTopupActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('cm.topupConfirmedToast'))
    if (selected) loadTopups(selected.id)
  }
  const rejectTopup = async (id: string) => {
    const reason = window.prompt(t('mp.rejectReasonPrompt')) ?? ''
    setTopupActionId(id)
    const { error } = await supabase.rpc('reject_vehicle_wallet_topup', { p_topup_id: id, p_reason: reason || null })
    setTopupActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('cm.topupRejectedToast'))
    if (selected) loadTopups(selected.id)
  }

  // See admin/shops' identical findKeeper for why this persists
  // immediately rather than waiting for a later form save, and why a
  // portal account already linked to another vehicle is blocked here
  // with a named error instead of a raw constraint failure (migration 406).
  const findKeeper = async () => {
    const mobile = keeperMobile.trim()
    if (!mobile) return
    setLinkingKeeper(true)
    const { data } = await supabase.from('portal_users').select('id, full_name, mobile').eq('mobile', mobile).eq('is_active', true).maybeSingle()
    if (!data) { setLinkingKeeper(false); toast.error(t('sk.keeperNotFound')); return }

    const { data: existingLink } = await supabase.from('vehicles').select('id, owner_name').eq('portal_user_id', data.id).maybeSingle()
    if (existingLink && existingLink.id !== editingVehicle?.id) {
      setLinkingKeeper(false)
      toast.error(t('sk.keeperAlreadyLinkedElsewhereVehicle').replace('{vehicle}', existingLink.owner_name))
      return
    }

    if (editingVehicle) {
      const { error } = await supabase.from('vehicles').update({ portal_user_id: data.id }).eq('id', editingVehicle.id)
      setLinkingKeeper(false)
      if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
      toast.success(t('sk.keeperLinkedToast'))
      load()
    } else {
      setLinkingKeeper(false)
    }
    setVehicleForm({ ...vehicleForm, portal_user_id: data.id })
    // A DB trigger (migration 520) syncs this account's full_name to the
    // vehicle's own owner_name the moment portal_user_id is set on an
    // existing vehicle -- show that, not the account's pre-sync signup
    // name, or this label would still read like a mismatch right after
    // linking.
    setKeeperName(`${editingVehicle ? vehicleForm.owner_name || data.full_name : data.full_name} (${data.mobile})`)
    setKeeperMobile('')
  }
  const unlinkKeeper = async () => {
    setVehicleForm({ ...vehicleForm, portal_user_id: null }); setKeeperName(null)
    if (!editingVehicle) return
    const { error } = await supabase.from('vehicles').update({ portal_user_id: null }).eq('id', editingVehicle.id)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('sk.keeperUnlinkedToast'))
    load()
  }

  const confirmBooking = async (b: Booking) => {
    setBookingActionId(b.id)
    const { error } = await supabase.rpc('confirm_ride_booking', { p_booking_id: b.id })
    setBookingActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mp.bookingConfirmedToast'))
    if (selected) loadBookings(selected.id)
  }

  const rejectBooking = async (b: Booking) => {
    const reason = window.prompt(t('mp.rejectReasonPrompt')) ?? ''
    setBookingActionId(b.id)
    const { error } = await supabase.rpc('reject_ride_booking', { p_booking_id: b.id, p_reason: reason || null })
    setBookingActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mp.bookingRejectedToast'))
    if (selected) loadBookings(selected.id)
  }

  const openNewVehicle = () => {
    setEditingVehicle(null); setVehicleForm(emptyVehicle); setVehicleClassIds([]); setTractorServices([])
    setModelQuery(''); setModelResults([]); setShowAddModel(false); setNewMake(''); setNewModel('')
    setShowVehicleForm(true)
  }
  const openEditVehicle = (v: Vehicle) => {
    setEditingVehicle(v)
    setModelQuery(''); setModelResults([]); setShowAddModel(false); setNewMake(''); setNewModel('')
    setVehicleForm({
      owner_name: v.owner_name, owner_mobile: v.owner_mobile ?? '', owner_whatsapp: v.owner_whatsapp ?? '',
      vehicle_type: v.vehicle_type, vehicle_number: v.vehicle_number ?? '', total_seats: v.total_seats, is_active: v.is_active,
      category_id: v.category_id, model: v.model ?? '', color: v.color ?? '', has_ac: v.has_ac, model_year: v.model_year ?? null,
      portal_user_id: v.portal_user_id, commission_mode: v.commission_mode, lumpsum_fee_pkr: v.lumpsum_fee_pkr ?? 0,
      night_booking_enabled: v.night_booking_enabled, allows_out_of_city: v.allows_out_of_city, per_km_pkr: v.per_km_pkr,
      hourly_rate_pkr: v.hourly_rate_pkr, hourly_included_km: v.hourly_included_km, hourly_overage_per_km_pkr: v.hourly_overage_per_km_pkr,
      shadi_full_day_rate_pkr: v.shadi_full_day_rate_pkr,
      rental_tier: v.rental_tier ?? '',
      offers_machinery: v.offers_machinery, machinery_hourly_rate_pkr: v.machinery_hourly_rate_pkr, machinery_min_hours: v.machinery_min_hours, machinery_mobilization_fee_pkr: v.machinery_mobilization_fee_pkr,
      machinery_hourly_rate_min_pkr: v.machinery_hourly_rate_min_pkr, machinery_hourly_rate_max_pkr: v.machinery_hourly_rate_max_pkr,
      offers_tractor: v.offers_tractor,
      offers_loader: v.offers_loader, loader_trip_rate_pkr: v.loader_trip_rate_pkr,
      fleet_id: v.fleet_id,
    })
    setKeeperMobile('')
    if (v.portal_user_id) {
      supabase.from('portal_users').select('full_name, mobile').eq('id', v.portal_user_id).maybeSingle()
        .then(({ data }) => setKeeperName(data ? `${data.full_name} (${data.mobile})` : null))
    } else setKeeperName(null)
    supabase.from('vehicle_service_offers').select('service_class_id').eq('vehicle_id', v.id).then(({ data }) => setVehicleClassIds((data ?? []).map((o) => o.service_class_id)))
    loadTractorServices(v.id)
    setShowVehicleForm(true)
  }

  const loadTractorServices = async (vehicleId: string) => {
    const { data } = await supabase.from('tractor_services').select('*').eq('vehicle_id', vehicleId).order('name_en')
    setTractorServices(data ?? [])
  }
  const saveTractorService = async () => {
    if (!editingVehicle || !newTractorService.name_en.trim() || !newTractorService.name_ur.trim()) return
    setSavingTractorService(true)
    const serviceKey = newTractorService.service_key.trim() || newTractorService.name_en.trim().toLowerCase().replace(/[^a-z0-9]+/g, '_')
    const { error } = await supabase.from('tractor_services')
      .upsert({ vehicle_id: editingVehicle.id, service_key: serviceKey, name_en: newTractorService.name_en.trim(), name_ur: newTractorService.name_ur.trim(), rate_pkr: newTractorService.rate_pkr, unit: newTractorService.unit }, { onConflict: 'vehicle_id,service_key' })
    setSavingTractorService(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mk.vehicleSaved'))
    setNewTractorService(emptyTractorService)
    loadTractorServices(editingVehicle.id)
  }
  const deleteTractorService = async (id: string) => {
    if (!editingVehicle) return
    await supabase.from('tractor_services').delete().eq('id', id)
    loadTractorServices(editingVehicle.id)
  }

  const saveVehicle = async () => {
    if (!vehicleForm.owner_name.trim() || !vehicleForm.vehicle_type.trim()) { toast.error(t('mk.nameRequired')); return }
    setSaving(true)
    const payload = {
      ...vehicleForm, owner_mobile: vehicleForm.owner_mobile || null, owner_whatsapp: vehicleForm.owner_whatsapp || null, vehicle_number: vehicleForm.vehicle_number || null,
      lumpsum_fee_pkr: vehicleForm.commission_mode === 'monthly_lumpsum' ? vehicleForm.lumpsum_fee_pkr : null,
      rental_tier: vehicleForm.rental_tier || null,
    }
    let vehicleId = editingVehicle?.id ?? null
    if (editingVehicle) {
      const { error } = await supabase.from('vehicles').update(payload).eq('id', editingVehicle.id)
      if (error) { setSaving(false); toast.error(friendlyError(error, undefined, isUrdu)); return }
    } else {
      const { data, error } = await supabase.from('vehicles').insert(payload).select('id').single()
      if (error) { setSaving(false); toast.error(friendlyError(error, undefined, isUrdu)); return }
      vehicleId = data.id
    }
    // A linked keeper's own portal profile name very often disagrees with
    // this vehicle's own registered owner_name (a signup nickname vs. the
    // name typed for this vehicle) -- a DB trigger (migration 520) keeps
    // them in step automatically, from either side, whenever either one
    // changes, so nothing extra is needed here.
    // sync service-class assignment (admin-only per migration 492) to match the checklist
    if (vehicleId) {
      const { data: existing } = await supabase.from('vehicle_service_offers').select('service_class_id').eq('vehicle_id', vehicleId)
      const existingIds = new Set((existing ?? []).map((o) => o.service_class_id))
      const wantedIds = new Set(vehicleClassIds)
      const toAdd = vehicleClassIds.filter((id) => !existingIds.has(id))
      const toRemove = [...existingIds].filter((id) => !wantedIds.has(id))
      if (toAdd.length > 0) await supabase.from('vehicle_service_offers').insert(toAdd.map((service_class_id) => ({ vehicle_id: vehicleId, service_class_id })))
      if (toRemove.length > 0) await supabase.from('vehicle_service_offers').delete().eq('vehicle_id', vehicleId).in('service_class_id', toRemove)
    }
    setSaving(false)
    toast.success(t('mk.vehicleSaved'))
    setShowVehicleForm(false)
    load()
    if (selected && editingVehicle) setSelected({ ...selected, ...payload })
  }

  // 1.3, 2026-12-24: this used to hard-delete the row straight from the
  // client -- no audit trail, and irreversible (its own comment already
  // flagged it as a temporary dev-only cleanup tool, never meant to
  // survive real vehicles going live). admin_archive_vehicle keeps the
  // row (and everything it references) and just marks it archived +
  // blocked, logged the same way as the block/unblock toggle above.
  const [confirmArchive, setConfirmArchive] = useState<Vehicle | null>(null)
  const [archiving, setArchiving] = useState(false)
  const archiveVehicle = async () => {
    if (!confirmArchive) return
    setArchiving(true)
    const { error } = await supabase.rpc('admin_archive_vehicle', { p_vehicle_id: confirmArchive.id })
    setArchiving(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mk.vehicleDeleted'))
    if (selected?.id === confirmArchive.id) setSelected(null)
    setConfirmArchive(null)
    load()
  }

  const openNewRoute = () => { setEditingRoute(null); setRouteForm(emptyRoute); setShowRouteForm(true) }
  const openEditRoute = (r: Route) => {
    setEditingRoute(r)
    setRouteForm({
      origin: r.origin, origin_ur: r.origin_ur ?? '', destination: r.destination, destination_ur: r.destination_ur ?? '',
      classification: r.classification, fare_mode: r.fare_mode ?? 'fixed', total_fare_pkr: r.total_fare_pkr ?? 0, fare_per_seat_pkr: r.fare_per_seat_pkr, departure_time: r.departure_time ?? '',
      days_of_week: r.days_of_week, is_active: r.is_active,
      origin_lat: r.origin_lat, origin_lng: r.origin_lng, destination_lat: r.destination_lat, destination_lng: r.destination_lng,
    })
    setShowRouteForm(true)
  }

  const toggleDay = (d: number) => {
    setRouteForm((f) => ({ ...f, days_of_week: f.days_of_week.includes(d) ? f.days_of_week.filter((x) => x !== d) : [...f.days_of_week, d].sort() }))
  }

  const saveRoute = async () => {
    if (!selected || !routeForm.origin.trim() || !routeForm.destination.trim()) { toast.error(t('mk.nameRequired')); return }
    if (routeForm.days_of_week.length === 0) { toast.error(t('mk.pickAtLeastOneDay')); return }
    if (!routeForm.total_fare_pkr || routeForm.total_fare_pkr <= 0) { toast.error(t('mk.enterTotalFareError')); return }
    setSaving(true)
    // fixed: fare_per_seat_pkr (the authoritative field place_ride_booking
    // actually reads) is total/seats, locked in now. flex: total_fare_pkr
    // is authoritative instead; fare_per_seat_pkr is stored too but only
    // as an "if full" display estimate — place_ride_booking (437)
    // recomputes the real per-seat charge live off total_fare_pkr.
    const perSeat = Math.round(routeForm.total_fare_pkr / Math.max(1, selected.total_seats))
    const payload = {
      vehicle_id: selected.id, origin: routeForm.origin, origin_ur: routeForm.origin_ur || null,
      destination: routeForm.destination, destination_ur: routeForm.destination_ur || null,
      classification: routeForm.classification, fare_mode: routeForm.fare_mode, total_fare_pkr: routeForm.total_fare_pkr, fare_per_seat_pkr: perSeat,
      departure_time: routeForm.departure_time || null, days_of_week: routeForm.days_of_week, is_active: routeForm.is_active,
      origin_lat: routeForm.origin_lat, origin_lng: routeForm.origin_lng, destination_lat: routeForm.destination_lat, destination_lng: routeForm.destination_lng,
    }
    const { error } = editingRoute
      ? await supabase.from('vehicle_routes').update(payload).eq('id', editingRoute.id)
      : await supabase.from('vehicle_routes').insert(payload)
    setSaving(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mk.routeSaved'))
    setShowRouteForm(false)
    loadRoutes(selected.id)
    load()
  }

  const deleteRoute = async (r: Route) => {
    if (!confirm(t('mk.confirmDeleteRoute'))) return
    const { error } = await supabase.from('vehicle_routes').delete().eq('id', r.id)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mk.routeDeleted'))
    if (selected) loadRoutes(selected.id)
    load()
  }

  if (access.loading) return <div className="text-center py-12 text-dp-on-surface-variant font-sans"><LoadingDots /></div>
  if (!access.canDonorsProjects) {
    return (
      <div className="bg-white rounded-lg border border-dp-outline-variant p-8 text-center">
        <p className="font-sans text-[14px] text-dp-on-surface-variant">{t('dn.noAccessMessage')}</p>
      </div>
    )
  }

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="shop-ink-theme">
      {!selected ? (
        <>
          <div className="flex items-center justify-between gap-3 flex-wrap mb-6">
            <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2"><Bus size={15} /> {t('mk.vehiclesTitle')}</h1>
            <div className="flex items-center gap-2">
              <button onClick={() => setShowAddaPanel((s) => !s)} className="flex items-center gap-1.5 px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-surface-container"><Signpost size={14} /> {t('af.addaQueueBtn')}</button>
              <button onClick={() => setShowRates((s) => !s)} className="flex items-center gap-1.5 px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-surface-container"><Percent size={14} /> {t('cm.ratesBtn')}</button>
              <button onClick={() => setShowDispatchBands((s) => !s)} className="flex items-center gap-1.5 px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-surface-container"><Percent size={14} /> {t('cm.dispatchBandsBtn')}</button>
              <button onClick={() => setShowShareAgreements((s) => !s)} className="flex items-center gap-1.5 px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-surface-container"><Percent size={14} /> {t('cm.shareAgreementsBtn')}</button>
              <button onClick={() => setShowNotStarted((s) => !s)} className="flex items-center gap-1.5 px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-surface-container"><Signpost size={14} /> {t('mv.notStartedBtn')}</button>
              <button onClick={openNewVehicle} className="flex items-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all"><PlusCircle size={16} /> {t('mk.newVehicleBtn')}</button>
            </div>
          </div>

          {showAddaPanel && (
            <div className="bg-white border border-dp-outline-variant rounded-lg p-4 mb-6">
              <div className="flex items-center justify-between gap-3 mb-3">
                <p className="font-sans text-[13px] font-bold text-dp-on-surface">{t('af.addaQueueHeading')}</p>
                <button onClick={openNewAdda} className="flex items-center gap-1.5 font-sans text-[11px] font-semibold text-dp-secondary hover:underline cursor-pointer"><PlusCircle size={13} /> {t('af.newAddaBtn')}</button>
              </div>
              <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
                {addas.map((a) => {
                  const board = addaBoards[a.id]
                  const current = board?.entries.find((e) => e.status === 'current')
                  const waiting = board?.entries.filter((e) => e.status === 'waiting') ?? []
                  const secs = current ? secondsLeft(current.turn_expires_at) : null
                  return (
                    <div key={a.id} className="border border-dp-outline-variant rounded-lg p-3.5">
                      <div className="flex items-start justify-between gap-2 mb-2">
                        <div className="min-w-0">
                          <p className="font-sans text-[13.5px] font-bold text-dp-on-surface flex items-center gap-1.5 truncate">
                            <MapPin size={13} className="text-dp-secondary shrink-0" /> {isUrdu && a.name_ur ? a.name_ur : a.name}
                            {board?.pair_adda && <><ChevronRight size={12} className="text-dp-on-surface-variant shrink-0 rtl:rotate-180" /><span className="text-dp-on-surface-variant truncate">{isUrdu && board.pair_adda.name_ur ? board.pair_adda.name_ur : board.pair_adda.name}</span></>}
                          </p>
                          {a.lat == null && <p className="font-sans text-[11px] text-amber-700 mt-0.5">{t('af.noPinSetHint')}</p>}
                        </div>
                        <button onClick={() => openEditAdda(a)} className="shrink-0 p-1 text-dp-on-surface-variant hover:text-dp-primary cursor-pointer"><Pencil size={13} /></button>
                      </div>

                      {current ? (
                        <div className="bg-dp-secondary-container/30 rounded-lg p-2.5 mb-2">
                          <div className="flex items-center justify-between gap-2">
                            <p className="font-sans text-[13px] font-bold text-dp-on-surface truncate">{current.owner_name}</p>
                            {secs != null && <span className="shrink-0 inline-flex items-center gap-1 font-sans text-[12.5px] font-bold text-dp-secondary ltr-num"><Timer size={12} /> {fmtCountdown(secs)}</span>}
                          </div>
                          <p className="font-sans text-[11.5px] text-dp-on-surface-variant">{current.vehicle_type}{current.vehicle_number ? ` · ${current.vehicle_number}` : ''} · {current.seats_available}/{current.seats_total} {t('mk.seatsLabel')} · {current.fare_mode === 'fixed' ? fmt(current.fixed_fare_per_seat_pkr ?? 0) : t('af.rideRequestMode')}</p>
                          <div className="flex items-center gap-1.5 mt-2">
                            <button onClick={() => doDeparted(a.id, current.entry_id)} disabled={addaActionId === current.entry_id} className="flex items-center gap-1 px-2.5 py-1 rounded text-[11.5px] font-sans font-semibold cursor-pointer bg-dp-secondary text-white hover:bg-dp-primary disabled:opacity-50"><LogOut size={11} /> {t('af.departedBtn')}</button>
                            <button onClick={() => doPass(a.id, current.entry_id)} disabled={addaActionId === current.entry_id} className="flex items-center gap-1 px-2.5 py-1 rounded text-[11.5px] font-sans font-semibold cursor-pointer border border-dp-outline-variant text-dp-on-surface-variant hover:bg-dp-surface-container disabled:opacity-50"><SkipForward size={11} /> {t('af.passBtn')}</button>
                          </div>
                        </div>
                      ) : (
                        <p className="font-sans text-[12.5px] text-dp-on-surface-variant mb-2">{t('af.noCurrentVehicle')}</p>
                      )}

                      {waiting.length > 0 && (
                        <div className="space-y-1.5 mb-2">
                          {waiting.map((e) => (
                            <div key={e.entry_id} className="flex items-center justify-between gap-2 bg-dp-surface-container rounded-lg px-2.5 py-1.5">
                              <span className="font-sans text-[12px] text-dp-on-surface truncate">#{e.position} {e.owner_name} · {e.vehicle_type}</span>
                              {secs === 0 && waiting[0]?.entry_id === e.entry_id && (
                                <button onClick={() => doClaim(a.id, e.entry_id)} disabled={addaActionId === e.entry_id} className="shrink-0 px-2 py-0.5 rounded text-[11px] font-sans font-semibold cursor-pointer bg-amber-600 text-white hover:bg-amber-700 disabled:opacity-50">{t('af.claimBtn')}</button>
                              )}
                              <button onClick={() => doLeave(a.id, e.entry_id)} disabled={addaActionId === e.entry_id} className="shrink-0 font-sans text-[11px] text-dp-on-surface-variant hover:text-dp-error cursor-pointer">{t('g.remove')}</button>
                            </div>
                          ))}
                        </div>
                      )}

                      <div className="flex flex-wrap items-center gap-1.5 pt-2 border-t border-dp-outline-variant/60">
                        <select value={checkInVehicleId[a.id] ?? ''} onChange={(e) => setCheckInVehicleId((s) => ({ ...s, [a.id]: e.target.value }))} className="input-field !w-auto text-[12px] py-1.5 flex-1 min-w-[140px]">
                          <option value="">{t('af.pickVehicleOption')}</option>
                          {vehicles.filter((v) => v.is_active).map((v) => <option key={v.id} value={v.id}>{v.owner_name} — {v.vehicle_type}</option>)}
                        </select>
                        <select value={checkInFareMode[a.id] ?? 'fixed'} onChange={(e) => setCheckInFareMode((s) => ({ ...s, [a.id]: e.target.value }))} className="input-field !w-auto text-[12px] py-1.5">
                          <option value="fixed">{t('af.fixedFareOption')} {a.fixed_fare_per_seat_pkr != null ? `(${fmt(a.fixed_fare_per_seat_pkr)})` : ''}</option>
                          <option value="request">{t('af.rideRequestOption')}</option>
                        </select>
                        <input type="number" value={checkInSeats[a.id] || ''} onChange={(e) => setCheckInSeats((s) => ({ ...s, [a.id]: +e.target.value }))} placeholder={t('af.seatsAvailablePlaceholder')} className="input-field !w-24 text-[12px] py-1.5" />
                        <button onClick={() => doCheckIn(a.id)} disabled={addaActionId === a.id} className="px-3 py-1.5 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary disabled:opacity-50">{t('af.checkInBtn')}</button>
                      </div>
                    </div>
                  )
                })}
                {addas.length === 0 && <p className="font-sans text-[13px] text-dp-on-surface-variant col-span-full">{t('af.noAddasYet')}</p>}
              </div>
            </div>
          )}

          {showRates && (
            <div className="bg-white border border-dp-outline-variant rounded-lg p-4 mb-6">
              <p className="font-sans text-[13px] font-bold text-dp-on-surface mb-1">{t('cm.ratesHeading')}</p>
              <p className="font-sans text-[12px] text-dp-on-surface-variant mb-3">{t('cm.ratesHint')}</p>
              <div className="space-y-1.5 mb-3">
                {rates.map((r) => (
                  <div key={r.id} className="flex items-center justify-between gap-3 bg-dp-surface-container rounded-lg px-3 py-2">
                    <span className="font-sans text-[13px] text-dp-on-surface">{r.vehicle_type} — {r.classification === 'intercity' ? t('mk.intercity') : t('mk.outOfCity')}</span>
                    <div className="flex items-center gap-2 shrink-0">
                      <span className="font-sans text-[13px] font-bold text-dp-secondary ltr-num">{r.commission_pct}%</span>
                      <button onClick={() => deleteRate(r.id)} className="p-1 text-dp-on-surface-variant hover:text-dp-error cursor-pointer"><Trash2 size={13} /></button>
                    </div>
                  </div>
                ))}
                {rates.length === 0 && <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{t('cm.noRatesYet')}</p>}
              </div>
              <div className="flex flex-wrap items-center gap-2">
                <select value={newRate.vehicle_type} onChange={(e) => setNewRate({ ...newRate, vehicle_type: e.target.value })} className="input-field flex-1 min-w-[140px]">
                  <option value="">{t('vr.categoryPickerLabel')}</option>
                  {categories.map((c) => <option key={c.id} value={c.name}>{c.emoji} {isUrdu && c.name_ur ? c.name_ur : c.name}</option>)}
                </select>
                <select value={newRate.classification} onChange={(e) => setNewRate({ ...newRate, classification: e.target.value })} className="input-field w-auto">
                  <option value="intercity">{t('mk.intercity')}</option>
                  <option value="out_of_city">{t('mk.outOfCity')}</option>
                </select>
                <input type="number" value={newRate.commission_pct || ''} onChange={(e) => setNewRate({ ...newRate, commission_pct: +e.target.value })} placeholder="%" className="input-field w-20" />
                <button onClick={saveRate} disabled={savingRate} className="px-3 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary disabled:opacity-50">{t('g.saveChanges')}</button>
              </div>
            </div>
          )}

          {showDispatchBands && (
            <div className="bg-white border border-dp-outline-variant rounded-lg p-4 mb-6">
              <p className="font-sans text-[13px] font-bold text-dp-on-surface mb-1">{t('cm.dispatchBandsHeading')}</p>
              <p className="font-sans text-[12px] text-dp-on-surface-variant mb-3">{t('cm.dispatchBandsHint')}</p>
              <div className="space-y-1.5 mb-3">
                {dispatchBands.map((b) => (
                  <div key={b.id} className="flex items-center justify-between gap-3 bg-dp-surface-container rounded-lg px-3 py-2">
                    <span className="font-sans text-[13px] text-dp-on-surface ltr-num">{b.min_distance_km}km{b.max_distance_km != null ? ` – ${b.max_distance_km}km` : '+'}</span>
                    <div className="flex items-center gap-2 shrink-0">
                      <span className="font-sans text-[13px] font-bold text-dp-secondary ltr-num">{b.commission_pct}%</span>
                      <button onClick={() => deleteBand(b.id)} className="p-1 text-dp-on-surface-variant hover:text-dp-error cursor-pointer"><Trash2 size={13} /></button>
                    </div>
                  </div>
                ))}
                {dispatchBands.length === 0 && <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{t('cm.noDispatchBandsYet')}</p>}
              </div>
              <div className="flex flex-wrap items-center gap-2">
                <input type="number" value={newBand.min_distance_km || ''} onChange={(e) => setNewBand({ ...newBand, min_distance_km: +e.target.value })} placeholder={t('cm.minKmPlaceholder')} className="input-field w-28" />
                <input type="number" value={newBand.max_distance_km} onChange={(e) => setNewBand({ ...newBand, max_distance_km: e.target.value === '' ? '' : +e.target.value })} placeholder={t('cm.maxKmPlaceholder')} className="input-field w-28" />
                <input type="number" value={newBand.commission_pct || ''} onChange={(e) => setNewBand({ ...newBand, commission_pct: +e.target.value })} placeholder="%" className="input-field w-20" />
                <button onClick={saveBand} disabled={savingBand} className="px-3 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary disabled:opacity-50">{t('g.saveChanges')}</button>
              </div>
            </div>
          )}

          {showShareAgreements && (
            <div className="bg-white border border-dp-outline-variant rounded-lg p-4 mb-6">
              <p className="font-sans text-[13px] font-bold text-dp-on-surface mb-1">{t('cm.shareAgreementsHeading')}</p>
              <p className="font-sans text-[12px] text-dp-on-surface-variant mb-3">{t('cm.shareAgreementsHint')}</p>
              <div className="space-y-1.5 mb-3">
                {shareAgreements.map((s) => {
                  const tenant = otherTenants.find((tn) => tn.id === s.target_tenant_id)
                  return (
                    <div key={s.id} className="flex items-center justify-between gap-3 bg-dp-surface-container rounded-lg px-3 py-2">
                      <span className="font-sans text-[13px] text-dp-on-surface">{t(`mk.shareCategory.${s.category}`)} → {isUrdu ? (tenant?.name_ur ?? tenant?.name) : tenant?.name ?? s.target_tenant_id}</span>
                      <button onClick={() => deleteShare(s.id)} className="p-1 text-dp-on-surface-variant hover:text-dp-error cursor-pointer shrink-0"><Trash2 size={13} /></button>
                    </div>
                  )
                })}
                {shareAgreements.length === 0 && <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{t('cm.noShareAgreementsYet')}</p>}
              </div>
              <div className="flex flex-wrap items-center gap-2">
                <select value={newShare.category} onChange={(e) => setNewShare({ ...newShare, category: e.target.value })} className="input-field w-auto">
                  {SHARE_CATEGORIES.map((c) => <option key={c} value={c}>{t(`mk.shareCategory.${c}`)}</option>)}
                </select>
                <select value={newShare.target_tenant_id} onChange={(e) => setNewShare({ ...newShare, target_tenant_id: e.target.value })} className="input-field flex-1 min-w-[160px]">
                  <option value="">{t('cm.pickVillageOption')}</option>
                  {otherTenants.map((tn) => <option key={tn.id} value={tn.id}>{isUrdu ? (tn.name_ur ?? tn.name) : tn.name}</option>)}
                </select>
                <button onClick={saveShare} disabled={savingShare} className="px-3 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary disabled:opacity-50">{t('g.saveChanges')}</button>
              </div>
            </div>
          )}

          {showNotStarted && (
            <div className="bg-white border border-dp-outline-variant rounded-lg p-4 mb-6">
              <p className="font-sans text-[13px] font-bold text-dp-on-surface mb-1">{t('mv.notStartedHeading')}</p>
              <p className="font-sans text-[12px] text-dp-on-surface-variant mb-3">{t('mv.notStartedHint')}</p>
              <div className="space-y-1.5">
                {notStarted.map((r) => (
                  <div key={r.route_id} className="flex flex-col gap-1.5 bg-dp-surface-container rounded-lg px-3 py-2.5">
                    <div className="flex items-center justify-between gap-3">
                      <span className="font-sans text-[13px] text-dp-on-surface"><RouteLabel from={r.origin} to={r.destination} /> · {r.owner_name}{r.is_monthly_fixed ? ` · ${t('mv.monthlyFixedBadge')}` : ''}</span>
                      <span className="font-sans text-[11.5px] text-dp-on-surface-variant shrink-0"><bdi dir="ltr" className="ltr-num">{r.departure_time?.slice(0, 5)} · {r.rider_count}</bdi> {t('mk.seatsLabel')}</span>
                    </div>
                    {subFor === r.route_id ? (
                      <div className="flex flex-col gap-1.5">
                        <input value={subSearch} onChange={(e) => setSubSearch(e.target.value)} placeholder={t('mv.handOffSearchPlaceholder')} className="input-field" />
                        {subResults.map((v) => (
                          <button key={v.id} onClick={() => confirmAssignSubstitute(v.id)} disabled={assigningSub}
                            className="flex items-center justify-between gap-2 border border-dp-outline-variant rounded-lg px-2.5 py-1.5 cursor-pointer disabled:opacity-50">
                            <span className="font-sans text-[12.5px]">{v.owner_name} · {v.vehicle_type}</span>
                            <span className="font-sans text-[11px] text-dp-on-surface-variant ltr-num">{v.vehicle_number}</span>
                          </button>
                        ))}
                        <button onClick={() => { setSubFor(null); setSubSearch('') }} className="font-sans text-[11.5px] text-dp-on-surface-variant cursor-pointer self-start">{t('action.cancel')}</button>
                      </div>
                    ) : (
                      <button onClick={() => setSubFor(r.route_id)} className="self-start px-2.5 py-1 rounded-lg text-[11.5px] font-sans font-semibold cursor-pointer bg-dp-secondary text-white">{t('mv.assignSubstituteBtn')}</button>
                    )}
                  </div>
                ))}
                {notStarted.length === 0 && <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{t('mv.notStartedEmpty')}</p>}
              </div>
            </div>
          )}

          {loading && <p className="text-center py-8 text-dp-on-surface-variant font-sans text-[14px]"><LoadingDots /></p>}
          {!loading && vehicles.length === 0 && <p className="text-center py-8 text-dp-on-surface-variant font-sans text-[14px]">{t('mk.noVehiclesYet')}</p>}

          {!loading && vehicles.length > 0 && (
            <div className="flex flex-col sm:flex-row gap-2.5 mb-4">
              <div className="relative flex-1">
                <Search size={14} className="absolute top-1/2 -translate-y-1/2 start-3 text-dp-on-surface-variant" />
                <input value={vehicleQuery} onChange={(e) => setVehicleQuery(e.target.value)} placeholder={t('mk.searchVehiclesPlaceholder')} className="input-field ps-9" />
              </div>
              <select value={vehicleStatusFilter} onChange={(e) => setVehicleStatusFilter(e.target.value as 'all' | 'active' | 'blocked')} className="input-field sm:w-auto">
                <option value="all">{t('mk.vehicleFilterAll')}</option>
                <option value="active">{t('mk.vehicleFilterActive')}</option>
                <option value="blocked">{t('mk.vehicleFilterBlocked')}</option>
              </select>
              <select value={vehicleTypeFilter} onChange={(e) => setVehicleTypeFilter(e.target.value)} className="input-field sm:w-auto">
                <option value="">{t('mk.vehicleFilterAllTypes')}</option>
                {distinctVehicleTypes.map((vt) => <option key={vt} value={vt}>{vt}</option>)}
              </select>
              <select value={vehicleFleetFilter} onChange={(e) => setVehicleFleetFilter(e.target.value)} className="input-field sm:w-auto">
                <option value="">{t('mk.vehicleFilterAllFleets')}</option>
                <option value="__none__">{t('mk.vehicleFilterIndependent')}</option>
                {fleets.map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}
              </select>
            </div>
          )}
          {!loading && vehicles.length > 0 && visibleVehicles.length === 0 && (
            <p className="text-center py-8 text-dp-on-surface-variant font-sans text-[14px]">{t('mk.noVehiclesMatchFilter')}</p>
          )}

          <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
            {visibleVehicles.map((v) => (
              <button key={v.id} onClick={() => openVehicle(v)} className="text-start bg-white border border-dp-outline-variant rounded-lg p-4 hover:border-dp-secondary transition-colors cursor-pointer">
                <div className="flex items-start justify-between gap-2">
                  <div className="min-w-0">
                    {/* Fix-list, 2026-12-22: a fleet vehicle's own
                        owner_name holds whoever is currently assigned to
                        drive it, not who owns the fleet -- show the
                        fleet + its real owner instead for any vehicle
                        with a fleet_id; independent owner-operators are
                        unaffected (no fleet_id, same display as before). */}
                    {v.fleet_id && fleetById[v.fleet_id] ? (
                      <>
                        <p className="font-sans text-[15px] font-bold text-dp-on-surface truncate">{fleetById[v.fleet_id].name}</p>
                        <p className="font-sans text-[11px] text-dp-on-surface-variant truncate">{t('mk.fleetOwnerLabel')}: {fleetById[v.fleet_id].owner_name ?? '—'}</p>
                      </>
                    ) : (
                      <p className="font-sans text-[15px] font-bold text-dp-on-surface truncate">{v.owner_name}</p>
                    )}
                    <p className="font-sans text-[12px] text-dp-on-surface-variant mt-0.5">{v.vehicle_type}{v.vehicle_number ? ` · ${v.vehicle_number}` : ''}</p>
                  </div>
                  <span className={`shrink-0 status-pill ${v.is_active ? 'status-pill-success' : 'status-pill-neutral'}`}>
                    {v.is_active ? t('mk.active') : t('mk.inactive')}
                  </span>
                </div>
                <div className="flex flex-wrap items-center gap-1.5 mt-3">
                  {docStatusByVehicle[v.id] && (
                    <span className={`status-pill ${docStatusByVehicle[v.id] === 'expired' ? 'status-pill-error' : 'status-pill-warning'}`}>
                      {docStatusByVehicle[v.id] === 'expired' ? t('mk.docExpiredBadge') : t('mk.docExpiringSoonBadge')}
                    </span>
                  )}
                  {/* Seats/Routes are meaningless on a machine — seats is
                      hardcoded to 1 and it never runs a route — same
                      category list used everywhere else this session. */}
                  {!(v.offers_machinery || v.offers_tractor || v.offers_loader) && (
                    <>
                      <span className="text-[10.5px] font-bold px-2 py-0.5 rounded-full bg-dp-surface-container-high text-dp-on-surface-variant">{v.total_seats} {t('mk.seatsLabel')}</span>
                      <span className="text-[10.5px] font-bold px-2 py-0.5 rounded-full bg-dp-surface-container-high text-dp-on-surface-variant">{routeCountByVehicle[v.id] ?? 0} {t('mk.routesCount')}</span>
                    </>
                  )}
                  {v.commission_mode === 'monthly_lumpsum' && <span className="inline-flex items-center gap-1 text-[10.5px] font-bold px-2 py-0.5 rounded-full bg-violet-100 text-violet-700">{t('cm.lumpsumBadge')}</span>}
                  {v.is_online && <span className="inline-flex items-center gap-1 text-[10.5px] font-bold px-2 py-0.5 rounded-full bg-emerald-100 text-emerald-700"><span className="w-1.5 h-1.5 rounded-full bg-emerald-600" /> {t('mk.onlineBadge')}</span>}
                  {trustByVehicle[v.id] && (() => {
                    const tr = trustByVehicle[v.id]
                    const style = tr.tier === 'trusted' ? 'bg-emerald-100 text-emerald-700' : tr.tier === 'low' ? 'bg-red-100 text-dp-error' : 'bg-dp-surface-container-high text-dp-on-surface-variant'
                    return (
                      <span className={`inline-flex items-center gap-1 text-[10.5px] font-bold px-2 py-0.5 rounded-full ${style}`} title={`${t('mk.trustComplaintsLabel')}: ${tr.complaints}${tr.urgent_upheld ? ` (${tr.urgent_upheld} ${t('mk.trustUrgentLabel')})` : ''}`}>
                        <Star size={10} className="fill-current" /> {tr.rating_count > 0 ? tr.avg_stars.toFixed(1) : '—'} <span className="ltr-num opacity-70">({tr.rating_count})</span>
                      </span>
                    )
                  })()}
                  <span
                    role="button" tabIndex={0}
                    onClick={(e) => { e.stopPropagation(); setConfirmToggle(v) }}
                    onKeyDown={(e) => { if (e.key === 'Enter') { e.stopPropagation(); setConfirmToggle(v) } }}
                    className={`ms-auto text-[10.5px] font-bold px-2.5 py-1 rounded-full cursor-pointer ${v.is_active ? 'border border-dp-error text-dp-error hover:bg-red-50' : 'bg-dp-secondary text-white hover:bg-dp-primary'}`}>
                    {v.is_active ? t('mk.blockVehicleBtn') : t('mk.unblockVehicleBtn')}
                  </span>
                </div>
              </button>
            ))}
          </div>
        </>
      ) : (
        <>
          <div className="flex items-center justify-between gap-3 flex-wrap mb-6">
            <div>
              <button onClick={() => setSelected(null)} className="font-sans text-[11px] font-semibold text-dp-secondary hover:underline cursor-pointer mb-1">{t('mk.backToVehicles')}</button>
              <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2">
                {selected.owner_name}
                {trustByVehicle[selected.id] && (() => {
                  const tr = trustByVehicle[selected.id]
                  const style = tr.tier === 'trusted' ? 'bg-emerald-100 text-emerald-700' : tr.tier === 'low' ? 'bg-red-100 text-dp-error' : 'bg-dp-surface-container-high text-dp-on-surface-variant'
                  return (
                    <span className={`inline-flex items-center gap-1 text-[12px] font-bold px-2 py-1 rounded-full ${style}`}>
                      <Star size={12} className="fill-current" /> {tr.rating_count > 0 ? tr.avg_stars.toFixed(1) : '—'} <span className="ltr-num opacity-70">({tr.rating_count})</span>
                      {tr.complaints > 0 && <span>· <bdi dir="ltr" className="ltr-num">{tr.complaints}</bdi> {t('mk.trustComplaintsLabel')}</span>}
                    </span>
                  )
                })()}
              </h1>
            </div>
            <div className="flex items-center gap-2">
              <button onClick={() => setConfirmToggle(selected)} className={`flex items-center gap-1.5 px-3 py-2 rounded-lg font-sans text-[11px] font-semibold cursor-pointer ${selected.is_active ? 'border border-dp-error text-dp-error hover:bg-red-50' : 'bg-dp-secondary text-white hover:bg-dp-primary'}`}>
                {selected.is_active ? <><Ban size={14} /> {t('mk.blockVehicleBtn')}</> : <><CheckCircle2 size={14} /> {t('mk.unblockVehicleBtn')}</>}
              </button>
              <button onClick={() => openEditVehicle(selected)} className="flex items-center gap-1.5 px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-surface-container"><Pencil size={14} /> {t('mk.editVehicleBtn')}</button>
              <button onClick={() => setConfirmArchive(selected)} title={t('mk.deleteVehicleTempNote')} className="flex items-center gap-1.5 px-3 py-2 border border-dp-outline-variant text-dp-on-surface-variant rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-red-50 hover:text-dp-error hover:border-dp-error"><Archive size={14} /> {t('mk.deleteVehicleBtn')}</button>
              <button onClick={openNewRoute} className="flex items-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all"><PlusCircle size={16} /> {t('mk.newRouteBtn')}</button>
            </div>
          </div>

          {routes.length === 0 && <p className="text-center py-8 text-dp-on-surface-variant font-sans text-[14px]">{t('mk.noRoutesYet')}</p>}

          <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
            {routes.map((r) => (
              <div key={r.id} className="bg-white border border-dp-outline-variant rounded-lg p-4">
                <div className="flex items-start justify-between gap-2">
                  <p className="font-sans text-[14.5px] font-bold text-dp-on-surface flex items-center gap-1.5">
                    <MapPin size={14} className="text-dp-secondary shrink-0" />
                    <RouteLabel from={isUrdu && r.origin_ur ? r.origin_ur : r.origin} to={isUrdu && r.destination_ur ? r.destination_ur : r.destination} />
                  </p>
                  <span className={`shrink-0 text-[10px] font-bold uppercase px-2 py-0.5 rounded-full ${r.classification === 'intercity' ? 'bg-sky-100 text-sky-700' : 'bg-violet-100 text-violet-700'}`}>
                    {r.classification === 'intercity' ? t('mk.intercity') : t('mk.outOfCity')}
                  </span>
                </div>
                <p className="font-sans text-[15px] font-bold text-dp-secondary mt-1.5">{fmt(r.headline_fare_per_seat ?? r.fare_per_seat_pkr)} <span className="font-normal text-dp-on-surface-variant text-[12px]">{t('mk.perSeat')}</span></p>
                <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1">
                  {r.departure_time ? r.departure_time.slice(0, 5) : t('mk.noFixedTime')}
                  {' · '}
                  {r.days_of_week.length === 7 ? t('mk.everyDay') : r.days_of_week.map((d) => t(DAY_KEYS[d])).join(isUrdu ? '، ' : ', ')}
                </p>
                {!r.is_active && <span className="inline-block mt-1.5 text-[10px] font-bold uppercase px-2 py-0.5 rounded-full bg-dp-surface-container-high text-dp-on-surface-variant">{t('mk.inactive')}</span>}
                <div className="flex items-center gap-1 mt-2 pt-2 border-t border-dp-outline-variant/60">
                  <button onClick={() => openEditRoute(r)} className="p-1.5 text-dp-on-surface-variant hover:text-dp-primary cursor-pointer"><Pencil size={14} /></button>
                  <button onClick={() => deleteRoute(r)} className="p-1.5 text-dp-on-surface-variant hover:text-dp-error cursor-pointer"><Trash2 size={14} /></button>
                </div>
              </div>
            ))}
          </div>

          {bookings.length > 0 && (
            <div className="mt-8">
              <p className="font-sans text-[12px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-2.5">{t('mp.bookingsHeading')}</p>
              <div className="space-y-2">
                {bookings.map((b) => (
                  <div key={b.id} className="bg-white border border-dp-outline-variant rounded-lg p-3.5">
                    <div className="flex items-start justify-between gap-3">
                      <div className="min-w-0">
                        <p className="font-sans text-[13px] font-semibold text-dp-on-surface truncate">
                          {b.vehicle_routes ? <RouteLabel from={isUrdu && b.vehicle_routes.origin_ur ? b.vehicle_routes.origin_ur : b.vehicle_routes.origin} to={isUrdu && b.vehicle_routes.destination_ur ? b.vehicle_routes.destination_ur : b.vehicle_routes.destination} /> : '—'}
                        </p>
                        <p className="font-sans text-[12px] text-dp-on-surface-variant mt-0.5">{new Date(b.travel_date).toLocaleDateString('en-GB')} · {b.seats} {t('mk.seatsLabel')}</p>
                      </div>
                      <p className="font-sans text-[14px] font-bold text-dp-secondary shrink-0">{fmt(b.total_amount_pkr)}</p>
                    </div>
                    <div className="flex items-center justify-between gap-2 mt-2.5 pt-2.5 border-t border-dp-outline-variant/60">
                      {b.status === 'confirmed' && <span className="inline-flex items-center gap-1 text-emerald-700 text-[11px] font-bold"><CheckCircle2 size={12} /> {t('mp.confirmedStatus')}</span>}
                      {b.status === 'rejected' && <span className="inline-flex items-center gap-1 text-dp-error text-[11px] font-bold" title={b.rejected_reason ?? undefined}><XCircle size={12} /> {t('mp.rejectedStatus')}</span>}
                      {b.status === 'announced' && <span className="inline-flex items-center gap-1 text-amber-700 text-[11px] font-bold"><Clock size={12} /> {t('mp.awaitingStatus')}</span>}
                      {/* 2.1, Dec 24 review: 'cancelled'/'no_show' fell
                          through with no badge at all -- same Urdu
                          labels fleet/bookings/page.tsx already uses
                          for these exact two statuses. */}
                      {b.status === 'cancelled' && <span className="inline-flex items-center gap-1 text-dp-error text-[11px] font-bold"><XCircle size={12} /> {t('mv.statusFilterCancelledOption')}</span>}
                      {b.status === 'no_show' && <span className="inline-flex items-center gap-1 text-dp-error text-[11px] font-bold"><XCircle size={12} /> {t('mv.noShowLabel')}</span>}
                      {b.status === 'announced' && (
                        <div className="flex items-center gap-1.5">
                          <button onClick={() => rejectBooking(b)} disabled={bookingActionId === b.id} className="px-2.5 py-1 rounded text-[11px] font-sans font-semibold cursor-pointer border border-dp-outline-variant text-dp-on-surface-variant hover:bg-dp-surface-container disabled:opacity-50">{t('mp.rejectBtn')}</button>
                          <button onClick={() => confirmBooking(b)} disabled={bookingActionId === b.id} className="px-2.5 py-1 rounded text-[11px] font-sans font-semibold cursor-pointer bg-dp-secondary text-white hover:bg-dp-primary disabled:opacity-50">{t('mp.confirmBtn')}</button>
                        </div>
                      )}
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}

          {topups.filter((tp) => tp.status === 'announced').length > 0 && (
            <div className="mt-8">
              <p className="font-sans text-[12px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-2.5">{t('cm.topupsHeading')}</p>
              <div className="space-y-2">
                {topups.filter((tp) => tp.status === 'announced').map((tp) => (
                  <div key={tp.id} className="flex items-center justify-between gap-3 bg-white border border-dp-outline-variant rounded-lg p-3.5">
                    <p className="font-sans text-[14px] font-bold text-dp-secondary">{fmt(tp.amount_pkr)}</p>
                    <div className="flex items-center gap-1.5">
                      <button onClick={() => rejectTopup(tp.id)} disabled={topupActionId === tp.id} className="px-2.5 py-1 rounded text-[11px] font-sans font-semibold cursor-pointer border border-dp-outline-variant text-dp-on-surface-variant hover:bg-dp-surface-container disabled:opacity-50">{t('mp.rejectBtn')}</button>
                      <button onClick={() => confirmTopup(tp.id)} disabled={topupActionId === tp.id} className="px-2.5 py-1 rounded text-[11px] font-sans font-semibold cursor-pointer bg-dp-secondary text-white hover:bg-dp-primary disabled:opacity-50">{t('mp.confirmBtn')}</button>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}

          {selected.commission_mode === 'monthly_lumpsum' && (
            <div className="mt-8">
              <p className="font-sans text-[12px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-2.5">{t('cm.chargeHistoryHeading')}</p>
              {charges.length === 0 && <p className="font-sans text-[13px] text-dp-on-surface-variant">{t('cm.noChargesYet')}</p>}
              <div className="space-y-1.5">
                {charges.map((c) => (
                  <div key={c.id} className="flex items-center justify-between gap-3 bg-white border border-dp-outline-variant rounded-lg px-3.5 py-2.5">
                    <p className="font-sans text-[13px] text-dp-on-surface">{c.period}</p>
                    <p className="font-sans text-[13.5px] font-bold text-dp-secondary">{fmt(c.amount_pkr)}</p>
                  </div>
                ))}
              </div>
            </div>
          )}
        </>
      )}

      {showVehicleForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowVehicleForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-lg max-h-[92vh] overflow-y-auto" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{editingVehicle ? t('mk.editVehicleBtn') : t('mk.newVehicleBtn')}</h2>
              <button onClick={() => setShowVehicleForm(false)} className="cursor-pointer"><X size={20} /></button>
            </div>
            <div className="space-y-3">
              <input value={vehicleForm.owner_name} onChange={(e) => setVehicleForm({ ...vehicleForm, owner_name: e.target.value })} placeholder={t('mk.ownerNamePlaceholder')} className="input-field" />
              <div className="grid grid-cols-2 gap-3">
                <input value={vehicleForm.owner_mobile} onChange={(e) => setVehicleForm({ ...vehicleForm, owner_mobile: e.target.value })} placeholder={t('a.phone')} className="input-field" />
                <input value={vehicleForm.owner_whatsapp} onChange={(e) => setVehicleForm({ ...vehicleForm, owner_whatsapp: e.target.value })} placeholder={t('w.whatsapp')} className="input-field" />
              </div>
              <div>
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1.5">{t('vr.categoryPickerLabel')}</label>
                <div className="grid grid-cols-4 gap-2">
                  {categories.map((c) => {
                    const on = vehicleForm.category_id === c.id
                    return (
                      <button key={c.id} type="button" onClick={() => pickCategory(c)}
                        className="flex flex-col items-center gap-1 py-2.5 rounded-xl border-2 cursor-pointer transition-colors"
                        style={{ borderColor: on ? '#166534' : '#e5e2d0', background: on ? '#F0FDF4' : '#fff' }}>
                        <span className="text-[20px]">{c.emoji}</span>
                        <span className="font-sans text-[10px] font-semibold text-dp-on-surface text-center leading-tight">{isUrdu && c.name_ur ? c.name_ur : c.name}</span>
                      </button>
                    )
                  })}
                </div>
                {categories.length === 0 && <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('vr.categoryRequiredError')}</p>}
              </div>

              {selectedVehicleCategory && (
                <div className="bg-[#F0FDF4] border border-[#bbf7d0] rounded-xl p-3">
                  <p className="font-sans text-[11px] font-bold text-dp-secondary uppercase tracking-[0.05em] mb-1">{t('vr.rateCardHeading')}</p>
                  <div className="flex items-center justify-between font-sans text-[13px]">
                    <span className="text-dp-on-surface-variant">{t('vr.rateCardPerKmLabel')}</span>
                    <span className="font-bold text-dp-on-surface ltr-num">₨{fmt(selectedVehicleCategory.per_km_pkr)}</span>
                  </div>
                  <div className="flex items-center justify-between font-sans text-[13px] mt-1">
                    <span className="text-dp-on-surface-variant">{t('vr.rateCardCommissionLabel')}</span>
                    <span className="font-bold text-dp-on-surface ltr-num">{selectedVehicleCategory.intercity_commission_pct}%</span>
                  </div>
                </div>
              )}

              <div>
                <div className="relative">
                  <Search size={14} className="absolute top-1/2 -translate-y-1/2 start-3 text-dp-on-surface-variant" />
                  <input value={vehicleForm.model || modelQuery} onChange={(e) => { setModelQuery(e.target.value); setVehicleForm({ ...vehicleForm, model: '' }) }} placeholder={t('vr.modelSearchPlaceholder')} className="input-field ps-9" />
                </div>
                {modelResults.length > 0 && !vehicleForm.model && (
                  <div className="border border-dp-outline-variant rounded-lg mt-1.5 overflow-hidden">
                    {modelResults.map((m) => (
                      <button key={m.id} type="button" onClick={() => pickModel(m)} className="w-full text-start px-3 py-2 font-sans text-[11px] cursor-pointer hover:bg-dp-surface-container border-b border-dp-outline-variant/40 last:border-0">
                        {m.make} {m.model}
                      </button>
                    ))}
                  </div>
                )}
                {modelQuery.trim() && modelResults.length === 0 && !vehicleForm.model && (
                  <div className="mt-1.5">
                    {!showAddModel ? (
                      <button type="button" onClick={() => { setShowAddModel(true); setNewModel(modelQuery) }} className="flex items-center gap-1 font-sans text-[11px] font-semibold text-dp-secondary cursor-pointer">
                        <Plus size={12} /> {t('vr.modelNotListedHint')} {t('vr.addModelBtn')}
                      </button>
                    ) : (
                      <div className="flex flex-col gap-1.5 border border-dp-outline-variant rounded-lg p-2.5">
                        <input value={newMake} onChange={(e) => setNewMake(e.target.value)} placeholder={t('vr.newMakePlaceholder')} className="input-field" />
                        <input value={newModel} onChange={(e) => setNewModel(e.target.value)} placeholder={t('vr.newModelPlaceholder')} className="input-field" />
                        <button type="button" onClick={addNewModel} disabled={addingModel} className="w-full py-2 rounded-lg bg-dp-secondary text-white font-sans text-[11px] font-bold cursor-pointer disabled:opacity-50">
                          {addingModel ? t('action.saving') : t('vr.addModelBtn')}
                        </button>
                      </div>
                    )}
                  </div>
                )}
              </div>

              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="t-label block mb-1">{t('mk.vehicleNumberPlaceholder')}</label>
                  <input value={vehicleForm.vehicle_number} onChange={(e) => setVehicleForm({ ...vehicleForm, vehicle_number: e.target.value })} placeholder="" className="input-field" />
                </div>
                {!isEquipmentCategory && (
                  <input type="number" value={vehicleForm.total_seats || ''} onChange={(e) => setVehicleForm({ ...vehicleForm, total_seats: +e.target.value })} className="input-field" placeholder={t('mk.totalSeatsLabel')} />
                )}
              </div>
              <div className="grid grid-cols-2 gap-3">
                <input value={vehicleForm.color} onChange={(e) => setVehicleForm({ ...vehicleForm, color: e.target.value })} placeholder={t('mv.colorPlaceholder')} className="input-field" />
                {!isEquipmentCategory && (
                  <label className="flex items-center gap-2 cursor-pointer">
                    <input type="checkbox" checked={vehicleForm.has_ac} onChange={(e) => setVehicleForm({ ...vehicleForm, has_ac: e.target.checked })} className="accent-dp-secondary" />
                    <span className="font-sans text-[13.5px] text-dp-on-surface">{t('mv.hasAcLabel')}</span>
                  </label>
                )}
              </div>
              <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={vehicleForm.is_active} onChange={(e) => setVehicleForm({ ...vehicleForm, is_active: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('mk.vehicleActiveLabel')}</span></label>
              {/* Night booking / out-of-city / service classes / per-km /
                  hourly / shadi / rental-tier are all passenger-trip
                  concepts a crane or tractor never has — self-service
                  machinery registration (create_fleet_vehicle_direct)
                  never touches any of these columns either. */}
              {!isEquipmentCategory && (
                <>
                  <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={vehicleForm.night_booking_enabled} onChange={(e) => setVehicleForm({ ...vehicleForm, night_booking_enabled: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('af.nightBookingLabel')}</span></label>
                  <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={vehicleForm.allows_out_of_city} onChange={(e) => setVehicleForm({ ...vehicleForm, allows_out_of_city: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('mk.allowsOutOfCityLabel')}</span></label>
                  <p className="font-sans text-[11px] text-dp-on-surface-variant -mt-1.5">{t('mk.allowsOutOfCityHint')}</p>
                  {serviceClasses.length > 0 && (
                    <div>
                      <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1.5">{t('mk.serviceClassesLabel')}</label>
                      <div className="flex flex-wrap gap-1.5">
                        {serviceClasses.map((sc) => {
                          const on = vehicleClassIds.includes(sc.id)
                          return (
                            <button key={sc.id} type="button"
                              onClick={() => setVehicleClassIds((ids) => ids.includes(sc.id) ? ids.filter((x) => x !== sc.id) : [...ids, sc.id])}
                              className={`px-2.5 py-1.5 rounded-full text-[11px] font-sans font-semibold cursor-pointer transition-colors ${on ? 'bg-dp-secondary text-white' : 'bg-dp-surface-container text-dp-on-surface-variant border border-dp-outline-variant'}`}>
                              {isUrdu && sc.name_ur ? sc.name_ur : sc.name}
                            </button>
                          )
                        })}
                      </div>
                      <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('mk.serviceClassesHint')}</p>
                    </div>
                  )}
                  <div>
                    <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('mk.perKmRateLabel')}</label>
                    <input type="number" value={vehicleForm.per_km_pkr ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, per_km_pkr: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder="0" />
                    <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('mk.perKmRateHint')}</p>
                  </div>

                  {/* Hourly rental / shadi rates — deliberately admin-only,
                      unlike per_km_pkr above: a bigger, less-frequent
                      transaction worth more oversight, confirmed directly. */}
                  <div className="pt-2 border-t border-dp-outline-variant/60">
                    <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('mk.hourlyRateLabel')}</label>
                    <div className="grid grid-cols-3 gap-2">
                      <div>
                        <input type="number" value={vehicleForm.hourly_rate_pkr ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, hourly_rate_pkr: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.hourlyRatePlaceholder')} />
                      </div>
                      <div>
                        <input type="number" value={vehicleForm.hourly_included_km ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, hourly_included_km: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.includedKmPlaceholder')} />
                      </div>
                      <div>
                        <input type="number" value={vehicleForm.hourly_overage_per_km_pkr ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, hourly_overage_per_km_pkr: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.overageRatePlaceholder')} />
                      </div>
                    </div>
                    <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('mk.hourlyRateHint')}</p>
                  </div>

                  <div>
                    <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('mk.shadiRateLabel')}</label>
                    <input type="number" value={vehicleForm.shadi_full_day_rate_pkr ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, shadi_full_day_rate_pkr: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.shadiRatePlaceholder')} />
                    <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('mk.shadiRateHint')}</p>
                  </div>

                  <div className="pt-2 border-t border-dp-outline-variant/60">
                    {/* 838: the three per-vehicle rental inputs that used to
                        sit here (rental_base_pkr / per_km / wait_hour) are
                        retired — nothing has priced from them since 787;
                        every Hourly/Rental booking is matched and priced by
                        the rental category below via its fare card
                        (Marketplace Reference). Columns kept for history. */}
                    <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('mk.rentalRateLabel')}</label>
                    <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('mk.rentalRateFromTierNote')}</p>
                    <div className="mt-2">
                      <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('vp.yourRentalTierLabel')}</label>
                      <select value={vehicleForm.rental_tier} onChange={(e) => setVehicleForm({ ...vehicleForm, rental_tier: e.target.value })} className="input-field">
                        <option value="">—</option>
                        <option value="small_ac">{t('vp.rentalTier.small_ac')}</option>
                        <option value="small_non_ac">{t('vp.rentalTier.small_non_ac')}</option>
                        <option value="big_ac">{t('vp.rentalTier.big_ac')}</option>
                        <option value="big_non_ac">{t('vp.rentalTier.big_non_ac')}</option>
                        <option value="suv">{t('vp.rentalTier.suv')}</option>
                        <option value="luxury">{t('vp.rentalTier.luxury')}</option>
                        <option value="van">{t('vp.rentalTier.van')}</option>
                        <option value="hiace">{t('vp.rentalTier.hiace')}</option>
                        <option value="coaster">{t('vp.rentalTier.coaster')}</option>
                        <option value="bus">{t('vp.rentalTier.bus')}</option>
                      </select>
                    </div>
                    {/* Real ask, 2026-11-03: "there is no model year picker
                        for the rider... we can choose a model year" — 787
                        broadcasts an hourly/rental request to vehicles of a
                        matching model_year first, falling back to the
                        whole category otherwise. Nothing to match against
                        without this on file. */}
                    <div className="mt-2">
                      <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('mv.modelYearLabel')}</label>
                      <select value={vehicleForm.model_year ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, model_year: e.target.value ? Number(e.target.value) : null })} className="input-field">
                        <option value="">—</option>
                        {MODEL_YEAR_OPTIONS.map((y) => <option key={y} value={y}>{y}</option>)}
                      </select>
                      {selectedFareGuide && (
                        <div className="mt-2 rounded-lg bg-dp-surface-variant/40 p-2.5 font-sans text-[11.5px] text-dp-on-surface-variant leading-[1.7]">
                          <p className="font-semibold text-dp-on-surface mb-0.5">{t('mk.suggestedRateHeading')}</p>
                          <p>{t('mk.suggestedHourlyLine').replace('{rate}', String(selectedFareGuide.hourly_rate_pkr)).replace('{km}', String(selectedFareGuide.hourly_included_km_per_hour)).replace('{over}', String(selectedFareGuide.hourly_overage_per_km_pkr))}</p>
                          <p>{t('mk.suggestedRentalLine').replace('{base}', String(selectedFareGuide.rental_base_pkr)).replace('{perkm}', String(selectedFareGuide.rental_per_km_pkr)).replace('{wait}', String(selectedFareGuide.rental_wait_hour_pkr))}</p>
                        </div>
                      )}
                    </div>
                  </div>
                </>
              )}

              {/* Machinery / tractor / loader — the 3 verticals imported
                  from the new "Dhab Pari Mobility" design. Tractor/loader
                  rates stay admin-only like every other vehicle type
                  (confirmed directly). Machinery is the one deliberate
                  carve-out (666): a specific crane/excavator/bulldozer is
                  a scarce, individually-priced asset, so the committee can
                  optionally set a min/max band here and the owner can then
                  self-set their own rate within it (set_own_machinery_rate,
                  driver's vehicle page) -- leave the band blank and it
                  stays fully admin-only exactly like today.
                  Mirror of the passenger-field gate above: these 3
                  toggles used to show on every vehicle regardless of
                  category, meaning an admin adding a plain Bus saw
                  "Offers Machinery/Loader/Tractor Services" checkboxes
                  and rate inputs that make no sense on it. */}
              {isEquipmentCategory && (
                <>
                  <div className="pt-2 border-t border-dp-outline-variant/60">
                    <label className="flex items-center gap-2 cursor-pointer mb-1.5"><input type="checkbox" checked={vehicleForm.offers_machinery} onChange={(e) => setVehicleForm({ ...vehicleForm, offers_machinery: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px] font-semibold">{t('mk.offersMachineryLabel')}</span></label>
                    <div className="grid grid-cols-3 gap-2">
                      <input type="number" value={vehicleForm.machinery_hourly_rate_pkr ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, machinery_hourly_rate_pkr: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.machineryRatePlaceholder')} />
                      <input type="number" value={vehicleForm.machinery_min_hours ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, machinery_min_hours: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.machineryMinHoursPlaceholder')} />
                      <input type="number" value={vehicleForm.machinery_mobilization_fee_pkr ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, machinery_mobilization_fee_pkr: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.machineryMobilizationPlaceholder')} />
                    </div>
                    <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('mk.machineryRateHint')}</p>
                    <div className="grid grid-cols-2 gap-2 mt-2">
                      <input type="number" value={vehicleForm.machinery_hourly_rate_min_pkr ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, machinery_hourly_rate_min_pkr: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.machineryRateBandMinPlaceholder')} />
                      <input type="number" value={vehicleForm.machinery_hourly_rate_max_pkr ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, machinery_hourly_rate_max_pkr: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.machineryRateBandMaxPlaceholder')} />
                    </div>
                    <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('mk.machineryRateBandHint')}</p>
                  </div>

                  <div>
                    <label className="flex items-center gap-2 cursor-pointer mb-1.5"><input type="checkbox" checked={vehicleForm.offers_loader} onChange={(e) => setVehicleForm({ ...vehicleForm, offers_loader: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px] font-semibold">{t('mk.offersLoaderLabel')}</span></label>
                    <input type="number" value={vehicleForm.loader_trip_rate_pkr ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, loader_trip_rate_pkr: e.target.value === '' ? null : +e.target.value })} className="input-field" placeholder={t('mk.loaderRatePlaceholder')} />
                    <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('mk.loaderRateHint')}</p>
                  </div>

                  <div>
                    <label className="flex items-center gap-2 cursor-pointer mb-1.5"><input type="checkbox" checked={vehicleForm.offers_tractor} onChange={(e) => setVehicleForm({ ...vehicleForm, offers_tractor: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px] font-semibold">{t('mk.offersTractorLabel')}</span></label>
                    {editingVehicle ? (
                      <div className="bg-dp-surface-container rounded-lg p-3">
                        <p className="font-sans text-[12.5px] font-bold text-dp-on-surface mb-1">{t('mk.tractorServicesLabel')}</p>
                        <p className="font-sans text-[11px] text-dp-on-surface-variant mb-2">{t('mk.tractorServicesHint')}</p>
                        <div className="space-y-1.5 mb-2">
                          {tractorServices.map((s) => (
                            <div key={s.id} className="flex items-center justify-between gap-2 bg-white rounded-lg px-2.5 py-1.5">
                              <span className="font-sans text-[12.5px] text-dp-on-surface truncate">{s.name_en} / {s.name_ur}</span>
                              <div className="flex items-center gap-2 shrink-0">
                                <span className="font-sans text-[12.5px] font-bold text-dp-secondary ltr-num">{fmt(s.rate_pkr)}</span>
                                <button onClick={() => deleteTractorService(s.id)} className="p-1 text-dp-on-surface-variant hover:text-dp-error cursor-pointer"><Trash2 size={12} /></button>
                              </div>
                            </div>
                          ))}
                          {tractorServices.length === 0 && <p className="font-sans text-[11.5px] text-dp-on-surface-variant">{t('mk.noTractorServicesYet')}</p>}
                        </div>
                        <div className="flex flex-wrap items-center gap-1.5">
                          <input value={newTractorService.name_en} onChange={(e) => setNewTractorService({ ...newTractorService, name_en: e.target.value })} placeholder={t('mk.tractorServiceNamePlaceholder')} className="input-field flex-1 min-w-[110px]" />
                          <input value={newTractorService.name_ur} onChange={(e) => setNewTractorService({ ...newTractorService, name_ur: e.target.value })} placeholder={t('mk.tractorServiceNameUrPlaceholder')} className="input-field flex-1 min-w-[110px]" style={{ fontFamily: 'var(--font-urdu-ui)' }} dir="rtl" />
                          <input type="number" value={newTractorService.rate_pkr || ''} onChange={(e) => setNewTractorService({ ...newTractorService, rate_pkr: +e.target.value })} placeholder={t('mk.tractorServiceRatePlaceholder')} className="input-field w-28" />
                          <button onClick={saveTractorService} disabled={savingTractorService} className="px-3 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary disabled:opacity-50">{t('mk.addTractorServiceBtn')}</button>
                        </div>
                      </div>
                    ) : (
                      <p className="font-sans text-[11px] text-dp-on-surface-variant">{t('mk.tractorServicesHint')}</p>
                    )}
                  </div>
                </>
              )}

              <div className="pt-2 border-t border-dp-outline-variant/60">
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('cm.modeLabel')}</label>
                <select value={vehicleForm.commission_mode} onChange={(e) => setVehicleForm({ ...vehicleForm, commission_mode: e.target.value })} className="input-field">
                  <option value="per_order">{t('cm.perOrderOption')}</option>
                  <option value="monthly_lumpsum">{t('cm.lumpsumOption')}</option>
                </select>
                {vehicleForm.commission_mode === 'per_order' ? (
                  <p className="font-sans text-[11.5px] text-dp-on-surface-variant mt-1.5">{t('cm.vehiclePerOrderHint')}</p>
                ) : (
                  <>
                    <p className="font-sans text-[11.5px] text-dp-on-surface-variant mt-1.5">{t('cm.lumpsumHint')}</p>
                    <div className="mt-2">
                      <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('cm.lumpsumFeeLabel')}</label>
                      <input type="number" value={vehicleForm.lumpsum_fee_pkr || ''} onChange={(e) => setVehicleForm({ ...vehicleForm, lumpsum_fee_pkr: +e.target.value })} className="input-field" placeholder="0" />
                    </div>
                  </>
                )}
              </div>

              <div className="pt-2 border-t border-dp-outline-variant/60">
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('cm.driverLinkLabel')}</label>
                <p className="font-sans text-[11.5px] text-dp-on-surface-variant mb-2">{t('cm.driverLinkHint')}</p>
                {keeperName ? (
                  <div className="flex items-center justify-between gap-2 bg-dp-secondary-container/40 rounded-lg px-3 py-2">
                    <span className="font-sans text-[13px] text-dp-on-surface truncate">{keeperName}</span>
                    <button onClick={unlinkKeeper} className="font-sans text-[11px] font-semibold text-dp-error cursor-pointer shrink-0">{t('g.remove')}</button>
                  </div>
                ) : (
                  <div className="flex items-center gap-2">
                    <input value={keeperMobile} onChange={(e) => setKeeperMobile(e.target.value)} placeholder={t('sk.keeperMobilePlaceholder')} className="input-field" dir="ltr" />
                    <button onClick={findKeeper} disabled={linkingKeeper} className="shrink-0 px-3 py-2.5 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-surface-container disabled:opacity-50">{t('sk.linkBtn')}</button>
                  </div>
                )}
              </div>

              {/* Minimal fleet-booker support (844): a vehicle can
                  optionally belong to a fleet, letting its owning
                  portal_user create/manage routes for every vehicle in
                  that fleet, not just this one. No fleet dashboard —
                  this dropdown + inline quick-add is the whole admin
                  surface for it. */}
              <div className="pt-2 border-t border-dp-outline-variant/60">
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('mk.fleetLabel')}</label>
                <p className="font-sans text-[11.5px] text-dp-on-surface-variant mb-2">{t('mk.fleetHint')}</p>
                <select value={vehicleForm.fleet_id ?? ''} onChange={(e) => setVehicleForm({ ...vehicleForm, fleet_id: e.target.value || null })} className="input-field">
                  <option value="">{t('mk.fleetNoneOption')}</option>
                  {fleets.map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}
                </select>
                {showAddFleet ? (
                  <div className="flex items-center gap-2 mt-2">
                    <input value={newFleetName} onChange={(e) => setNewFleetName(e.target.value)} placeholder={t('mk.fleetNamePlaceholder')} className="input-field" />
                    <button onClick={addNewFleet} disabled={addingFleet || !vehicleForm.portal_user_id} className="shrink-0 px-3 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer disabled:opacity-50">{addingFleet ? t('action.saving') : t('action.add')}</button>
                  </div>
                ) : (
                  <button onClick={() => setShowAddFleet(true)} className="mt-2 font-sans text-[11px] font-semibold text-dp-secondary cursor-pointer">+ {t('mk.fleetAddNewBtn')}</button>
                )}
                {!vehicleForm.portal_user_id && <p className="font-sans text-[10.5px] text-dp-on-surface-variant mt-1">{t('mk.fleetNeedsKeeperHint')}</p>}
              </div>

              <button onClick={saveVehicle} disabled={saving} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all disabled:opacity-50">{saving ? t('action.saving') : t('g.saveChanges')}</button>
            </div>
          </div>
        </div>
      )}

      {showRouteForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowRouteForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-lg max-h-[92vh] overflow-y-auto" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{editingRoute ? t('mk.editRouteBtn') : t('mk.newRouteBtn')}</h2>
              <button onClick={() => setShowRouteForm(false)} className="cursor-pointer"><X size={20} /></button>
            </div>
            <div className="space-y-3">
              <div className="grid grid-cols-2 gap-3">
                <input value={routeForm.origin} onChange={(e) => setRouteForm({ ...routeForm, origin: e.target.value })} placeholder={t('mk.originPlaceholder')} className="input-field" />
                <input value={routeForm.destination} onChange={(e) => setRouteForm({ ...routeForm, destination: e.target.value })} placeholder={t('mk.destinationPlaceholder')} className="input-field" />
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="t-label block mb-1">{t('mk.nameUrPlaceholder')}</label>
                  <input value={routeForm.origin_ur} onChange={(e) => setRouteForm({ ...routeForm, origin_ur: e.target.value })} placeholder="" className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)' }} dir="rtl" />
                </div>
                <div>
                  <label className="t-label block mb-1">{t('mk.nameUrPlaceholder')}</label>
                  <input value={routeForm.destination_ur} onChange={(e) => setRouteForm({ ...routeForm, destination_ur: e.target.value })} placeholder="" className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)' }} dir="rtl" />
                </div>
              </div>
              <select value={routeForm.classification} onChange={(e) => setRouteForm({ ...routeForm, classification: e.target.value })} className="input-field">
                <option value="intercity">{t('mk.intercity')}</option>
                <option value="out_of_city">{t('mk.outOfCity')}</option>
              </select>
              <div>
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('mk.fareModeLabel')}</label>
                <div className="flex items-center gap-1.5 bg-dp-surface-container rounded-lg p-1 w-fit mb-1.5">
                  {(['fixed', 'flex'] as const).map((m) => (
                    <button key={m} type="button" onClick={() => setRouteForm({ ...routeForm, fare_mode: m })}
                      className={`px-3.5 py-1.5 rounded-md font-sans text-[11px] font-semibold cursor-pointer transition-all ${routeForm.fare_mode === m ? 'bg-white text-dp-secondary shadow-sm' : 'text-dp-on-surface-variant hover:text-dp-on-surface'}`}>
                      {m === 'fixed' ? t('mk.fareModeFixed') : t('mk.fareModeFlex')}
                    </button>
                  ))}
                </div>
                <p className="font-sans text-[11.5px] text-dp-on-surface-variant bg-dp-secondary-container/30 rounded-lg px-3 py-2">
                  {routeForm.fare_mode === 'fixed' ? t('mk.fareModeFixedHint') : t('mk.fareModeFlexHint')}
                </p>
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('mk.totalFareLabel')}</label>
                  <input type="number" value={routeForm.total_fare_pkr || ''} onChange={(e) => setRouteForm({ ...routeForm, total_fare_pkr: +e.target.value })} className="input-field" placeholder="0" />
                  {selected && routeForm.total_fare_pkr > 0 && (
                    <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1">{t('mk.impliesPerSeat')} <span className="ltr-num font-semibold">{fmt(Math.round(routeForm.total_fare_pkr / Math.max(1, selected.total_seats)))}</span> ({selected.total_seats} {t('mk.seatsLabel')})</p>
                  )}
                </div>
                <div><label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('mk.departureTimeLabel')}</label><input type="time" value={routeForm.departure_time} onChange={(e) => setRouteForm({ ...routeForm, departure_time: e.target.value })} className="input-field" /></div>
              </div>
              <div>
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1.5">{t('mk.daysOfWeekLabel')}</label>
                <div className="flex flex-wrap gap-1.5">
                  {DAY_KEYS.map((k, i) => (
                    <button key={i} type="button" onClick={() => toggleDay(i)} className={`px-2.5 py-1.5 rounded-lg text-[11px] font-sans font-semibold cursor-pointer transition-all ${routeForm.days_of_week.includes(i) ? 'bg-dp-secondary text-white' : 'bg-dp-surface-container text-dp-on-surface-variant'}`}>
                      {t(k)}
                    </button>
                  ))}
                </div>
              </div>
              <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={routeForm.is_active} onChange={(e) => setRouteForm({ ...routeForm, is_active: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('mk.routeActiveLabel')}</span></label>

              <div className="pt-2 border-t border-dp-outline-variant/60">
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('cm.mapPinsLabel')}</label>
                <p className="font-sans text-[11.5px] text-dp-on-surface-variant mb-2">{t('cm.mapPinsHint')}</p>
                <LeafletPinPicker
                  originLat={routeForm.origin_lat} originLng={routeForm.origin_lng}
                  destinationLat={routeForm.destination_lat} destinationLng={routeForm.destination_lng}
                  onChange={(pins) => setRouteForm({ ...routeForm, origin_lat: pins.originLat, origin_lng: pins.originLng, destination_lat: pins.destinationLat, destination_lng: pins.destinationLng })}
                />
              </div>

              <button onClick={saveRoute} disabled={saving} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all disabled:opacity-50">{saving ? t('action.saving') : t('g.saveChanges')}</button>
            </div>
          </div>
        </div>
      )}

      {showAddaForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowAddaForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-lg max-h-[92vh] overflow-y-auto" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{editingAdda ? t('af.editAddaBtn') : t('af.newAddaBtn')}</h2>
              <button onClick={() => setShowAddaForm(false)} className="cursor-pointer"><X size={20} /></button>
            </div>
            <div className="space-y-3">
              <div className="grid grid-cols-2 gap-3">
                <input value={addaForm.name} onChange={(e) => setAddaForm({ ...addaForm, name: e.target.value })} placeholder={t('af.addaNamePlaceholder')} className="input-field" />
                <div>
                  <label className="t-label block mb-1">{t('mk.nameUrPlaceholder')}</label>
                  <input value={addaForm.name_ur} onChange={(e) => setAddaForm({ ...addaForm, name_ur: e.target.value })} placeholder="" className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)' }} dir="rtl" />
                </div>
              </div>
              <select value={addaForm.pair_adda_id ?? ''} onChange={(e) => setAddaForm({ ...addaForm, pair_adda_id: e.target.value || null })} className="input-field">
                <option value="">{t('af.noPairOption')}</option>
                {addas.filter((a) => a.id !== editingAdda?.id).map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
              <div className="grid grid-cols-2 gap-3">
                <select value={addaForm.classification} onChange={(e) => setAddaForm({ ...addaForm, classification: e.target.value })} className="input-field">
                  <option value="intercity">{t('mk.intercity')}</option>
                  <option value="out_of_city">{t('mk.outOfCity')}</option>
                </select>
                <div><label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('af.turnMinutesLabel')}</label><input type="number" value={addaForm.turn_minutes || ''} onChange={(e) => setAddaForm({ ...addaForm, turn_minutes: +e.target.value })} className="input-field" placeholder="30" /></div>
              </div>
              <div className="pt-2 border-t border-dp-outline-variant/60">
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('af.systemFareLabel')}</label>
                <p className="font-sans text-[11.5px] text-dp-on-surface-variant mb-1.5">{t('af.systemFareHint')}</p>
                <input type="number" value={addaForm.fixed_fare_per_seat_pkr || ''} onChange={(e) => setAddaForm({ ...addaForm, fixed_fare_per_seat_pkr: +e.target.value })} className="input-field" placeholder="0" />
              </div>
              <div className="pt-2 border-t border-dp-outline-variant/60">
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('af.operatingHoursLabel')}</label>
                <div className="grid grid-cols-2 gap-3">
                  <input type="time" value={addaForm.operating_start_time} onChange={(e) => setAddaForm({ ...addaForm, operating_start_time: e.target.value })} className="input-field" />
                  <input type="time" value={addaForm.operating_end_time} onChange={(e) => setAddaForm({ ...addaForm, operating_end_time: e.target.value })} className="input-field" />
                </div>
              </div>
              <div className="pt-2 border-t border-dp-outline-variant/60">
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('cm.mapPinsLabel')}</label>
                <LeafletSinglePinPicker lat={addaForm.lat} lng={addaForm.lng} onChange={(pin) => setAddaForm({ ...addaForm, lat: pin?.lat ?? null, lng: pin?.lng ?? null })} />
              </div>
              <button onClick={saveAdda} disabled={saving} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all disabled:opacity-50">{saving ? t('action.saving') : t('g.saveChanges')}</button>
            </div>
          </div>
        </div>
      )}

      <ConfirmDialog
        open={!!confirmToggle}
        title={confirmToggle?.is_active ? t('mk.confirmBlockVehicleTitle') : t('mk.confirmUnblockVehicleTitle')}
        message={(confirmToggle?.is_active ? t('mk.confirmBlockVehicle') : t('mk.confirmUnblockVehicle')).replace('{vehicle}', confirmToggle?.vehicle_number || confirmToggle?.vehicle_type || '')}
        confirmLabel={toggling ? t('action.loading') : (confirmToggle?.is_active ? t('mk.blockVehicleBtn') : t('mk.unblockVehicleBtn'))}
        onConfirm={runToggleVehicleActive}
        onCancel={() => setConfirmToggle(null)}
      />

      <ConfirmDialog
        open={!!confirmArchive}
        title={t('mk.confirmArchiveVehicleTitle')}
        message={t('mk.confirmDeleteVehicle').replace('{vehicle}', confirmArchive?.vehicle_number || confirmArchive?.vehicle_type || '')}
        confirmLabel={archiving ? t('action.loading') : t('mk.deleteVehicleBtn')}
        onConfirm={archiveVehicle}
        onCancel={() => setConfirmArchive(null)}
      />
    </div>
  )
}
