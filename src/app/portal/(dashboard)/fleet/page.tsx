'use client'

// 860: Fleet Dashboard tab — the redesign's main landing page. Used to be
// everything (P&L, expenses, counters, staff, invites) stacked on one
// long page at my-vehicle/fleet/page.tsx; that content is now split
// across the 5 FleetBottomNav tabs, and this page keeps only what
// belongs on a "what's happening right now" overview: fleet creation
// (unchanged, 853), the per-vehicle schedule cards, a condensed P&L
// summary, the fleet map, and quick links to the occasional-use owner
// tools (Staff, Counters, Invite a driver, Fare Requests) — mirroring
// how ShopBottomNav keeps staff/purchase off its own tab bar.
//
// 867: real reference shared live (EasyBus "Schedule" page) — a date
// picker to view any day, status filter chips, and per-row Edit/Close/
// Relaunch actions. Edit and Close already existed as real RPCs
// (update_vehicle_route_schedule/close_vehicle_route, driver-side only
// until now); Relaunch (reopen_vehicle_route) was genuinely missing —
// once a route was closed there was no way back except re-creating it
// from scratch.

import { useEffect, useState } from 'react'
import dynamic from 'next/dynamic'
import Link from 'next/link'
import { Users2, Map as MapIcon, UserPlus, Building2, UserCog, Receipt, ChevronRight, Bus, List, Ticket, Plus, Pencil, Trash2, RotateCcw, IdCard, ShieldAlert, Clock, CheckCircle2, AlertTriangle, Navigation, Construction, Settings, History, Phone, Bell } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetStat, FleetNoAccess } from '@/components/portal/FleetPanel'
import { RouteLabel } from '@/components/transport/RouteLabel'
import type { MapPin } from '@/components/shared/LeafletMap'
import { formatMinutesDuration, formatUrduTime12 } from '@/lib/urduFormat'
import { ROUTE_RUN_STATE_STYLE, isRouteOnRoad } from '@/lib/mobility/routeRunState'
import { today as pktToday } from '@/lib/dateRangePresets'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

interface ScheduleCard {
  vehicle_id: string; owner_name: string; vehicle_type: string; vehicle_number: string | null
  route_id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; service_code: string | null
  is_active: boolean; departure_time: string | null; return_departure_time: string | null; return_wait_minutes: number | null
  is_two_way: boolean; days_of_week: number[]; return_days_of_week: number[] | null; runs_today: boolean; state: string
  current_driver_name: string; current_driver_phone: string | null; covered_by_substitute: boolean
  delay_minutes: number | null; delay_note: string | null; delay_auto_detected: boolean; total_seats: number | null
  not_run_reason: string | null; not_run_reason_ur: string | null
  // 941: today's driver-readiness signal (checked in at their home
  // terminal yet?) — the real gap: this "Today's Schedule" card's own
  // state only ever changes once a run has already started, so there
  // was no visibility at all into the window that matters most, before
  // departure.
  driver_home_terminal_city: string | null; driver_home_terminal_name: string | null
  driver_checked_in: boolean; driver_check_in_at: string | null
  // 944: real live distance before a run starts — route_live_locations
  // was never actually tied to an active run, only gated by the
  // driver's own app trigger (which only turned sharing on after
  // run_started_at). Now shared in a window before departure too, so
  // this is a real GPS distance to the route's own origin point, not a
  // fabricated number.
  driver_live_distance_km: number | null; driver_live_updated_at: string | null
}
interface DepartureStats { bookings_today_count: number; runs_scheduled: number; runs_departed: number }
interface FleetVehicleSummary {
  vehicle_id: string; owner_name: string; vehicle_type: string; vehicle_number: string | null
  today_profit_pkr: number; month_profit_pkr: number; wallet_balance_pkr: number
}
interface LivePin { owner_name: string; vehicle_type: string; context: string; lat: number; lng: number }
interface DocAlert { vehicle_id: string; owner_name: string; vehicle_number: string | null; document_type: string; expiry_date: string; days_remaining: number; status: 'expired' | 'expiring_soon' }

function fmt(n: number) {
  return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 })
}
// B15, Dec 29 fix order: this always rendered a bare English AM/PM
// suffix regardless of locale -- the house rule for a raw "HH:MM" time
// (dates themselves stay English, per Rizwan's own standing call, but
// times get the Urdu day-period formatting formatUrduTime12 already
// provides elsewhere) was never applied here.
// Dec 29 live finding: this dashboard's schedule/summary cards passed
// raw English s.origin/s.destination straight into RouteLabel
// regardless of locale, even though fleet_vehicle_schedule (1318)
// already returns origin_ur/destination_ur. Same nm(en, ur) pattern
// FloatingBookingsHub.tsx already uses for the same data shape.
function nm(en: string | null | undefined, ur: string | null | undefined, isUrdu: boolean) { return (isUrdu && ur ? ur : en) ?? '' }

// "Bus"/"Coaster" are the only two vehicle_type values that go through
// the committee's category system (1310) rather than driver-entered
// free text -- vehicleDisplayName's own localizedType param needs a
// real vehicle_categories.name_ur join this dashboard's RPCs don't
// carry, but these two exact strings already have a stable Urdu
// rendering elsewhere in the app (vp.rentalTier.bus/coaster) -- reused
// here rather than adding a near-duplicate key.
function vehicleTypeDisplay(vehicleType: string, t: (key: string) => string, isUrdu: boolean): string {
  if (!isUrdu) return vehicleType
  if (vehicleType === 'Bus') return t('vp.rentalTier.bus')
  if (vehicleType === 'Coaster') return t('vp.rentalTier.coaster')
  return vehicleType
}

function fmtTime(time: string | null, isUrdu: boolean) {
  if (!time) return null
  if (isUrdu) return formatUrduTime12(time)
  const [h, m] = time.split(':')
  const hour = Number(h); const ampm = hour >= 12 ? 'PM' : 'AM'; const h12 = hour % 12 === 0 ? 12 : hour % 12
  return `${h12}:${m} ${ampm}`
}
function today() { return pktToday() }
// L20, Dec 27 fix order: this card's "wait X hours" readout assumed the
// return always departs the same calendar day as the outbound leg --
// true for most routes, but a long route can have return_days_of_week
// set to an entirely different day (e.g. the far-terminal departure the
// next day), where "wait 5 hours" between a 2 PM departure and a 3 PM
// return is nonsense. Finds the nearest day on/after travelDate that's
// in return_days_of_week (or null when the return really is same-day).
const WEEKDAY_EN_SHORT = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
function returnDayOffset(travelDate: string, daysOfWeek: number[], returnDaysOfWeek: number[] | null): number | null {
  if (!returnDaysOfWeek || returnDaysOfWeek.length === 0) return null
  const sortedOutbound = [...daysOfWeek].sort()
  const sortedReturn = [...returnDaysOfWeek].sort()
  if (JSON.stringify(sortedOutbound) === JSON.stringify(sortedReturn)) return null
  const startWeekday = new Date(`${travelDate}T00:00:00`).getUTCDay()
  for (let offset = 0; offset < 7; offset++) {
    if (returnDaysOfWeek.includes((startWeekday + offset) % 7)) return offset
  }
  return null
}
// 941: minutes from now until today's departure_time ("HH:MM:SS"),
// in Asia/Karachi (the site's one operating timezone, same as every
// other travel_date/departure_time comparison in this codebase) —
// negative once departure has passed.
function minutesUntilDeparture(departureTime: string | null): number | null {
  if (!departureTime) return null
  const nowKhi = new Date(new Date().toLocaleString('en-US', { timeZone: 'Asia/Karachi' }))
  const [h, m] = departureTime.split(':').map(Number)
  const dep = new Date(nowKhi); dep.setHours(h, m, 0, 0)
  return Math.round((dep.getTime() - nowKhi.getTime()) / 60000)
}
function minutesAgo(iso: string | null): number | null {
  if (!iso) return null
  return Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 60000))
}
// P29a, 2026-12-24: getHours() reads the device/server's own local time —
// a server-rendered request in UTC (or any browser outside Pakistan) said
// "صبح بخیر" at 1 PM Karachi time. Same Asia/Karachi reference every
// other time comparison in this file already uses (minutesUntilDeparture
// above).
function greetingKey(): string {
  // B15, Dec 29 fix order: "صبح بخیر، QA" at 1 AM -- h < 12 covered the
  // whole 0:00-11:59 span with no night bucket at all.
  const h = new Date(new Date().toLocaleString('en-US', { timeZone: 'Asia/Karachi' })).getHours()
  return h < 5 ? 'mv.goodNightGreeting' : h < 12 ? 'mv.goodMorningGreeting' : h < 17 ? 'mv.goodAfternoonGreeting' : h < 21 ? 'mv.goodEveningGreeting' : 'mv.goodNightGreeting'
}
function firstName(fullName: string): string { return fullName.split(' ')[0] }
// 2026-11-17: real complaint confirmed live — there was no way to tell
// from the schedule list whether a route returns on a different day
// without opening its edit form. days_of_week/return_days_of_week
// already existed on every ScheduleCard; this just surfaces them.
function formatDays(days: number[] | null | undefined, t: (k: string) => string): string {
  if (!days || days.length === 0) return ''
  if (days.length === 7) return t('mv.dailyLabel')
  return [...days].sort().map((d) => t(`mv.dayShort.${d}`)).join(' · ')
}

// 2.1, 2026-12-24: moved to src/lib/mobility/routeRunState.ts so
// departures/page.tsx and dispatch/page.tsx read the exact same table
// instead of each keeping (or in dispatch's case, drifting from) their
// own copy -- that drift is what let dispatch over-count trips that
// weren't really on the road.
const STATE_STYLE = ROUTE_RUN_STATE_STYLE

const FILTER_CHIPS: { key: string; label: string; states?: string[] }[] = [
  { key: 'all', label: 'mv.filterAll' },
  { key: 'scheduled', label: 'mv.filterScheduled', states: ['not_started', 'not_scheduled_today', 'ghost_delayed'] },
  { key: 'on_the_way', label: 'mv.filterOnTheWay', states: ['outbound_in_progress', 'waiting_at_destination', 'return_in_progress'] },
  { key: 'completed', label: 'mv.filterCompleted', states: ['completed_today'] },
  { key: 'closed', label: 'mv.filterClosed', states: ['closed'] },
]

export default function FleetDashboardPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [fleetName, setFleetName] = useState('')
  const [isOwner, setIsOwner] = useState(false)
  const [role, setRole] = useState<string | null>(null)
  // G4, Dec 27 fix order: tracked so the gross-collections stat below
  // can tell "still loading" apart from "this role will never get
  // fleet_collection_channels" (fleet_manager has no cash permission,
  // so that RPC is deliberately skipped, not slow).
  const [canEditCash, setCanEditCash] = useState(false)
  // Real leak found live, 2026-11-30: this dashboard (schedule board, live
  // map, and the quick-link cards below) was built for bus/route fleets
  // and shown unconditionally — a machinery-only fleet saw a route
  // schedule widget and links to Bus Management/Chalan/Fare Requests with
  // nothing real behind any of them. A fleet with no vehicles yet at all
  // still sees everything, since it hasn't committed to either kind.
  const [hasRouteVehicles, setHasRouteVehicles] = useState(true)
  const [hasEquipmentVehicles, setHasEquipmentVehicles] = useState(true)
  const [newFleetName, setNewFleetName] = useState('')
  const [creating, setCreating] = useState(false)
  const [schedule, setSchedule] = useState<ScheduleCard[]>([])
  const [pl, setPl] = useState<{ vehicles: FleetVehicleSummary[]; fleet_today_profit_pkr: number; fleet_month_profit_pkr: number } | null>(null)
  const [livePins, setLivePins] = useState<LivePin[]>([])
  // Section 4, item 4.6 (Dec 28 design pass): with no vehicle currently
  // live-sharing, LeafletMap's own fallback centers the whole map on
  // Pakistan's geographic centroid -- which, at that zoom, reads on
  // screen as "centered on Kandahar/Quetta" since that's the empty
  // southwest corner of the frame. Center on this fleet's own
  // terminals instead whenever we have real coordinates for them.
  const [fleetCenter, setFleetCenter] = useState<[number, number] | null>(null)
  const [view, setView] = useState<'list' | 'map'>('list')
  const [stats, setStats] = useState<DepartureStats | null>(null)
  const [docAlerts, setDocAlerts] = useState<DocAlert[]>([])
  const [pendingClaimsCount, setPendingClaimsCount] = useState(0)
  const [cashNotDepositedCount, setCashNotDepositedCount] = useState(0)
  const [channels, setChannels] = useState<{ online_pkr: number; terminal_pkr: number; driver_pkr: number; total_pkr: number } | null>(null)
  const [seatsBookedByRoute, setSeatsBookedByRoute] = useState<Record<string, number>>({})
  const [photoByVehicle, setPhotoByVehicle] = useState<Record<string, string | null>>({})
  const [scheduleDate, setScheduleDate] = useState(today())
  const [filter, setFilter] = useState('all')
  const [editingRouteId, setEditingRouteId] = useState<string | null>(null)
  const [editDepartureTime, setEditDepartureTime] = useState('')
  const [editReturnTime, setEditReturnTime] = useState('')
  const [editIsTwoWay, setEditIsTwoWay] = useState(false)
  const [editReturnWaitMinutes, setEditReturnWaitMinutes] = useState(300)
  const [editDays, setEditDays] = useState<number[]>([])
  const [editReturnOnDifferentDays, setEditReturnOnDifferentDays] = useState(false)
  const [editReturnDays, setEditReturnDays] = useState<number[]>([])
  const [savingEdit, setSavingEdit] = useState(false)
  const [busyRouteId, setBusyRouteId] = useState<string | null>(null)
  const [delayRouteId, setDelayRouteId] = useState<string | null>(null)
  const [delayMinutesInput, setDelayMinutesInput] = useState('')
  const [delayNoteInput, setDelayNoteInput] = useState('')
  const [savingDelay, setSavingDelay] = useState(false)
  const [notRunRouteId, setNotRunRouteId] = useState<string | null>(null)
  const [notRunReasonInput, setNotRunReasonInput] = useState('')
  const [savingNotRun, setSavingNotRun] = useState(false)

  const loadSchedule = async (fid: string, date: string) => {
    const { data: sched } = await supabase.rpc('fleet_vehicle_schedule', { p_fleet_id: fid, p_date: date })
    const sc = (sched ?? []) as ScheduleCard[]
    setSchedule(sc)
    const uniqueVehicleIds = Array.from(new Set(sc.map((s) => s.vehicle_id)))
    Promise.all(uniqueVehicleIds.map((id) => supabase.rpc('driver_photo_for_vehicle', { p_vehicle_id: id }).then(({ data }) => [id, data as string | null] as const)))
      .then((pairs) => setPhotoByVehicle(Object.fromEntries(pairs)))
  }

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; name: string; is_owner: boolean; role?: string | null; can_edit_cash?: boolean } | null
    setFleetId(f?.fleet_id ?? null)
    setFleetName(f?.name ?? '')
    setIsOwner(f?.is_owner ?? false)
    setRole(f?.role ?? null)
    setCanEditCash(f?.can_edit_cash ?? false)
    // 1.1, 2026-12-24: terminal staff could still open this owner
    // overview by link and see the full dashboard (schedule, stats,
    // doc alerts, map) with just the profit tiles and ops buttons
    // hidden -- it also links on to staff, counters, drivers and fare
    // requests. Skip the data entirely for this role, same pattern
    // Expenses/Staff/Reports/Payment-approvals already use.
    if (f && f.role !== 'terminal_staff') {
      // 3.7, Dec 24 review: fleet_pending_payment_claims/fleet_counter_
      // cash_positions/fleet_vehicle_cash_positions are owner/accountant
      // gated server-side -- skip them entirely for fleet_manager etc.,
      // same discipline as the cash/payment-approvals pages.
      const isFullView = f.is_owner || f.role === 'accountant'
      const skip = Promise.resolve({ data: null, error: null })
      const [{ data: plData }, { data: statsData }, { data: docData }, { data: channelData }, { data: pinsData }, , { data: claimsData }, { data: counterCashData }, { data: vehicleCashData }, { data: countersData }] = await Promise.all([
        supabase.rpc('fleet_dashboard_summary'),
        supabase.rpc('fleet_departure_stats', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_document_alerts', { p_fleet_id: f.fleet_id }),
        // M6, Dec 27 fix order: fleet_collection_channels is now gated
        // server-side to staff with the fleet's 'cash' permission -- a
        // fleet_manager without it used to see this fine; now the RPC
        // itself rejects them, so skip the call here too instead of
        // letting it 400 the whole dashboard load. can_edit_cash is the
        // exact same owner-or-cash-permission check the RPC itself uses.
        f.can_edit_cash ? supabase.rpc('fleet_collection_channels', { p_fleet_id: f.fleet_id }) : skip,
        supabase.rpc('fleet_vehicle_locations', { p_fleet_id: f.fleet_id }),
        loadSchedule(f.fleet_id, scheduleDate),
        isFullView ? supabase.rpc('fleet_pending_payment_claims', { p_fleet_id: f.fleet_id }) : skip,
        isFullView ? supabase.rpc('fleet_counter_cash_positions', { p_fleet_id: f.fleet_id }) : skip,
        isFullView ? supabase.rpc('fleet_vehicle_cash_positions', { p_fleet_id: f.fleet_id }) : skip,
        supabase.rpc('my_fleet_counters', { p_fleet_id: f.fleet_id }),
      ])
      setPl(plData as typeof pl)
      setStats(statsData as DepartureStats)
      setDocAlerts((docData ?? []) as DocAlert[])
      setChannels(channelData as typeof channels)
      setLivePins((pinsData ?? []) as LivePin[])
      setPendingClaimsCount(((claimsData ?? []) as unknown[]).length)
      const counterCoords = ((countersData ?? []) as { lat: number | null; lng: number | null }[]).filter((c) => c.lat != null && c.lng != null) as { lat: number; lng: number }[]
      setFleetCenter(counterCoords.length > 0
        ? [counterCoords.reduce((s, c) => s + c.lat, 0) / counterCoords.length, counterCoords.reduce((s, c) => s + c.lng, 0) / counterCoords.length]
        : null)
      const counterCashRows = (counterCashData ?? []) as { cash_in_hand_pkr: number }[]
      const vehicleCashRows = (vehicleCashData ?? []) as { cash_in_hand_pkr: number }[]
      setCashNotDepositedCount(
        counterCashRows.filter((c) => Number(c.cash_in_hand_pkr) > 0).length +
        vehicleCashRows.filter((v) => Number(v.cash_in_hand_pkr) > 0).length
      )
      const { data: vehRows } = await supabase.from('vehicles').select('offers_machinery, offers_tractor, offers_loader').eq('fleet_id', f.fleet_id)
      const rows = (vehRows ?? []) as { offers_machinery: boolean; offers_tractor: boolean; offers_loader: boolean }[]
      const isEquipment = (r: typeof rows[number]) => r.offers_machinery || r.offers_tractor || r.offers_loader
      setHasRouteVehicles(rows.length === 0 || rows.some((r) => !isEquipment(r)))
      setHasEquipmentVehicles(rows.length === 0 || rows.some(isEquipment))
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  useEffect(() => {
    if (!fleetId || loading) return
    loadSchedule(fleetId, scheduleDate)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [scheduleDate])

  // 2026-11-17: real complaint — "% full" was left off Vehicles
  // Requiring Attention with no real reason; route_departure_chalan
  // (891/899) already computes exactly this (total_confirmed_count),
  // just never called from here. Only ever called for the handful of
  // routes actually in trouble, not the whole fleet, so it's cheap.
  useEffect(() => {
    const troubled = schedule.filter((s) => s.is_active && (s.delay_minutes != null || s.state === 'waiting_at_destination'))
    if (troubled.length === 0) return
    Promise.all(troubled.map((s) =>
      supabase.rpc('route_departure_chalan', { p_route_id: s.route_id, p_travel_date: scheduleDate })
        .then(({ data }) => [s.route_id, (data as { total_confirmed_count?: number } | null)?.total_confirmed_count ?? 0] as const)
    )).then((pairs) => setSeatsBookedByRoute(Object.fromEntries(pairs)))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [schedule, scheduleDate])

  const createFleet = async () => {
    if (!newFleetName.trim()) { toast.error(t('mv.fleetNameRequiredError')); return }
    setCreating(true)
    const { error } = await supabase.rpc('create_my_fleet', { p_name: newFleetName })
    setCreating(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.fleetCreatedToast'))
    setNewFleetName('')
    load()
  }

  const switchToMap = async () => {
    setView('map')
    if (!fleetId) return
    const { data, error } = await supabase.rpc('fleet_vehicle_locations', { p_fleet_id: fleetId })
    if (error) { toast.error(friendlyError(error)); return }
    setLivePins((data ?? []) as LivePin[])
  }

  const openEdit = (s: ScheduleCard) => {
    setEditingRouteId(s.route_id)
    setEditDepartureTime(s.departure_time ?? '')
    setEditReturnTime(s.return_departure_time ?? '')
    setEditIsTwoWay(s.is_two_way)
    setEditReturnWaitMinutes(s.return_wait_minutes ?? 300)
    setEditDays(s.days_of_week ?? [])
    setEditReturnOnDifferentDays(!!s.return_days_of_week?.length)
    setEditReturnDays(s.return_days_of_week ?? s.days_of_week ?? [])
  }
  const toggleEditDay = (d: number) => setEditDays((prev) => prev.includes(d) ? prev.filter((x) => x !== d) : [...prev, d].sort())
  const toggleEditReturnDay = (d: number) => setEditReturnDays((prev) => prev.includes(d) ? prev.filter((x) => x !== d) : [...prev, d].sort())

  const saveEdit = async (s: ScheduleCard) => {
    if (editDays.length === 0) { toast.error(t('mv.pickAtLeastOneDayError')); return }
    if (editIsTwoWay && editReturnOnDifferentDays && editReturnDays.length === 0) { toast.error(t('mv.pickAtLeastOneReturnDayError')); return }
    setSavingEdit(true)
    const { error } = await supabase.rpc('update_vehicle_route_schedule', {
      p_route_id: s.route_id, p_departure_time: editDepartureTime || null, p_days_of_week: editDays,
      p_return_departure_time: editIsTwoWay ? (editReturnTime || null) : null, p_is_two_way: editIsTwoWay, p_return_wait_minutes: editIsTwoWay ? editReturnWaitMinutes : null,
      p_return_days_of_week: editIsTwoWay && editReturnOnDifferentDays ? editReturnDays : null,
    })
    setSavingEdit(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.scheduleUpdatedToast'))
    setEditingRouteId(null)
    if (fleetId) loadSchedule(fleetId, scheduleDate)
  }

  const closeRoute = async (s: ScheduleCard) => {
    if (!confirm(t('mp.confirmCloseRouteHint'))) return
    setBusyRouteId(s.route_id)
    const { error } = await supabase.rpc('close_vehicle_route', { p_route_id: s.route_id, p_reason: t('mv.staffCancelledReason') })
    setBusyRouteId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mp.routeClosedToast'))
    if (fleetId) loadSchedule(fleetId, scheduleDate)
  }

  const relaunchRoute = async (s: ScheduleCard) => {
    setBusyRouteId(s.route_id)
    const { error } = await supabase.rpc('reopen_vehicle_route', { p_route_id: s.route_id })
    setBusyRouteId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.routeRelaunchedToast'))
    if (fleetId) loadSchedule(fleetId, scheduleDate)
  }

  // 2026-11-17: real gap confirmed by deep audit — no "delayed"
  // concept existed at all, and no way for a booking officer (not
  // just the driver) to set it. This is the officer-facing surface
  // that answers "where does the booking officer change this."
  const openDelay = (s: ScheduleCard) => {
    setDelayRouteId(s.route_id)
    setDelayMinutesInput(s.delay_minutes != null ? String(s.delay_minutes) : '')
    setDelayNoteInput(s.delay_note ?? '')
  }
  const saveDelay = async (s: ScheduleCard) => {
    setSavingDelay(true)
    const direction = s.state === 'return_in_progress' ? 'return' : 'outbound'
    const { error } = await supabase.rpc('set_route_day_delay', {
      p_route_id: s.route_id, p_travel_date: scheduleDate, p_direction: direction,
      p_delay_minutes: delayMinutesInput ? Number(delayMinutesInput) : null, p_note: delayNoteInput || null,
    })
    setSavingDelay(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.delayUpdatedToast'))
    setDelayRouteId(null)
    if (fleetId) loadSchedule(fleetId, scheduleDate)
  }
  const clearDelay = async (s: ScheduleCard) => {
    setSavingDelay(true)
    const direction = s.state === 'return_in_progress' ? 'return' : 'outbound'
    const { error } = await supabase.rpc('set_route_day_delay', { p_route_id: s.route_id, p_travel_date: scheduleDate, p_direction: direction, p_delay_minutes: null })
    setSavingDelay(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.delayClearedToast'))
    if (fleetId) loadSchedule(fleetId, scheduleDate)
  }

  // 2.5, Dec 24 review: lets a fleet manager/owner report "this one
  // isn't coming" immediately, instead of waiting for
  // run_ghost_departure_sweep's 6h stale ceiling to promote it on its
  // own -- same permission gate as the delay editor above.
  const openNotRun = (s: ScheduleCard) => { setNotRunRouteId(s.route_id); setNotRunReasonInput('') }
  const saveNotRun = async (s: ScheduleCard) => {
    if (!notRunReasonInput.trim()) { toast.error(t('mv.markNotRunReasonRequiredHint')); return }
    setSavingNotRun(true)
    const { error } = await supabase.rpc('mark_route_not_run', { p_route_id: s.route_id, p_travel_date: scheduleDate, p_reason: notRunReasonInput.trim() })
    setSavingNotRun(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.notRunMarkedToast'))
    setNotRunRouteId(null)
    if (fleetId) loadSchedule(fleetId, scheduleDate)
  }
  const clearNotRun = async (s: ScheduleCard) => {
    setSavingNotRun(true)
    const { error } = await supabase.rpc('clear_route_not_run', { p_route_id: s.route_id, p_travel_date: scheduleDate })
    setSavingNotRun(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.notRunClearedToast'))
    if (fleetId) loadSchedule(fleetId, scheduleDate)
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>

  if (!fleetId) {
    return (
      <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4">
        <p className="font-sans text-[13px] text-[#64748b] mb-3">{t('mv.noFleetYetHint')}</p>
        <label className="block font-sans text-[11.5px] font-bold text-[#64748b] mb-1">{t('mv.fleetNameLabel')}</label>
        <input value={newFleetName} onChange={(e) => setNewFleetName(e.target.value)} placeholder={t('mv.fleetNamePlaceholder')}
          className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2.5" />
        <button onClick={createFleet} disabled={creating} className="w-full px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
          {creating ? t('action.loading') : t('mv.createFleetBtn')}
        </button>
      </div>
    )
  }

  {/* H10, overnight order Dec 28 (item 8): the default backHref
      (/portal/fleet) is this exact page -- which blocks terminal_staff
      right back here, so "back to the board" was a loop to the same
      screen. terminal_staff's real landing page is departures. */}
  if (role === 'terminal_staff') return <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.terminalStaffNoOverviewAccessHint')} backHref="/portal/fleet/departures" backLabel={t('mv.backToDeparturesBtn')} />

  const filterDef = FILTER_CHIPS.find((f) => f.key === filter)
  const filtered = filter === 'all' ? schedule
    : filter === 'closed' ? schedule.filter((s) => !s.is_active)
    : schedule.filter((s) => s.is_active && filterDef?.states?.includes(s.state))
  const delayedCount = schedule.filter((s) => s.is_active && s.delay_minutes != null).length

  const waitingVehicles = schedule.filter((s) => s.is_active && s.state === 'waiting_at_destination')
  const attentionVehicles = [
    ...schedule.filter((s) => s.is_active && s.delay_minutes != null),
    ...waitingVehicles.filter((s) => s.delay_minutes == null),
  ]
  // 2026-11-17: exact-match pass — the stat row was showing profit
  // tiles the mockup's dashboard never has in this row at all (that's
  // Reports' job there); its real 4 are active-buses-on-road,
  // bookings, gross collections, open issues. Every value here is
  // something already fetched, just recombined correctly.
  const onRoadCount = schedule.filter((s) => isRouteOnRoad(s.state)).length
  const totalFleetCount = schedule.length
  const openIssuesCount = docAlerts.length + attentionVehicles.length
  // 3.7, Dec 24 review: "One needs-attention count on owner/accountant
  // home (claims waiting, cash not deposited, late trips, trips with
  // no driver)." Deliberately separate from openIssuesCount above --
  // that one is doc/vehicle-condition, this one is today's money/ops.
  const noDriverTripsCount = schedule.filter((s) => s.is_active && s.runs_today && !s.current_driver_name).length
  const needsAttentionCount = pendingClaimsCount + cashNotDepositedCount + delayedCount + noDriverTripsCount
  const fmtShort = (n: number) => n >= 1000000 ? `₨${(n / 1000000).toFixed(2)}M` : `₨${fmt(n)}`
  // 2026-12-23: second fix-list item 2/3 — terminal staff and accountant
  // used to see this same owner overview (profit tiles, "Fleet P&L",
  // "post new route"/"add machine") with nothing hidden; fleet manager's
  // own spec explicitly excludes profit/payouts/bank details, so it isn't
  // just the two narrower roles that need this gate.
  const canSeeProfit = isOwner || role === 'accountant'
  const canManageFleetOps = isOwner || role === 'fleet_manager'

  return (
    <div className="flex flex-col gap-3">
      {/* 2026-11-17: design-first pass, matching the mockup's welcome
          header exactly (greeting + today's date + Reports/Create-
          schedule actions) instead of a bare "{fleetName}" title.
          Item 4.7, Dec 28: the "today's date" tagline under the
          greeting is dropped now -- see chalan/page.tsx's note; every
          other fleet page already goes straight into content. */}
      <div className="flex items-start justify-between gap-2 flex-wrap">
        <div>
          <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary flex items-center gap-2">
            {/* P29b, 2026-12-24: an ASCII comma printed even in Urdu mode,
                and the emoji had no way to be suppressed -- dropped
                entirely per the fix list's ask. */}
            {t(greetingKey())}{user?.full_name ? `${isUrdu ? '،' : ','} ${firstName(user.full_name)}` : ''}
          </h1>
        </div>
        <div className="flex items-center gap-1.5 shrink-0">
          {canSeeProfit && (
            <Link href="/portal/fleet/reports" className="flex items-center gap-1 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] bg-white font-sans text-[11px] font-bold text-[#334155]">
              <Bus size={12} /> {t('mv.fleetPLHeading')}
            </Link>
          )}
          {canManageFleetOps && hasRouteVehicles && (
            <Link href="/portal/my-vehicle/routes" className="flex items-center gap-1 px-2.5 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold">
              <Plus size={12} /> {t('mv.postRouteBtn')}
            </Link>
          )}
          {canManageFleetOps && hasEquipmentVehicles && (
            <Link href="/portal/fleet/machinery" className="flex items-center gap-1 px-2.5 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold">
              <Plus size={12} /> {t('mv.addMachineBtn')}
            </Link>
          )}
          {/* Item 4.7, Dec 28: this page's own green top bar (MobilityHeader)
              now drops out at lg+ (fleet/layout.tsx) since it had nothing in
              it but this same bell -- carried into this page's own header
              row instead, same pattern departures/bookings/cash/payment-
              approvals already use. */}
          <Link href="/portal/marketplace/notifications" aria-label={t('g.notifications')} className="hidden lg:flex shrink-0 w-9 h-9 rounded-full bg-[#166534] text-white items-center justify-center">
            <Bell size={15} />
          </Link>
        </div>
      </div>

      {/* 2026-11-17: exact-match pass — the mockup's real 4 dashboard
          stats are active-buses-on-road, today's bookings, today's
          gross collections, open operational issues; profit never
          appears in this row at all (that's Reports' job). Kept the
          already-built FleetStat shell (icon chip, uppercase label,
          big value, muted footnote), just the right 4 metrics now. */}
      {stats && (
        <div className="grid grid-cols-2 md:grid-cols-4 gap-2">
          {/* Round 6 live check, item 5 (dead taps): every stat card
              here opened nothing -- each now links to the real section
              on this same page (or the dedicated page) it summarizes. */}
          <FleetStat href={hasRouteVehicles ? '#fleet-schedule-list' : undefined} label={t('mv.statActiveBusesLabel')} icon={<Bus size={12} />}
            value={<>{onRoadCount}<span className="text-[13px] font-semibold text-[#94a3b8]">/{totalFleetCount} {t('mv.fleetSuffix')}</span></>}
            foot={delayedCount > 0 ? t('mv.delayedCountFoot').replace('{n}', String(delayedCount)) : t('mv.allOnTimeFoot')} />
          <FleetStat href="/portal/fleet/bookings" label={t('mv.statBookingsTodayLabel')} icon={<Ticket size={12} />} value={stats.bookings_today_count} />
          {/* G4, Dec 27 fix order: this showed "…" forever for a role
              without cash permission (fleet_collection_channels is
              deliberately never called for them, M6) -- indistinguishable
              from "still loading". ₨0 once that's known instead. */}
          <FleetStat href="/portal/fleet/cash" label={t('mv.statGrossCollectionsLabel')} icon="₨" value={channels ? fmtShort(channels.total_pkr) : (canEditCash ? '…' : '₨0')}
            foot={channels && channels.total_pkr > 0 ? `${t('mv.channelOnlineLabel')} ${fmtShort(channels.online_pkr)} · ${t('mv.channelTerminalLabel')} ${fmtShort(channels.terminal_pkr)} · ${t('mv.channelDriverLabel')} ${fmtShort(channels.driver_pkr)}` : undefined} />
          <FleetStat href={docAlerts.length > 0 ? '#action-centre' : (attentionVehicles.length > 0 ? '#watchlist' : undefined)} label={t('mv.statOpenIssuesLabel')} icon={<ShieldAlert size={12} />} value={String(openIssuesCount)}
            valueClassName={openIssuesCount > 0 ? 'text-[#b91c1c]' : 'text-[#166534]'}
            foot={openIssuesCount > 0 ? t('mv.needAttentionFoot').replace('{n}', String(attentionVehicles.length)) : undefined} />
        </div>
      )}

      {/* 3.7, Dec 24 review: one combined number for the owner/
          accountant specifically -- claims waiting, cash not deposited,
          late trips, trips with no driver. Separate from Open Issues
          above (doc/vehicle-condition), owner/accountant only since the
          underlying RPCs are gated that way server-side. */}
      {stats && (isOwner || role === 'accountant') && (
        <div className="grid grid-cols-1">
          <FleetStat href="/portal/fleet/reports" label={t('mv.statNeedsAttentionLabel')} icon={<ShieldAlert size={12} />} value={String(needsAttentionCount)}
            valueClassName={needsAttentionCount > 0 ? 'text-[#b91c1c]' : 'text-[#166534]'}
            foot={needsAttentionCount > 0 ? [
              pendingClaimsCount > 0 ? t('mv.naClaimsWaitingFoot').replace('{n}', String(pendingClaimsCount)) : null,
              cashNotDepositedCount > 0 ? t('mv.naCashNotDepositedFoot').replace('{n}', String(cashNotDepositedCount)) : null,
              delayedCount > 0 ? t('mv.naLateTripsFoot').replace('{n}', String(delayedCount)) : null,
              noDriverTripsCount > 0 ? t('mv.naNoDriverFoot').replace('{n}', String(noDriverTripsCount)) : null,
            ].filter(Boolean).join(' · ') : undefined} />
        </div>
      )}

      {/* Profit kept, just demoted from the primary 4-stat row to its
          own secondary line — still real data (fleet_dashboard_
          summary, unchanged), just not where the mockup puts it. */}
      {canSeeProfit && pl && pl.vehicles.length > 0 && (
        <div className="grid grid-cols-2 gap-2">
          {/* Round 6 live check, item 2 (money): FleetStat's own default
              valueClassName is the green token -- a negative profit
              figure (confirmed live: "اس ماہ کا منافع ₨-10,690") rendered
              in the same green as a positive one unless overridden here. */}
          <FleetStat href="/portal/fleet/reports" label={t('mv.todayProfitLabel')} icon="₨" value={`₨${fmt(pl.fleet_today_profit_pkr)}`} valueClassName={pl.fleet_today_profit_pkr >= 0 ? 'text-[#166534]' : 'text-[#b91c1c]'} />
          <FleetStat href="/portal/fleet/reports" label={t('mv.monthProfitLabel')} icon="₨" value={`₨${fmt(pl.fleet_month_profit_pkr)}`} valueClassName={pl.fleet_month_profit_pkr >= 0 ? 'text-[#166534]' : 'text-[#b91c1c]'} />
        </div>
      )}

      {/* 2026-11-17: design-first pass, full set of mockup panels this
          time, in the mockup's own order — Live fleet overview,
          Vehicles requiring attention, Collection channels, Schedule
          board, Action centre. Every number here is real (livePins,
          900's delay_minutes, 902's new fleet-wide channel split,
          schedule/docAlerts already fetched) — nothing invented. */}
      <FleetPanel>
        <FleetPanelHead icon={<MapIcon size={14} />} title={t('mv.liveFleetOverviewHeading')} description={t('mv.panelDesc.liveOverview')}
          action={<Link href="/portal/fleet/live-map" className="shrink-0 px-2.5 py-1 rounded-lg bg-[#F0FDF4] text-[#166534] font-sans text-[10.5px] font-bold">{t('mv.openLiveMapBtn')} ↗</Link>} />
        <FleetPanelBody className="p-2">
          {livePins.length === 0 && <p className="font-sans text-[11.5px] text-[#94a3b8] text-center pb-1.5">{t('mv.noLiveVehiclesHint')}</p>}
          <LeafletMap pins={livePins.map((p): MapPin => ({ lat: p.lat, lng: p.lng, label: `${p.owner_name} · ${p.context}`, color: '#166534', emoji: '🚐', isVehicle: true }))} height={200} className="rounded-xl" center={fleetCenter ?? undefined} zoom={10} />
        </FleetPanelBody>
      </FleetPanel>

      {attentionVehicles.length > 0 && (
        <FleetPanel tone="danger" id="watchlist">
          <FleetPanelHead tone="danger" icon={<ShieldAlert size={14} />} title={t('mv.vehiclesRequiringAttentionHeading')} description={t('mv.panelDesc.attentionWatchlist')}
            action={<span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[10px] font-bold ltr-num">{attentionVehicles.length}</span>} />
          {/* 2026-11-17: was a flat single-line row; the mockup's
              bus-row is icon box + two-line info column + a meta
              column with a status badge AND "% full" underneath it.
              Seat occupancy now real too (route_departure_chalan,
              fetched just for this handful of routes above). */}
          <div className="divide-y divide-[#f1f5f9]">
            {attentionVehicles.map((s) => {
              const booked = seatsBookedByRoute[s.route_id]
              const pctFull = booked != null && s.total_seats ? Math.round((booked / s.total_seats) * 100) : null
              return (
                // Round 6 live check, item 5 (dead taps): this row opened
                // nothing at all -- links to the vehicle's own detail
                // page (same one FleetStat's vehicle rows elsewhere use).
                <Link key={s.route_id} href={`/portal/fleet/bus/${s.vehicle_id}`} className="flex items-center gap-2.5 px-3.5 py-2.5">
                  <span className="w-9 h-9 rounded-xl bg-[#FEF2F2] text-[#b91c1c] flex items-center justify-center shrink-0"><Bus size={16} /></span>
                  <div className="min-w-0 flex-1">
                    <p className="font-sans text-[12.5px] font-bold text-[#1e293b] truncate ltr-num">{s.vehicle_number || vehicleTypeDisplay(s.vehicle_type, t, isUrdu)}{s.service_code ? ` · ${s.service_code}` : ''}</p>
                    <p className="font-sans text-[10.5px] text-[#64748b] truncate"><RouteLabel from={nm(s.origin, s.origin_ur, isUrdu)} to={nm(s.destination, s.destination_ur, isUrdu)} /></p>
                  </div>
                  <div className="shrink-0 flex flex-col items-end gap-0.5">
                    <span className="px-2 py-0.5 rounded-full font-bold text-[10px] ltr-num bg-[#FEF2F2] text-[#b91c1c]">
                      {s.delay_minutes != null ? t('mv.delayedRouteAlertLabel').replace('{dur}', formatMinutesDuration(s.delay_minutes, t)) : t(STATE_STYLE.waiting_at_destination.label)}
                    </span>
                    {pctFull != null && <span className="font-sans text-[9.5px] text-[#94a3b8] ltr-num">{t('mv.pctFullLabel').replace('{n}', String(pctFull))}</span>}
                  </div>
                </Link>
              )
            })}
          </div>
        </FleetPanel>
      )}

      {channels && channels.total_pkr > 0 && (
        <FleetPanel>
          <FleetPanelHead icon={<Receipt size={14} />} title={t('mv.collectionChannelsHeading')} description={t('mv.panelDesc.collectionChannels')}
            action={<Link href="/portal/fleet/cash" className="shrink-0 px-2.5 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[10.5px] font-bold text-[#334155]">{t('mv.detailsLink')}</Link>} />
          <FleetPanelBody className="flex flex-col gap-2.5">
            <p className="font-sans text-[20px] font-extrabold text-dp-primary ltr-num">₨{fmt(channels.total_pkr)}</p>
            {[
              { label: t('mv.channelOnlineLabel'), val: channels.online_pkr, color: '#166534' },
              { label: t('mv.channelTerminalLabel'), val: channels.terminal_pkr, color: '#d97706' },
              { label: t('mv.channelDriverLabel'), val: channels.driver_pkr, color: '#2563eb' },
            ].map((c) => {
              const pct = channels.total_pkr > 0 ? Math.round((c.val / channels.total_pkr) * 100) : 0
              return (
                <div key={c.label}>
                  <div className="flex items-center justify-between font-sans text-[11px] text-[#64748b] mb-1">
                    <span>{c.label}</span><span className="font-bold text-[#1e293b] ltr-num">{pct}% · ₨{fmt(c.val)}</span>
                  </div>
                  <div className="h-1.5 rounded-full bg-[#F1F5F9] overflow-hidden"><span className="block h-full rounded-full" style={{ width: `${pct}%`, background: c.color }} /></div>
                </div>
              )
            })}
          </FleetPanelBody>
        </FleetPanel>
      )}

      {schedule.filter((s) => s.is_active && s.runs_today && s.departure_time).length > 0 && (
        <FleetPanel>
          {/* Round 6 live check, item 5 (dead taps): B15's fix sent this
              to fleet/routes/page.tsx (the Route library -- for editing
              routes), but this panel IS the schedule board itself, so
              "open" should mean today's departures, not route editing. */}
          <FleetPanelHead icon={<Clock size={14} />} title={t('mv.scheduleBoardHeading')} description={t('mv.panelDesc.scheduleBoard')}
            action={<Link href="/portal/fleet/departures" className="shrink-0 px-2.5 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[10.5px] font-bold text-[#334155]">{t('mv.openLink')}</Link>} />
          <div className="divide-y divide-dashed divide-[#f1f5f9]">
            {/* Section 4, item 4.6 (Dec 28 design pass): this used to
                list every active route with a departure_time, even one
                that doesn't run today (e.g. a weekday-only route on a
                Friday) -- runs_today is the same field noDriverTripsCount
                above already relies on for "does this actually go today". */}
            {schedule.filter((s) => s.is_active && s.runs_today && s.departure_time).sort((a, b) => (a.departure_time ?? '').localeCompare(b.departure_time ?? '')).slice(0, 5).map((s) => (
              <div key={s.route_id} className="flex items-center justify-between gap-2 px-3.5 py-2 font-sans text-[11.5px] text-[#64748b]">
                <span className="ltr-num">{fmtTime(s.departure_time, isUrdu)} · <RouteLabel from={nm(s.origin, s.origin_ur, isUrdu)} to={nm(s.destination, s.destination_ur, isUrdu)} /></span>
                <span className="shrink-0 font-bold text-[#1e293b] ltr-num">{s.vehicle_number || vehicleTypeDisplay(s.vehicle_type, t, isUrdu)}</span>
              </div>
            ))}
          </div>
        </FleetPanel>
      )}

      {/* 881: real gap — no document expiry was ever tracked anywhere,
          so a lapsed route permit/fitness certificate/insurance went
          completely unnoticed. Alerting only, ranked soonest-first.
          Delayed routes moved out to Vehicles Requiring Attention
          above (2026-11-17) — this stays scoped to administrative
          follow-ups, matching the mockup's own split. */}
      {docAlerts.length > 0 && (
        <FleetPanel tone="danger" id="action-centre">
          <FleetPanelHead tone="danger" icon={<ShieldAlert size={14} />} title={t('mv.actionCentreHeading')} description={t('mv.panelDesc.docAlerts')}
            action={<span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[10px] font-bold ltr-num">{docAlerts.length}</span>} />
          {/* 2026-11-17: exact-match pass — mockup's alert-item is an
              icon box + bold title + muted description underneath, not
              a flat label:badge row. */}
          <div className="divide-y divide-[#f1f5f9]">
            {docAlerts.map((a, i) => (
              <div key={i} className="flex items-center gap-2.5 px-3.5 py-2.5">
                <span className="w-7 h-7 rounded-lg bg-[#FFFBEB] text-[#b45309] flex items-center justify-center shrink-0 font-bold text-[13px]">!</span>
                <div className="min-w-0 flex-1">
                  <p className="font-sans text-[12px] font-bold text-[#1e293b] truncate">{t(`mv.docType.${a.document_type}`)}</p>
                  <p className="font-sans text-[10.5px] text-[#64748b] truncate">{a.owner_name}{a.vehicle_number ? ` · ${a.vehicle_number}` : ''}</p>
                </div>
                <span className={`shrink-0 px-2 py-0.5 rounded-full font-bold text-[10px] ltr-num ${a.status === 'expired' ? 'bg-[#FEF2F2] text-[#b91c1c]' : 'bg-[#FFFBEB] text-[#b45309]'}`}>
                  {a.status === 'expired' ? t('mv.expiredDaysAgoLabel').replace('{n}', String(Math.abs(a.days_remaining))) : t('mv.expiresInDaysLabel').replace('{n}', String(a.days_remaining))}
                </span>
              </div>
            ))}
          </div>
        </FleetPanel>
      )}

      {/* 867: date picker (view any day, not just today), status filter
          chips, and List/Map toggle — real reference shared live
          (EasyBus "Schedule" page), adapted to our own real states
          rather than inventing On Time/Delayed data we don't track. */}
      {hasRouteVehicles && (
      <FleetPanel id="fleet-schedule-list">
        <FleetPanelHead icon={<Bus size={14} />} title={t('mv.scheduleHeading')} description={t('mv.panelDesc.schedule')}
          action={<>
            <input type="date" value={scheduleDate} onChange={(e) => setScheduleDate(e.target.value)}
              className="px-2 py-1 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
            <Link href="/portal/fleet/vehicles" className="shrink-0 flex items-center gap-1 px-2.5 py-1 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold">
              <Plus size={12} /> {t('mv.addNewBtn')}
            </Link>
          </>} />

        <div className="flex items-center justify-between gap-2 px-3.5 py-2 border-b border-[#f1f5f9] bg-[#F9F9F6]">
          <div className="flex items-center gap-1 overflow-x-auto bg-[#F1F5F9] rounded-lg p-0.5" style={{ scrollbarWidth: 'none' }}>
            {FILTER_CHIPS.map((f) => (
              <button key={f.key} onClick={() => setFilter(f.key)} className="shrink-0 px-2.5 py-1 rounded-md font-sans text-[11px] font-bold cursor-pointer"
                style={{ background: filter === f.key ? '#fff' : 'transparent', color: filter === f.key ? '#166534' : '#64748b', boxShadow: filter === f.key ? '0 1px 3px rgba(15,23,42,0.12)' : 'none' }}>
                {t(f.label)}
              </button>
            ))}
          </div>
          <div className="shrink-0 flex items-center bg-[#F1F5F9] rounded-lg p-0.5">
            <button onClick={() => setView('list')} className="flex items-center gap-1 px-2 py-1 rounded-md font-sans text-[11px] font-bold cursor-pointer" style={{ background: view === 'list' ? '#fff' : 'transparent', color: view === 'list' ? '#166534' : '#64748b' }}>
              <List size={12} />
            </button>
            <button onClick={switchToMap} className="flex items-center gap-1 px-2 py-1 rounded-md font-sans text-[11px] font-bold cursor-pointer" style={{ background: view === 'map' ? '#fff' : 'transparent', color: view === 'map' ? '#166534' : '#64748b' }}>
              <MapIcon size={12} />
            </button>
          </div>
        </div>

        {view === 'map' ? (
          <FleetPanelBody className="p-2">
            {/* Real bug reported live: "why is there no map visible on
                the dashboard" — the map component itself used to never
                mount at all whenever no vehicle was currently mid-run and
                pinging its live location (the normal state most of the
                time), leaving just a text hint with no map underneath it.
                Now the map always renders (LeafletMap's own Pakistan-wide
                fallback view when there are no pins to fit), with the
                hint as a caption rather than a full replacement. */}
            {livePins.length === 0 && (
              <p className="font-sans text-[11.5px] text-[#94a3b8] text-center pb-1.5">{t('mv.noLiveVehiclesHint')}</p>
            )}
            <LeafletMap
              pins={livePins.map((p): MapPin => ({ lat: p.lat, lng: p.lng, label: `${p.owner_name} · ${p.context}`, color: '#166534', emoji: '🚐', isVehicle: true }))}
              height={220} className="rounded-xl"
              center={fleetCenter ?? undefined} zoom={10}
            />
          </FleetPanelBody>
        ) : filtered.length === 0 ? (
          <FleetPanelBody>
            <p className="font-sans text-[12px] text-[#94a3b8] text-center py-2">{t('mv.noScheduleYetHint')}</p>
          </FleetPanelBody>
        ) : (
          <div className="flex flex-col divide-y divide-[#f1f5f9]">
            {filtered.map((s) => {
              const style = STATE_STYLE[s.state] ?? STATE_STYLE.not_started
              const editing = editingRouteId === s.route_id
              return (
                <div key={`${s.vehicle_id}-${s.route_id}`} className="p-3.5">
                  <div className="flex items-start justify-between gap-2">
                    <div className="flex items-start gap-2 min-w-0">
                      {photoByVehicle[s.vehicle_id] ? (
                        // eslint-disable-next-line @next/next/no-img-element
                        <img src={photoByVehicle[s.vehicle_id]!} alt="" className="w-9 h-9 rounded-full object-cover shrink-0 border border-[#e5e2d0]" />
                      ) : (
                        <div className="w-9 h-9 rounded-full bg-[#F0FDF4] flex items-center justify-center shrink-0"><Bus size={15} className="text-[#166534]" /></div>
                      )}
                      <div className="min-w-0">
                        {/* 2026-11-16: real complaint, confirmed live and
                            against SAFAR's own reference — a bus should
                            be identified by its registration number
                            first (matching the already-established rule
                            in fleet/drivers, 875), not by who happens to
                            be driving it today. The driver's name stays
                            visible below, unchanged. */}
                        <p className="font-sans text-[13.5px] font-bold text-[#1e293b] truncate flex items-center gap-1.5 ltr-num">
                          {s.vehicle_number || vehicleTypeDisplay(s.vehicle_type, t, isUrdu)}{s.vehicle_number && s.vehicle_type ? ` · ${vehicleTypeDisplay(s.vehicle_type, t, isUrdu)}` : ''}
                          {s.service_code && <span className="shrink-0 px-1.5 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[9.5px] font-bold ltr-num">{s.service_code}</span>}
                        </p>
                        <p className="font-sans text-[12.5px] text-[#64748b] mt-0.5"><RouteLabel from={nm(s.origin, s.origin_ur, isUrdu)} to={nm(s.destination, s.destination_ur, isUrdu)} /></p>
                      </div>
                    </div>
                    <div className="shrink-0 flex flex-col items-end gap-1">
                      <span className="px-2 py-1 rounded-full font-sans text-[10px] font-bold" style={{ background: style.bg, color: style.fg }}>{t(style.label)}</span>
                      {/* P2, 2026-12-24: raw minutes ("370 منٹ") used to
                          print straight through, even past an hour -- now
                          hours+minutes like the board's own delay display. */}
                      {s.delay_minutes != null && (
                        <span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[9.5px] font-bold ltr-num">
                          {/* Round 5 retest, item B: same fix as departures
                              -- ghost_delayed's own delay_auto_detected is
                              the wall-clock sweep, not real GPS. */}
                          {t('mv.delayedBadge').replace('{dur}', formatMinutesDuration(s.delay_minutes, t))}{s.delay_auto_detected && s.state !== 'ghost_delayed' ? ` · ${t('mv.delayAutoDetectedTag')}` : ''}
                        </span>
                      )}
                    </div>
                  </div>
                  <div className="flex items-center justify-between mt-2 pt-2 border-t border-[#f1f5f9]">
                    <span className="font-sans text-[11px] text-[#64748b] ltr-num">
                      {/* P2, 2026-12-24: "2:00 PM → 3:00 PM" used to read
                          as one continuous trip's start/end -- these are
                          two separate legs (outbound departs, return
                          departs after its own wait at the far end), so
                          they're labeled instead of arrow-joined. */}
                      {t('mv.departureShortLabel')} {fmtTime(s.departure_time, isUrdu)}
                      {(() => {
                        if (!s.is_two_way || !s.return_departure_time) return ''
                        const dayOffset = returnDayOffset(scheduleDate, s.days_of_week, s.return_days_of_week)
                        if (dayOffset === null) {
                          return ` · ${t('mv.returnShortLabel')} ${fmtTime(s.return_departure_time, isUrdu)}`
                            + (s.return_wait_minutes ? ` · ${t('mv.scheduleWaitLabel')} ${formatMinutesDuration(s.return_wait_minutes, t)}` : '')
                        }
                        const returnWeekday = WEEKDAY_EN_SHORT[(new Date(`${scheduleDate}T00:00:00`).getUTCDay() + dayOffset) % 7]
                        return ` · ${t('mv.returnShortLabel')} ${returnWeekday} ${fmtTime(s.return_departure_time, isUrdu)}`
                      })()}
                    </span>
                    <span className="font-sans text-[11px] font-semibold" style={{ color: s.covered_by_substitute ? '#b45309' : '#1e293b' }}>
                      {s.current_driver_name}{s.covered_by_substitute ? ` (${t('mv.scheduleSubstituteLabel')})` : ''}
                    </span>
                  </div>
                  {/* C3, Dec 27 fix order: once the ghost-departure sweep
                      has actually flagged a trip overdue past its grace
                      period (ghost_delayed), a GPS-distance/ETA estimate
                      reads as if the vehicle is already en route when it
                      demonstrably is not -- a call-driver action is the
                      useful thing to offer here instead. The live-GPS
                      readiness block below stays only for not_started
                      (still within the normal pre-departure window). */}
                  {s.runs_today && s.state === 'ghost_delayed' && (
                    <div className="mt-1.5 flex items-center justify-between gap-2">
                      <p className="font-sans text-[10.5px] font-semibold text-[#b91c1c] flex-1">
                        {t('mv.scheduleNotStarted')}{(isUrdu ? s.not_run_reason_ur : s.not_run_reason) ? ` — ${isUrdu ? s.not_run_reason_ur : s.not_run_reason}` : ''}
                      </p>
                      {s.current_driver_phone && (
                        <a href={`tel:${s.current_driver_phone}`} className="shrink-0 flex items-center gap-1 px-2 py-1 rounded-lg bg-[#166534] text-white font-sans text-[10.5px] font-bold">
                          <Phone size={11} /> {t('vp.callBtn')}
                        </a>
                      )}
                    </div>
                  )}
                  {/* 941: real-time driver readiness — only meaningful
                      in the window before a run actually starts; once
                      it's in progress/completed the lifecycle state
                      above already covers it. */}
                  {s.runs_today && s.state === 'not_started' && (() => {
                    // 944: live GPS distance is its own independent
                    // signal from check-in/home-terminal — surfaced
                    // first and regardless of whether a home terminal
                    // is even configured, so a fleet that hasn't set
                    // attendance up yet still gets a real live distance
                    // once the driver's phone starts sharing. Only
                    // trusted within 10 minutes old, so a stale ping
                    // from hours ago is never shown as current. ETA is
                    // a flat-speed estimate (25km/h), labelled as such —
                    // there's no real speed signal before a run starts.
                    const liveAgoMin = minutesAgo(s.driver_live_updated_at)
                    const liveFresh = liveAgoMin != null && liveAgoMin <= 10 && s.driver_live_distance_km != null
                    // 2026-11-21: real confusion caught live — the line
                    // showed a bare number with no indication of WHOSE
                    // position it was (driver vs. vehicle vs. rider —
                    // it's always the driver's own phone, resolved the
                    // same way as current_driver_name above) or HOW OLD
                    // it was, so a stale ping looked identical to a
                    // fresh one. Both now spelled out explicitly.
                    const liveRow = liveFresh && (
                      <p className="flex items-center gap-1 font-sans text-[10.5px] font-semibold text-[#1d4ed8] mt-1">
                        <Navigation size={11} />
                        {t('mv.driverLiveDistanceLabel')
                          .replace('{name}', s.current_driver_name)
                          .replace('{km}', s.driver_live_distance_km!.toFixed(1))
                          .replace('{eta}', String(Math.max(1, Math.round((s.driver_live_distance_km! / 25) * 60))))
                          .replace('{ago}', String(liveAgoMin ?? 0))}
                      </p>
                    )
                    if (!s.driver_home_terminal_city) {
                      return <>
                        <p className="font-sans text-[10.5px] text-[#b45309] mt-1.5">{t('mv.noHomeTerminalSetHint')}</p>
                        {liveRow}
                      </>
                    }
                    if (s.driver_checked_in) {
                      const ago = minutesAgo(s.driver_check_in_at)
                      return (
                        <p className="flex items-center gap-1 font-sans text-[10.5px] font-semibold text-[#166534] mt-1.5">
                          <CheckCircle2 size={11} /> {t('mv.driverCheckedInLabel').replace('{terminal}', s.driver_home_terminal_name ? `${s.driver_home_terminal_city} · ${s.driver_home_terminal_name}` : s.driver_home_terminal_city).replace('{n}', String(ago ?? 0))}
                        </p>
                      )
                    }
                    const mins = minutesUntilDeparture(s.departure_time)
                    const urgent = mins != null && mins <= 60
                    return (
                      <>
                        <p className={`flex items-center gap-1 font-sans text-[10.5px] font-semibold mt-1.5 ${urgent ? 'text-[#b91c1c]' : 'text-[#b45309]'}`}>
                          <AlertTriangle size={11} />
                          {mins == null ? t('mv.driverNotCheckedInLabel')
                            : mins < 0 ? t('mv.driverNotCheckedInPastDepartureLabel')
                            /* B15, Dec 29 fix order: "772 منٹ باقی" (show hours) -- same raw-minutes gap formatMinutesDuration already exists to fix (item 13, Dec 24), just missed here. */
                            : t('mv.driverNotCheckedInCountdownLabel').replace('{n}', formatMinutesDuration(mins, t))}
                        </p>
                        {liveRow}
                      </>
                    )
                  })()}
                  {!editing && (formatDays(s.days_of_week, t) || (s.is_two_way && s.return_days_of_week?.length)) && (
                    <div className="font-sans text-[10.5px] text-[#94a3b8] mt-1">
                      {formatDays(s.days_of_week, t) && <>{t('mv.operatingDaysLabel')}: {formatDays(s.days_of_week, t)}</>}
                      {s.is_two_way && s.return_days_of_week && s.return_days_of_week.length > 0 && (
                        <>{formatDays(s.days_of_week, t) ? ' · ' : ''}{t('mv.returnOnDifferentDaysLabel')}: {formatDays(s.return_days_of_week, t)}</>
                      )}
                    </div>
                  )}
                  {canManageFleetOps && !editing && s.is_active && (
                    delayRouteId === s.route_id ? (
                      <div className="mt-2 pt-2 border-t border-[#f1f5f9] flex flex-col gap-1.5">
                        <div className="flex gap-2">
                          <input type="number" min={1} value={delayMinutesInput} onChange={(e) => setDelayMinutesInput(e.target.value)}
                            placeholder={t('mv.delayMinutesPlaceholder')} className="w-24 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
                          <input value={delayNoteInput} onChange={(e) => setDelayNoteInput(e.target.value)} placeholder={t('mv.delayNotePlaceholder')}
                            className="flex-1 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]" />
                        </div>
                        <div className="flex gap-2">
                          <button onClick={() => saveDelay(s)} disabled={savingDelay || !delayMinutesInput} className="flex-1 py-1.5 rounded-lg bg-[#b91c1c] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                            {savingDelay ? t('action.saving') : t('mv.markDelayedBtn')}
                          </button>
                          <button onClick={() => setDelayRouteId(null)} className="flex-1 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#64748b] cursor-pointer">{t('action.cancel')}</button>
                        </div>
                      </div>
                    ) : (
                      <div className="mt-2 pt-2 border-t border-[#f1f5f9]">
                        {s.delay_minutes != null ? (
                          <button onClick={() => clearDelay(s)} disabled={savingDelay} className="text-[11px] font-sans font-semibold text-[#166534] cursor-pointer disabled:opacity-50">
                            {t('mv.clearDelayBtn')}
                          </button>
                        ) : (
                          <button onClick={() => openDelay(s)} className="text-[11px] font-sans font-semibold text-[#b91c1c] cursor-pointer">
                            {t('mv.markDelayedBtn')}
                          </button>
                        )}
                      </div>
                    )
                  )}
                  {canManageFleetOps && !editing && s.is_active && s.runs_today
                    && (s.state === 'not_started' || s.state === 'ghost_delayed' || s.state === 'not_run') && (
                    notRunRouteId === s.route_id ? (
                      <div className="mt-2 pt-2 border-t border-[#f1f5f9] flex flex-col gap-1.5">
                        <input value={notRunReasonInput} onChange={(e) => setNotRunReasonInput(e.target.value)} placeholder={t('mv.markNotRunReasonPlaceholder')}
                          className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]" />
                        <div className="flex gap-2">
                          <button onClick={() => saveNotRun(s)} disabled={savingNotRun || !notRunReasonInput.trim()} className="flex-1 py-1.5 rounded-lg bg-[#1f2937] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                            {savingNotRun ? t('action.saving') : t('mv.markNotRunBtn')}
                          </button>
                          <button onClick={() => setNotRunRouteId(null)} className="flex-1 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#64748b] cursor-pointer">{t('action.cancel')}</button>
                        </div>
                      </div>
                    ) : (
                      <div className="mt-2 pt-2 border-t border-[#f1f5f9] flex flex-col gap-1">
                        {s.state === 'not_run' ? (
                          <>
                            {(isUrdu ? s.not_run_reason_ur : s.not_run_reason) && <p className="font-sans text-[11px] text-[#64748b]">{isUrdu ? s.not_run_reason_ur : s.not_run_reason}</p>}
                            <div className="flex items-center gap-2">
                              <button onClick={() => clearNotRun(s)} disabled={savingNotRun} className="text-[11px] font-sans font-semibold text-[#166534] cursor-pointer disabled:opacity-50">
                                {t('mv.clearNotRunBtn')}
                              </button>
                              {s.current_driver_phone && (
                                <a href={`tel:${s.current_driver_phone}`} className="flex items-center gap-1 text-[11px] font-sans font-semibold text-[#64748b]">
                                  <Phone size={11} /> {t('vp.callBtn')}
                                </a>
                              )}
                            </div>
                          </>
                        ) : (
                          <button onClick={() => openNotRun(s)} className="self-start text-[11px] font-sans font-semibold text-[#1f2937] cursor-pointer">
                            {t('mv.markNotRunBtn')}
                          </button>
                        )}
                      </div>
                    )
                  )}

                  {canManageFleetOps && (editing ? (
                    <div className="mt-2 pt-2 border-t border-[#f1f5f9] flex flex-col gap-2.5">
                      {/* 2026-11-17: real complaint confirmed live — this
                          whole form used to be one flat stack with zero
                          grouping (and the operating-days pills had no
                          label at all), which is why it read as "garbage,
                          no design" next to the SAFAR reference. Split
                          into 3 clearly labeled, backgrounded sections so
                          timing/operating-days/return-schedule each read
                          as their own thing, matching the reference's own
                          discipline of a labeled field within a grouped
                          panel rather than a bare row of controls. */}
                      <div className="bg-[#F9F9F6] rounded-lg p-2.5 flex flex-col gap-2">
                        <p className="font-sans text-[9.5px] font-bold text-[#94a3b8] uppercase tracking-[0.06em]">{t('mv.timingSectionLabel')}</p>
                        <div className="flex gap-2">
                          <div className="flex-1">
                            <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-0.5">{t('mv.departureTimeLabel')}</label>
                            <input type="time" value={editDepartureTime} onChange={(e) => setEditDepartureTime(e.target.value)} className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num bg-white" />
                          </div>
                          {editIsTwoWay && (
                            <div className="flex-1">
                              <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-0.5">{t('cm.returnDepartureTimeLabel')}</label>
                              <input type="time" value={editReturnTime} onChange={(e) => setEditReturnTime(e.target.value)} className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num bg-white" />
                            </div>
                          )}
                        </div>
                      </div>

                      <div className="bg-[#F9F9F6] rounded-lg p-2.5 flex flex-col gap-1.5">
                        <p className="font-sans text-[9.5px] font-bold text-[#94a3b8] uppercase tracking-[0.06em]">{t('mv.operatingDaysLabel')}</p>
                        <div className="flex gap-1 flex-wrap">
                          {[0, 1, 2, 3, 4, 5, 6].map((d) => (
                            <button key={d} type="button" onClick={() => toggleEditDay(d)} className={`px-2 py-1 rounded-lg font-sans text-[11px] font-semibold cursor-pointer ${editDays.includes(d) ? 'bg-[#166534] text-white' : 'bg-white text-[#64748b] border border-[#e5e2d0]'}`}>
                              {t(`mv.dayShort.${d}`)}
                            </button>
                          ))}
                        </div>
                      </div>

                      {/* Real ask, 2026-11-12: "does these vehicles will
                          have return time schedule as well from Karachi
                          to Peshawar?" — is_two_way/return_departure_time
                          already existed backend-side but this quick
                          editor only ever showed the return field when
                          already on, with no way to turn it on. */}
                      <div className="bg-[#F9F9F6] rounded-lg p-2.5 flex flex-col gap-2">
                        <p className="font-sans text-[9.5px] font-bold text-[#94a3b8] uppercase tracking-[0.06em]">{t('mv.returnScheduleSectionLabel')}</p>
                        <label className="flex items-center gap-2 cursor-pointer">
                          <input type="checkbox" checked={editIsTwoWay} onChange={(e) => setEditIsTwoWay(e.target.checked)} className="accent-[#166534]" />
                          <span className="font-sans text-[12px] font-semibold text-[#1e293b]">{t('mv.isTwoWayToggleLabel')}</span>
                        </label>
                        {editIsTwoWay && (
                          <>
                            {/* 2026-11-17: real complaint — "why do I pick
                                a wait DURATION when I already type the
                                actual return TIME right above?" Removed
                                the redundant picker entirely.
                                editReturnWaitMinutes itself still exists in
                                state (loaded from the route's current
                                value in openEdit, sent back unchanged on
                                save) since it's the real source for the
                                ride-group layover countdown elsewhere
                                (RouteGroupPanel) — this is a UI-only fix,
                                not a data change. */}
                            {/* Real bug reported live: a long route's
                                return leg (e.g. 24h Peshawar→Karachi)
                                departs the NEXT day, not the same day the
                                outbound left — reusing the same days-of-
                                week list for both legs was a real
                                scheduling conflict. */}
                            <label className="flex items-center gap-2 cursor-pointer">
                              <input type="checkbox" checked={editReturnOnDifferentDays} onChange={(e) => { setEditReturnOnDifferentDays(e.target.checked); if (e.target.checked && editReturnDays.length === 0) setEditReturnDays(editDays) }} className="accent-[#166534]" />
                              <span className="font-sans text-[12px] font-semibold text-[#1e293b]">{t('mv.returnOnDifferentDaysLabel')}</span>
                            </label>
                            {editReturnOnDifferentDays && (
                              <div className="flex gap-1 flex-wrap">
                                {[0, 1, 2, 3, 4, 5, 6].map((d) => (
                                  <button key={d} type="button" onClick={() => toggleEditReturnDay(d)} className={`px-2 py-1 rounded-lg font-sans text-[11px] font-semibold cursor-pointer ${editReturnDays.includes(d) ? 'bg-[#166534] text-white' : 'bg-white text-[#64748b] border border-[#e5e2d0]'}`}>
                                    {t(`mv.dayShort.${d}`)}
                                  </button>
                                ))}
                              </div>
                            )}
                          </>
                        )}
                      </div>

                      <Link href={`/portal/my-vehicle/routes?vehicle=${s.vehicle_id}`} className="font-sans text-[11px] font-semibold text-[#166534] underline underline-offset-2">
                        {t('mv.manageStopsBtn')}
                      </Link>

                      <div className="flex gap-2">
                        <button onClick={() => saveEdit(s)} disabled={savingEdit} className="flex-1 px-2.5 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                          {savingEdit ? t('action.loading') : t('action.save')}
                        </button>
                        <button onClick={() => setEditingRouteId(null)} className="flex-1 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#64748b] cursor-pointer">{t('action.cancel')}</button>
                      </div>
                    </div>
                  ) : (
                    <div className="flex gap-2 mt-2 pt-2 border-t border-[#f1f5f9]">
                      {s.is_active ? (
                        <>
                          <button onClick={() => openEdit(s)} className="flex-1 flex items-center justify-center gap-1.5 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer">
                            <Pencil size={12} /> {t('mv.editBtn')}
                          </button>
                          <button onClick={() => closeRoute(s)} disabled={busyRouteId === s.route_id} className="flex-1 flex items-center justify-center gap-1.5 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#b91c1c] cursor-pointer disabled:opacity-50">
                            <Trash2 size={12} /> {t('mv.closeBtn')}
                          </button>
                        </>
                      ) : (
                        <button onClick={() => relaunchRoute(s)} disabled={busyRouteId === s.route_id} className="flex-1 flex items-center justify-center gap-1.5 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer disabled:opacity-50">
                            <RotateCcw size={12} /> {t('mv.relaunchBtn')}
                          </button>
                      )}
                    </div>
                  ))}
                </div>
              )
            })}
          </div>
        )}
      </FleetPanel>
      )}

      {/* Quick links to the occasional-use owner tools. Real leak found
          live, 2026-11-30: every card below used to show unconditionally
          — a machinery-only fleet saw Booking Counters/Bus Management/
          Chalan/Fare Requests/Drivers with nothing real behind any of
          them, and had no Machinery card at all despite that being the
          one tool it actually needed (parity with "Bus Management" for
          a route fleet). Gated the same way as the schedule panel above. */}
      <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-[#64748b] -mb-1">{t('mv.panelDesc.quickLinks')}</p>
      <div className="grid grid-cols-2 gap-2">
        {/* G4, Dec 27 fix order: this card rendered for every role, but
            /portal/fleet/staff itself is owner/accountant-only
            (FLEET_MANAGER_HIDDEN_HREFS in PortalSidebar.tsx already
            hides its own nav entry from fleet_manager for the same
            reason) -- a fleet_manager following this card hit a real
            permission error on a page they were never meant to open. */}
        {role !== 'fleet_manager' && (
        <Link href="/portal/fleet/staff" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
          <UserCog size={16} className="text-[#166534] shrink-0" />
          <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.fleetStaffHeading')}</span>
          <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
        </Link>
        )}
        {hasRouteVehicles && (
          <Link href="/portal/fleet/counters" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
            <Building2 size={16} className="text-[#166534] shrink-0" />
            <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.bookingCountersHeading')}</span>
            <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
          </Link>
        )}
        {hasRouteVehicles && (
          <Link href="/portal/fleet/vehicles" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
            <Bus size={16} className="text-[#166534] shrink-0" />
            <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.busManagementHeading')}</span>
            <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
          </Link>
        )}
        {hasEquipmentVehicles && (
          <Link href="/portal/fleet/machinery" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
            <Construction size={16} className="text-[#166534] shrink-0" />
            <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.fleetMachineryHeading')}</span>
            <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
          </Link>
        )}
        {hasRouteVehicles && (
          <Link href="/portal/fleet/chalan" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
            <Ticket size={16} className="text-[#166534] shrink-0" />
            <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.chalanHeading')}</span>
            <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
          </Link>
        )}
        {hasRouteVehicles && (
          <Link href="/portal/fleet/drivers" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
            <IdCard size={16} className="text-[#166534] shrink-0" />
            <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.driverRosterHeading')}</span>
            <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
          </Link>
        )}
        {hasRouteVehicles && (
          <Link href="/portal/fleet/trips" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
            <History size={16} className="text-[#166534] shrink-0" />
            <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.tripsHeading')}</span>
            <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
          </Link>
        )}
        {isOwner && (
          <Link href="/portal/fleet/invite" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
            <UserPlus size={16} className="text-[#166534] shrink-0" />
            <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.inviteDriverHeading')}</span>
            <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
          </Link>
        )}
        {hasRouteVehicles && (
          <Link href="/portal/fleet/fare-requests" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
            <Receipt size={16} className="text-[#166534] shrink-0" />
            <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.fareRequestsHeading')}</span>
            <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
          </Link>
        )}
        {/* 3.3, Dec 24 review: the payment-details editor (bank/Easypaisa/
            JazzCash + logo) moved out of the Cash tab onto its own
            owner-only settings page. */}
        {isOwner && (
          <Link href="/portal/fleet/settings" className="bg-white border border-[#e5e2d0] rounded-xl p-3 flex items-center gap-2">
            <Settings size={16} className="text-[#166534] shrink-0" />
            <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{t('mv.fleetSettingsHeading')}</span>
            <ChevronRight size={13} className={`shrink-0 ms-auto text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
          </Link>
        )}
      </div>
    </div>
  )
}
