'use client'

// 2026-11-20: full rebuild against the SAFAR_Driver_Trip_Operations.html
// blueprint, following the same process as the admin Chalan rebuild
// (924/926/927/928): read the real spec, audit what already exists,
// build only the real gaps. Confirmed by direct audit: the trip-ops
// RPCs (close_route_stop_challan, board_manual_ticket, mark_manual_
// ticket_no_show/alighted, route_departure_chalan, route_master_trip_
// challan) already gate on can_manage_vehicle, which a driver already
// passes — so Trip Ops here is a real port of the Chalan page's desk,
// pre-scoped to the driver's own route(s), not new backend. What was
// genuinely missing (929/930/931/932): a GPS-geofenced attendance
// check-in (haversine_km against the driver's home_terminal_id — a
// separate concept from counter_id, which scopes terminal-desk writes
// and would have wrongly restricted a driver who also had one set), a
// driver payroll self-view, and a real submit/confirm cash handover
// (a driver's submission alone must not settle the cash).
//
// The old version of this page (read-only onboard list + a walk-up
// form) is folded into the new Trip tab; nothing from it is lost.

import { Suspense, useEffect, useRef, useState } from 'react'
import dynamic from 'next/dynamic'
import Link from 'next/link'
import { useSearchParams } from 'next/navigation'
import {
  Bus, MapPin, Wallet, Plus, Minus, Clock, LogIn, LogOut, CheckCircle2, UserX, ClipboardCheck,
  HandCoins, Users2, Banknote, TrendingUp, MessageCircleQuestion, Radio, Navigation, Play,
  Crosshair, Send, Route as RouteIcon, Maximize2, Minimize2, MessageCircle, CalendarDays, UserCog,
  ChevronDown, ChevronUp, Siren, AlertTriangle, Phone, Home as HomeIcon, X, Menu,
  Wrench, FileText, Info, ShieldCheck, Printer, XCircle, Circle, ScanLine,
} from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useSite } from '@/components/layout/SiteProvider'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { usePortalMobileNavToggle } from '@/components/portal/PortalMobileNavContext'
import { useLiveLocation, classifyLocationError } from '@/hooks/useLiveLocation'
import { formatUrduDateShort, formatTime12, formatUrduTime12, formatMinutesDuration } from '@/lib/urduFormat'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { notifyTripEnded } from '@/lib/tripEndedEvent'
import { printNodeInPopup } from '@/lib/receiptExport'
import { today as pktToday } from '@/lib/dateRangePresets'
import { haversineKm } from '@/lib/roadRoute'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { BarcodeScannerModal } from '@/components/shared/BarcodeScannerModal'
import { ImageUpload } from '@/components/admin/ImageUpload'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import {
  FleetPanel, FleetPanelHead, FleetPanelBody, FleetStat, FleetFormGrid, FleetFormField, FleetStatusPill, FleetKpiRow,
} from '@/components/portal/FleetPanel'
import { DriverShuffleFloatingButton } from '@/components/mobility/DriverShuffleFloatingButton'
import type { MapPin as LeafletPin, LeafletMapHandle } from '@/components/shared/LeafletMap'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

type Direction = 'outbound' | 'return'
type Tab = 'home' | 'trip' | 'cash' | 'pay'

interface MyRoute {
  id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; departure_time: string | null; is_two_way: boolean
  days_of_week: number[]; vehicle_id: string; vehicle_number: string | null; vehicle_type: string | null
  fleet_id: string; is_co_driver: boolean; route_duration_min: number | null
}
interface StopRow {
  id: string; label: string; label_ur: string | null; stop_order: number; counter_id: string | null; counter_name: string | null; counter_city: string | null
  counter_name_ur: string | null; counter_city_ur: string | null
  lat: number | null; lng: number | null; arrival_time: string | null; departure_time: string | null
}
interface Passenger {
  id: string; source: 'manual' | 'app'; passenger_name: string; passenger_mobile: string | null; seats: number
  amount: number; boarded_at: string | null; dropped_off_at: string | null; status: string; counter_id: string | null
}
interface Chalan {
  origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; run_started_at: string | null; run_ended_at: string | null
  onboard_now: Passenger[]; next_stops: { label: string; passengers: Passenger[] }[]
  total_confirmed_count: number; total_unconfirmed_count: number; cash_collected_pkr: number
}
interface StopChallanRow {
  id: string; stop_id: string | null; stop_label: string | null; terminal_city: string | null; terminal_name: string | null
  expected_count: number; boarded_count: number; no_show_count: number
  cash_collected_pkr: number; digital_collected_pkr: number; driver_advance_pkr: number
}
interface Handover { id: string; amount_pkr: number; counter_city: string | null; status: 'pending' | 'confirmed'; created_at: string }
interface MasterChallan {
  stop_challans: StopChallanRow[]; total_stops: number; closed_stops: number
  driver_advances_pkr: number; driver_handovers_pkr: number; driver_cash_float_pkr: number; net_result_pkr: number
  handovers: Handover[]
}
interface AttendanceStatus { has_terminal: boolean; counter_city: string | null; counter_name: string | null; counter_city_ur: string | null; counter_name_ur: string | null; checked_in: boolean; since: string | null }
interface PayrollEntry { id: string; amount_pkr: number; [k: string]: unknown }
interface Payroll {
  pay_frequency: string; current_monthly_salary_pkr: number | null
  commission_this_month_pkr: number; recent_commissions: (PayrollEntry & { seats: number; status: string; created_at: string })[]
  overtime_this_month_pkr: number; recent_overtime: (PayrollEntry & { work_date: string; hours: number | null; note: string | null })[]
  recent_salary_payments: (PayrollEntry & { paid_on: string; note: string | null })[]
  hours_driven_this_month: number; overtime_hours_this_month_computed: number
  overtime_pkr_this_month_computed: number; rest_hours_since_last_duty: number | null
}
interface CashPosition { vehicle_id: string; cash_in_hand_pkr: number }
interface CatchRequestRow {
  id: string; name: string; mobile: string | null; seats: number; seat_accepted_at: string | null; boarded_at: string | null
  is_mid_route_catch: boolean; catch_lat: number | null; catch_lng: number | null; catch_updated_at: string | null
  alight_stop_id: string | null; total_amount_pkr: number | null; announced_method: string | null
  catch_request_expires_at: string | null
}
// route_onboard_roster (938) — every rider currently boarded and not yet
// dropped off, across both booking tables, for the live-trip popup's
// "who's on board, where are they getting off" cards.
interface OnboardRow {
  source: 'ride_booking' | 'manual'; id: string; name: string; mobile: string | null; seats: number
  alight_stop_id: string | null; alight_label: string | null; alight_lat: number | null; alight_lng: number | null
  alight_request_lat: number | null; alight_request_lng: number | null; alight_requested_at: string | null
  is_mid_route_catch: boolean; boarded_at: string
  // Fix-list, 2026-12-23, item 6: pay_at_boarding fares are collected
  // in person — these three let the driver mark one paid into their
  // own handover, instead of the fare silently going unrecorded.
  announced_method: string | null; fare_collected_at: string | null; total_amount_pkr: number | null
}
interface ChatMessage {
  id: string; sender_role: 'driver' | 'rider'; sender_name: string; is_me: boolean; body: string; created_at: string
}
// 942: the driver-facing half of the job calendar — "when and where is
// my next job," merging default routes, same-day cover, and any
// roster-planned day someone else's route was assigned to me.
interface JobCalendarEntry {
  route_id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; departure_time: string | null
  vehicle_number: string | null; vehicle_type: string; the_date: string; via: string; is_return_leg: boolean
}
interface LeaveDay { the_date: string; reason: string | null }

function fmt(n: number) { return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }
// A3, Dec 29 fix order: raw new Date().toISOString() is a UTC instant
// -- still "yesterday" for the ~5 hours after PKT midnight. pktToday()
// is the shared Asia/Karachi-fixed helper.
function today() { return pktToday() }
// 944: minutes from now until today's scheduled departure_time
// ("HH:MM:SS"), in Asia/Karachi — negative once departure has passed.
function minutesUntilDeparture(departureTime: string | null): number | null {
  if (!departureTime) return null
  const nowKhi = new Date(new Date().toLocaleString('en-US', { timeZone: 'Asia/Karachi' }))
  const [h, m] = departureTime.split(':').map(Number)
  const dep = new Date(nowKhi); dep.setHours(h, m, 0, 0)
  return Math.round((dep.getTime() - nowKhi.getTime()) / 60000)
}

// Nearest-vertex projection onto a stored route_path — the exact same
// approach route_catch_feasibility (859) uses server-side for "how far
// along this road is this point," just computed client-side so the
// live-trip popup's speed HUD / KPI strip / per-stop distance+ETA can
// update instantly from the driver's own GPS fixes without a round
// trip. Deliberately the same nearest-vertex approximation as the
// backend (not a finer per-segment projection) so the numbers shown
// here always agree with what the backend's own eligibility checks see.
function projectOntoRoute(path: { lat: number; lng: number }[], point: { lat: number; lng: number }) {
  if (!path || path.length < 2) return { distanceAlongKm: 0, offRouteKm: 0, totalKm: 0 }
  const cum: number[] = new Array(path.length).fill(0)
  for (let i = 1; i < path.length; i++) cum[i] = cum[i - 1] + haversineKm(path[i - 1], path[i])
  let bestIdx = 0, bestDist = Infinity
  for (let i = 0; i < path.length; i++) {
    const d = haversineKm(point, path[i])
    if (d < bestDist) { bestDist = d; bestIdx = i }
  }
  return { distanceAlongKm: cum[bestIdx], offRouteKm: bestDist, totalKm: cum[path.length - 1] }
}
// Recheck, 2026-12-23, item B8 (logic, not just display): a near-zero
// live GPS speed reading (stuck in traffic, a red light, briefly
// stationary) used to divide the FULL remaining distance by that
// instant's speed with only a flat 12 km/h floor -- real complaint, "ETA
// divides 1,437 km by 4 km/h," i.e. this exact floor (1437/12*60 ~= 7185
// min, the reported "7183 منٹ"). A momentary slow reading shouldn't
// imply the whole rest of the trip crawls at walking pace. minSpeedKph
// now defaults to the ROUTE's own scheduled average pace (its stored
// route_duration_min against the route's real road-path length, both
// already available where this is called) when that's known and faster
// than the old flat floor, falling back to 12 only when it isn't.
function etaMinutesFor(kmAhead: number, speedKph: number | null, minSpeedKph = 12) {
  return Math.max(0, Math.round(kmAhead / Math.max(minSpeedKph, speedKph ?? 0) * 60))
}
// Recheck, 2026-12-23, item B7: a raw minute count ("7183 منٹ") is
// unreadable at this magnitude -- hours+minutes, and days once it's
// past 24h. Now shared as urduFormat.ts's formatMinutesDuration (item
// 13, 2026-12-24, needed the same shape on the departures board too).
const fmtEtaDuration = formatMinutesDuration

// Fix-list, 2026-12-22: "stop list has an unnamed stop" -- a route_stops
// row with no linked fleet_counters AND a blank label (bad seed data,
// not something to guess-fix blind on a live route) rendered as an
// empty, unclickable-looking belt pill. Every call site already prefers
// counter_name · counter_city over the raw label; this just adds the
// one fallback none of them had for when both are empty, instead of
// silently showing nothing.
function stopDisplayLabel(s: { label: string; label_ur: string | null; counter_name: string | null; counter_city: string | null; counter_name_ur?: string | null; counter_city_ur?: string | null; stop_order: number }, t: (key: string, fallback?: string) => string, isUrdu: boolean): string {
  if (s.counter_name) {
    if (isUrdu && s.counter_name_ur && s.counter_city_ur) return `${s.counter_name_ur} · ${s.counter_city_ur}`
    return `${s.counter_name} · ${s.counter_city}`
  }
  if (isUrdu && s.label_ur) return s.label_ur
  if (s.label) return s.label
  return t('mv.genericStopLabel').replace('{n}', String(s.stop_order))
}

// useLiveLocation() only ever stored the raw error.message, so a GPS
// timeout mid-trip showed up on the "driving" bar as the browser/native
// plugin's own literal English text ("Timeout expired") in the middle of
// an otherwise all-Urdu screen. classifyLocationError still works on just
// a message string (no error code needed — it has a message-based
// fallback), so route it through there instead of printing it as-is.
function liveShareErrorHint(message: string, t: (key: string, fallback?: string) => string): string {
  const reason = classifyLocationError({ message })
  if (reason === 'timeout') return t('dr.liveShareTimeoutHint')
  if (reason === 'services_disabled') return t('dr.liveShareServicesDisabledHint')
  if (reason === 'permission_denied') return t('dr.locationDeniedError')
  return t('dr.liveShareUnavailableHint')
}

// Avatar gradient + initial — matches the design reference's .avatar.g1..g5
// palette exactly, cycled by a stable hash of the rider's id so the same
// rider keeps the same color across re-renders.
const AVATAR_GRADIENTS = [
  'linear-gradient(145deg,#1c6a4c,#0f3d2e)', 'linear-gradient(145deg,#7a5bb5,#4a3277)',
  'linear-gradient(145deg,#b5772f,#7a4a14)', 'linear-gradient(145deg,#2f7fb5,#1a4d73)',
  'linear-gradient(145deg,#b53f5e,#73203a)',
]
function avatarBackground(seed: string) {
  let h = 0
  for (let i = 0; i < seed.length; i++) h = (h * 31 + seed.charCodeAt(i)) >>> 0
  return AVATAR_GRADIENTS[h % AVATAR_GRADIENTS.length]
}

// Recheck, 2026-12-23, item B10: the stop pins on the live-trip map used
// the 📍 emoji, which renders inconsistently (a different glyph shape,
// sometimes monochrome, sometimes not) across devices/fonts -- a real
// SVG reads the same everywhere. Lucide's own MapPin path data, inlined
// as a plain string (Leaflet's divIcon takes raw HTML, not a React
// tree) since this is the one marker LeafletMap.tsx itself doesn't need
// to know how to draw -- everywhere else on the map keeps its emoji.
const STOP_PIN_ICON_HTML = '<svg xmlns="http://www.w3.org/2000/svg" width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2.3" stroke-linecap="round" stroke-linejoin="round"><path d="M20 10c0 4.993-5.539 10.193-7.399 11.799a1 1 0 0 1-1.202 0C9.539 20.193 4 14.993 4 10a8 8 0 0 1 16 0"/><circle cx="12" cy="10" r="3"/></svg>'

function Stepper({ label, value, onChange }: { label: string; value: number; onChange: (v: number) => void }) {
  return (
    <div className="flex items-center justify-between gap-2 px-2.5 py-1.5 bg-[#F9F9F6] rounded-lg">
      <span className="font-sans text-[11px] text-[#334155]">{label}</span>
      <div className="flex items-center gap-2">
        <button type="button" onClick={() => onChange(Math.max(0, value - 1))} className="w-6 h-6 rounded-md border border-[#e5e2d0] font-bold text-[#166534] cursor-pointer">−</button>
        <span className="font-sans text-[12px] font-bold w-4 text-center ltr-num">{value}</span>
        <button type="button" onClick={() => onChange(value + 1)} className="w-6 h-6 rounded-md border border-[#e5e2d0] font-bold text-[#166534] cursor-pointer">+</button>
      </div>
    </div>
  )
}

export default function DriveOperationsPage() {
  return (
    <Suspense fallback={<div className="text-center py-12"><LoadingDots /></div>}>
      <DriveOperationsPageInner />
    </Suspense>
  )
}

function DriveOperationsPageInner() {
  // 2026-11-21: real gap found via a live screenshot — the global
  // floating bookings hub (FloatingBookingsHub.tsx, mounted on every
  // /portal/(dashboard) page) had its own, much older shortcut straight
  // into the driver's live route via RouteGroupPanel, completely
  // bypassing this page's own redesigned trip popup. Driver taps that
  // button from the home dashboard → sees the old generic "Route
  // Group" UI instead, looking like a regression even though nothing
  // here changed. Fixed at the source (FloatingBookingsHub now links
  // here instead), and this page honors an optional ?route= so the
  // right route is selected before the existing run-started auto-open
  // effect (below) fires — a driver with more than one route would
  // otherwise land on whichever one happens to load first.
  const requestedRouteId = useSearchParams().get('route')
  // C4, Dec 27 fix order: the sidebar never had a driver-specific menu
  // at all (it only hid the fleet-ops section for role === 'driver',
  // leaving the full generic consumer menu as the only thing a driver
  // ever saw) -- now links in with ?tab=, same ?route= precedent above.
  const requestedTab = useSearchParams().get('tab')
  const { t, isUrdu, setLocale } = useLocale()
  // Dec-26 relayed order, Part 3: this page moved into the (dashboard)
  // shell but keeps its own top bar (isMobility suppresses the generic
  // PortalHeader) -- same gap my-vehicle's MobilityHeader already hit
  // and fixed the same way: PortalSidebar is hidden below md, so without
  // its own hamburger a driver on a real phone would have no way to
  // open it at all.
  const openMobileNav = usePortalMobileNavToggle()
  // Design-brief fix (2026-12-23 recheck): route names were showing in
  // English even on the Urdu interface. vehicle_routes already carries
  // origin_ur/destination_ur (same bilingual-city convention the
  // marketplace pages already use) -- just wasn't being selected/read
  // here yet. jobCalendar's city names come from the my_driver_job_
  // calendar RPC, which doesn't return these columns, so only the arrow
  // direction (RouteLabel) is fixed there for now, not the language --
  // changing that RPC's output is its own call, not a visual tweak.
  const cityFrom = (r: { origin: string; origin_ur?: string | null }) => (isUrdu && r.origin_ur) ? r.origin_ur : r.origin
  const cityTo = (r: { destination: string; destination_ur?: string | null }) => (isUrdu && r.destination_ur) ? r.destination_ur : r.destination
  // Same recheck: picking the arrow off isUrdu (the locale toggle) reads
  // backwards for routes whose origin_ur/destination_ur aren't set yet
  // -- English names have no real RTL context (this app's dir is always
  // "ltr"), so "←" between two English names just looks reversed. Only
  // flip to "←"/rtl when both names being shown really are Urdu script
  // (matches RouteLabel's own isUrduScript check, for the plain-text
  // spots -- a <select><option> and a WhatsApp message body -- that
  // can't use that component directly).
  const routeIsRtl = (r: { origin_ur?: string | null; destination_ur?: string | null }) => Boolean(isUrdu && r.origin_ur && r.destination_ur)
  // Same recheck: "9:05:00" (a plain time column, 24-hour, with seconds)
  // was rendered as a raw HH:MM slice -- no period word, no 12-hour
  // conversion. formatUrduTime12 only exists for the Urdu side; English
  // stays on formatTime12 (already used elsewhere in this file) via a
  // throwaway Date, since that helper takes a Date, not a time string.
  const fmtDepartureTime = (hhmmss: string) => isUrdu ? formatUrduTime12(hhmmss) : formatTime12(new Date(`2000-01-01T${hhmmss}`))
  // A8, Dec 29 fix order: startRouteTooEarlyHint's {time} was being
  // fed the raw departure time, not departure minus the 2h the gate
  // (tooEarlyToStart, 120 minutes) actually opens at -- a 2 PM
  // departure told the driver he could start "at 2:00", the exact
  // time he's trying to start, not noon.
  const minusTwoHours = (hhmmss: string) => {
    const [h, m, s] = hhmmss.split(':').map(Number)
    const total = ((h * 60 + m - 120) % 1440 + 1440) % 1440
    return `${String(Math.floor(total / 60)).padStart(2, '0')}:${String(total % 60).padStart(2, '0')}:${String(s ?? 0).padStart(2, '0')}`
  }
  const { user, loading: userLoading } = usePortalUser()
  const site = useSite()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [tab, setTab] = useState<Tab>((requestedTab === 'trip' || requestedTab === 'cash' || requestedTab === 'pay') ? requestedTab : 'home')
  // Round 7, item A6: the sidebar's own Salary/Trips/Cash links
  // (/portal/drive?tab=pay etc) are a same-route client navigation
  // when the driver is already on this page -- that only changes the
  // URL, it doesn't remount the component, so the useState initializer
  // above never re-runs and the driver stays on whatever tab they were
  // already viewing. Re-sync whenever the URL's own tab param changes.
  useEffect(() => {
    if (requestedTab === 'trip' || requestedTab === 'cash' || requestedTab === 'pay') setTab(requestedTab)
    else if (requestedTab === null) setTab('home')
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [requestedTab])
  const [fleetId, setFleetId] = useState<string | null>(null)
  // Which of this driver's OWN routes (could be more than one — own
  // vehicle + co-driver routes) currently has a live run -- real gap
  // found doing the Home-tab mockup match: a single "Current Trip" hero
  // card can't honestly represent a driver covering two routes, since
  // `routeId`/`chalan` only ever reflect ONE of them at a time. A
  // direct table read (route_runs RLS already allows any route member
  // via is_route_member, 719) across every route id this driver has,
  // rather than one more RPC, is read once right after `routes` loads.
  const [activeRouteIds, setActiveRouteIds] = useState<Set<string>>(new Set())

  // Emergency / Vehicle Check / Safety & Incident / My Profile -- four
  // new full-screen overlays, 2026-12-05, built to match a reference
  // driver-app mockup's own screens of the same names. Each is real,
  // not decorative: Emergency's "Send Alert" and Vehicle Check/Safety &
  // Incident's submit buttons all call real new RPCs (mig 992) backed
  // by real new tables, not fake UI with nowhere for the data to go.
  const [showEmergency, setShowEmergency] = useState(false)
  const [sendingAlert, setSendingAlert] = useState(false)

  const [showVehicleCheck, setShowVehicleCheck] = useState(false)
  // Dec 24 review (D3): this used to start every box pre-ticked from
  // the vehicle's own last submission -- a driver could clear the
  // whole checklist with one tap, without actually looking at
  // anything. Every box now starts unticked every time the sheet
  // opens, an active pass/fail call each time.
  // H5, overnight order Dec 28 (continuation): the previous pass on
  // this file left this a real 2-state toggle on purpose, flagging
  // the 3rd state as a schema change needing its own judgment call
  // (see that commit's own note). Now building the real 3-state:
  // 'not_checked' (default, unticked) / 'pass' / 'fail' -- a genuine
  // fail now looks different from never having checked at all, both
  // in this form and in the owner's alert and inspection history
  // (1312). Both still block start_route_run identically -- that
  // part was already correct and needed no change.
  type CheckStatus = 'not_checked' | 'pass' | 'fail'
  const [inspectionTyresStatus, setInspectionTyresStatus] = useState<CheckStatus>('not_checked')
  const [inspectionLightsStatus, setInspectionLightsStatus] = useState<CheckStatus>('not_checked')
  const [inspectionBrakesStatus, setInspectionBrakesStatus] = useState<CheckStatus>('not_checked')
  const [inspectionMirrorsStatus, setInspectionMirrorsStatus] = useState<CheckStatus>('not_checked')
  const [inspectionDocumentsStatus, setInspectionDocumentsStatus] = useState<CheckStatus>('not_checked')
  const [inspectionFuelPct, setInspectionFuelPct] = useState('50')
  // H5, overnight order Dec 28: this defaulted to '100' and was never
  // required -- a driver could submit a pre-trip check without ever
  // touching the slider and it would silently record a full tank. A
  // plain range input can't represent "unselected" on its own, so this
  // tracks whether it's actually been touched; untouched always sends
  // null (same "no data" value every other pre-trip field that lacks a
  // real reading already uses) regardless of the slider's rest
  // position, and the label above it says so instead of showing a
  // reading that was never taken.
  const [inspectionFuelTouched, setInspectionFuelTouched] = useState(false)
  const [inspectionRemarks, setInspectionRemarks] = useState('')
  const [lastInspection, setLastInspection] = useState<{ created_at: string; state: 'passed' | 'failed' | 'incomplete' } | null>(null)
  const [submittingInspection, setSubmittingInspection] = useState(false)
  // Part E Stage E3 (Dec 30 order), D5.1: start_route_run (1362) has
  // always required a passing check submitted *today* before it lets
  // the trip start -- this used to only surface as a server error
  // after a tap on "سفر شروع کریں". Tracked here, computed as soon as
  // a route is picked (not lazily inside the Vehicle Check sheet, like
  // lastInspection above), so the duty card can show "گاڑی چیک کریں"
  // as its own step instead.
  const [vehicleCheckPassedToday, setVehicleCheckPassedToday] = useState(false)

  const [showSafetyIncident, setShowSafetyIncident] = useState(false)
  // H5, overnight order Dec 28: this pre-selected "Accident" as the
  // default option, so a driver filing an actual breakdown/other
  // report could submit without ever touching the dropdown and record
  // the wrong incident type. Starts blank now, with a real placeholder
  // option and the submit gated on a non-empty choice below.
  const [incidentType, setIncidentType] = useState('')
  const [incidentDescription, setIncidentDescription] = useState('')
  const [incidentPhotoUrl, setIncidentPhotoUrl] = useState('')
  const [submittingIncident, setSubmittingIncident] = useState(false)

  const [showProfile, setShowProfile] = useState(false)
  const [profileSection, setProfileSection] = useState<'trips' | 'documents' | 'about' | null>(null)
  const [tripHistory, setTripHistory] = useState<{ route_id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; started_at: string; ended_at: string | null }[]>([])
  const [myDocuments, setMyDocuments] = useState<{ license_front_url: string | null; license_back_url: string | null; vehicle_doc_url: string | null; driver_photo_url: string | null } | null>(null)
  const [myCounterId, setMyCounterId] = useState<string | null>(null)
  const [routes, setRoutes] = useState<MyRoute[]>([])
  // H10, overnight order Dec 28 (item 6): routes.length === 0 covers
  // both "a real driver with no vehicle yet" and "an ordinary rider
  // who landed here with no driver identity at all" -- distinguished
  // below so the latter doesn't see "ask your owner" advice aimed at
  // the former.
  const [isDriverAccount, setIsDriverAccount] = useState(true)
  const [jobCalendar, setJobCalendar] = useState<JobCalendarEntry[]>([])
  const [leaveDays, setLeaveDays] = useState<LeaveDay[]>([])
  const [routeId, setRouteId] = useState('')
  const [direction, setDirection] = useState<Direction>('outbound')
  const [stops, setStops] = useState<StopRow[]>([])
  const [counters, setCounters] = useState<{ id: string; name: string | null; name_ur: string | null; city: string; city_ur: string | null }[]>([])
  const [chalan, setChalan] = useState<Chalan | null>(null)
  const [masterChallan, setMasterChallan] = useState<MasterChallan | null>(null)
  const [loadingChalan, setLoadingChalan] = useState(false)
  const [busyId, setBusyId] = useState<string | null>(null)
  const [cashInHand, setCashInHand] = useState<number | null>(null)
  const [attendance, setAttendance] = useState<AttendanceStatus | null>(null)
  const [checkingAttendance, setCheckingAttendance] = useState(false)
  const [payroll, setPayroll] = useState<Payroll | null>(null)
  const [vehicleSeating, setVehicleSeating] = useState<{ totalSeats: number; isVanKind: boolean } | null>(null)
  const [routePath, setRoutePath] = useState<{ lat: number; lng: number }[] | null>(null)
  const [staffedStopIds, setStaffedStopIds] = useState<Set<string>>(new Set())
  const [sharing, setSharing] = useState(false)
  const [myLivePos, setMyLivePos] = useState<{ lat: number; lng: number } | null>(null)
  const [showTripPopup, setShowTripPopup] = useState(false)
  const tripMapRef = useRef<LeafletMapHandle>(null)
  const [mapExpanded, setMapExpanded] = useState(false)
  const autoOpenedRunRef = useRef<string | null>(null)
  const [catchRequests, setCatchRequests] = useState<CatchRequestRow[]>([])
  const [catchActionId, setCatchActionId] = useState<string | null>(null)
  // Part E Stage E10 (design checklist item 6, "no confirm()"):
  // window.prompt() for an optional decline reason (catch-request and
  // mid-route alight-request both take one) replaced with one shared
  // sheet -- both RPCs already treat an empty reason as NULL, so
  // "Skip" just submits blank rather than needing its own branch.
  const [decliningReason, setDecliningReason] = useState<{ kind: 'catch' | 'alight'; id: string } | null>(null)
  const [declineReasonInput, setDeclineReasonInput] = useState('')
  const newCatchIdsRef = useRef<Set<string>>(new Set())
  const [nowTick, setNowTick] = useState(() => Date.now())

  // Onboard roster — "who's on board right now, where are they getting
  // off" (938), plus client-side speed/ETA/remaining-distance derived
  // from the driver's own GPS fixes against routePath.
  const [onboardRoster, setOnboardRoster] = useState<OnboardRow[]>([])
  const [offloadActionId, setOffloadActionId] = useState<string | null>(null)
  const [speedKph, setSpeedKph] = useState<number | null>(null)
  const lastFixRef = useRef<{ lat: number; lng: number; t: number } | null>(null)
  const [endingTrip, setEndingTrip] = useState(false)
  const [showEndTripConfirm, setShowEndTripConfirm] = useState(false)
  // Real gap found live, 2026-11-24: start_route_run (the one RPC that
  // actually creates today's route_runs row — everything else here,
  // including route_departure_chalan's own run_started_at it reads back,
  // is downstream of that row existing) was only ever called from
  // RouteGroupPanel, the solo-owner screen a fleet employee-driver is
  // deliberately redirected away from (my-vehicle/layout.tsx) straight
  // to this page — which never got the button. Its own permission check
  // (is_route_owner → can_manage_vehicle) already covers fleet_staff
  // fine; this was purely a missing frontend action, not a backend gate.
  const [startingRoute, setStartingRoute] = useState(false)
  // C4 / L22, Dec 27 fix order: "too early" was already gated client-side
  // (comment above) but a trip hours past its scheduled departure still
  // started with one plain tap, no prompt, no record of why, and no
  // owner notification beyond the automatic ghost-departure sweep (which
  // stops nagging the moment a run actually starts). start_route_run
  // (1301) now takes an optional delay reason and requires one once the
  // real overdue minutes pass the same grace period the sweep uses.
  const [showLateStartForm, setShowLateStartForm] = useState(false)
  const [lateStartReasonInput, setLateStartReasonInput] = useState('')
  const [startStakeInfo, setStartStakeInfo] = useState<{ applies: boolean; stake_pkr: number; balance_pkr: number; can_afford: boolean } | null>(null)
  const [routeLateness, setRouteLateness] = useState<{ state: string; delay_minutes: number | null; not_run_reason: string | null; not_run_reason_ur: string | null } | null>(null)
  // Dec 29 retest, Part C 1.3: the same "دوسرا ڈرائیور چاہیے" gate
  // start_route_run enforces server-side (1355) shown here too, so a
  // driver sees the block before tapping Start rather than only after
  // a failed attempt.
  const [needsSecondDriver, setNeedsSecondDriver] = useState(false)
  // Part E Stage E3, D5.1: "'دوسرا ڈرائیور: نام · دستیاب' (or 'دوسرا
  // ڈرائیور نہیں ملا · مالک کو بتا دیا گیا') before start." Display-
  // only -- needsSecondDriver above still owns the Start button's
  // disabled check, untouched, since it's already correct.
  const [secondDriverStatus, setSecondDriverStatus] = useState<{ coDriverName: string | null; available: boolean } | null>(null)
  const notifiedNoSecondDriverRef = useRef<string | null>(null)
  // Round 7, item 13: the Trip tab/Start popup already showed this
  // before tapping Start -- the real gap was Home, which listed every
  // route with no warning at all until the driver navigated in. Same
  // check, run for every route on Home instead of only the selected
  // routeId.
  const [homeSecondDriverWarnings, setHomeSecondDriverWarnings] = useState<Record<string, { coDriverName: string | null; available: boolean } | null>>({})
  // Retest 1.3, Dec 28: whichever direction fleet_vehicle_schedule
  // says is actually scheduled today -- null when both run (or
  // neither does, 'not_scheduled_today' already covers that). Used
  // below to default direction instead of always starting on
  // 'outbound', which is what let the driver home card offer a
  // return-only day's unscheduled outbound trip.
  const scheduledDirectionAppliedRef = useRef<string | null>(null)

  // Trip-scoped chat (938) — a new, route+date-scoped chat, separate
  // from the village-carpool system's route_chat_messages (deliberately
  // never used for fleet routes, per this page's own earlier note).
  const [chatMessages, setChatMessages] = useState<ChatMessage[]>([])
  const [chatInput, setChatInput] = useState('')
  const [chatSending, setChatSending] = useState(false)
  const chatScrollRef = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const el = chatScrollRef.current
    if (el) el.scrollTop = el.scrollHeight
  }, [chatMessages.length, showTripPopup])

  // Lightening pass, 2026-12-05: the live-trip popup (below) used to
  // render the full onboard-passenger roster and the whole chat panel
  // (log + quick chips + input) always-expanded, permanently, stacked
  // on top of the map/KPI/alerts a driver actually needs while moving —
  // real design feedback, compared live against a reference driver-app
  // mockup whose equivalent screens keep one concern each. Alight
  // alerts and mid-route catch requests stay always-visible (they're
  // time-critical, not a "browse when curious" list); roster and chat
  // are the two sections that are genuinely just reference material
  // most of a trip, so they collapse to a one-line header by default
  // and expand on tap. chatUnseen tracks new messages that arrived
  // while the panel was collapsed, so a closed chat still surfaces
  // that something came in instead of going silent.
  const [rosterOpen, setRosterOpen] = useState(false)
  const [showManifest, setShowManifest] = useState(false)
  const manifestRef = useRef<HTMLDivElement>(null)
  // Job Calendar grouping, 2026-12-05: real complaint -- the 14-day
  // window (942) rendered one near-identical row PER DAY for a route a
  // driver runs on the same fixed weekdays every week, so a normal week
  // showed up as 6-7 rows that only differ by date, reading as a wall
  // of repeated text. Default-schedule days now collapse into one row
  // per route (next date + a count of how many more through the window
  // end), expandable on tap for the full per-day list when actually
  // wanted. Roster-override "covering" days and leave days stay as
  // their own individual rows either way -- those are the real
  // exceptions worth seeing one by one, not routine repetition.
  const [expandedJobRoutes, setExpandedJobRoutes] = useState<Set<string>>(new Set())
  const [chatOpen, setChatOpen] = useState(false)
  const [chatUnseen, setChatUnseen] = useState(0)
  const chatMessageCountRef = useRef(0)
  useEffect(() => {
    if (chatMessages.length > chatMessageCountRef.current && !chatOpen) {
      setChatUnseen((n) => n + (chatMessages.length - chatMessageCountRef.current))
    }
    chatMessageCountRef.current = chatMessages.length
  }, [chatMessages.length, chatOpen])
  useEffect(() => { if (chatOpen) setChatUnseen(0) }, [chatOpen])

  // 942: upcoming jobs + leave, next 14 days — the driver-facing half
  // of the job calendar, shown on the Home tab right under "My Routes".
  useEffect(() => {
    if (!user) return
    const from = today()
    // A3, Dec 29 fix order: Date.now() + fixed ms offset is the same
    // raw-UTC-instant bug as today() above. Compute from the already-
    // PKT-correct `from` string via Date.UTC instead.
    const [fy, fm, fd] = from.split('-').map(Number)
    const to = new Date(Date.UTC(fy, fm - 1, fd + 13)).toISOString().slice(0, 10)
    supabase.rpc('my_driver_job_calendar', { p_date_from: from, p_date_to: to }).then(({ data }) => {
      const rows = (data ?? []) as (JobCalendarEntry | { leave_dates: LeaveDay[] })[]
      const leaveRow = rows.find((r): r is { leave_dates: LeaveDay[] } => 'leave_dates' in r)
      setLeaveDays(leaveRow?.leave_dates ?? [])
      setJobCalendar(rows.filter((r): r is JobCalendarEntry => 'route_id' in r))
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  // Terminal stop desk
  const [selectedStopKey, setSelectedStopKey] = useState<string>('origin')
  const [boardingFor, setBoardingFor] = useState<string | null>(null)
  const [suitcases, setSuitcases] = useState(0)
  const [smallBags, setSmallBags] = useState(0)
  const [handCarry, setHandCarry] = useState(0)
  const [advanceInput, setAdvanceInput] = useState('0')
  const [otherCashInput, setOtherCashInput] = useState('0')
  const [stopNoteInput, setStopNoteInput] = useState('')
  const [closing, setClosing] = useState(false)

  // Walk-up sale
  const [walkupName, setWalkupName] = useState('')
  // H5, overnight order Dec 28: record_manual_booking/record_manual_
  // return_booking both already accept p_passenger_mobile -- this form
  // just never offered a field for it at all.
  const [walkupMobile, setWalkupMobile] = useState('')
  const [walkupSeats, setWalkupSeats] = useState('1')
  const [walkupAmount, setWalkupAmount] = useState('')
  // H5: record_manual_booking (outbound only -- the return RPC has no
  // alight param, by design) always sold to the route's own final
  // stop; this lets the driver actually pick where a walk-up gets off.
  const [walkupAlightStopId, setWalkupAlightStopId] = useState('')
  // F4: optional per-seat gender, same manual_ride_booking_passengers.
  // gender column fleet/bookings' counter-sale screen already fills.
  const [walkupGenders, setWalkupGenders] = useState<string[]>([''])
  // 3.6, Dec 24 review: "fare prefilled from route_fare_quote, reason
  // for any change." Prefilled whenever the board stop/seats change;
  // walkupAmountTouched flips once the driver edits it away from the
  // suggestion, so the reason field only appears once it actually
  // differs (record_manual_booking already rejects a mismatched
  // amount server-side with no reason -- this just gives a place to
  // put one instead of a dead-end error).
  const [walkupSuggestedAmount, setWalkupSuggestedAmount] = useState<number | null>(null)
  const [walkupAmountTouched, setWalkupAmountTouched] = useState(false)
  const [walkupOverrideReason, setWalkupOverrideReason] = useState('')
  const [savingWalkup, setSavingWalkup] = useState(false)

  // Fix-list, 2026-12-22: "cash settlement... shows all 8 terminals
  // instead of just this route's" -- `counters` is every counter in the
  // whole fleet (fetched once, fleet-wide, for other uses on this page);
  // the stops actually on THIS route already carry their own linked
  // counter via route_stops.counter_id/fleet_counters, scoped by the
  // routeId effect above -- dedupe those instead of listing every
  // terminal the fleet owns. Falls back to the fleet-wide list only if
  // this route has no counter-linked stops at all, so the field never
  // goes from "too many options" to "no options."
  const routeCounters = (() => {
    // Round 6 live check, item 7 (Round 5 leftover E): this dropped
    // counter_name_ur/counter_city_ur even though `stops` already
    // carries them, and the fleet-wide fallback never fetched them at
    // all -- the handover-received-at dropdown stayed English in Urdu
    // mode no matter what.
    const seen = new Map<string, { id: string; name: string | null; name_ur: string | null; city: string; city_ur: string | null }>()
    for (const s of stops) if (s.counter_id) seen.set(s.counter_id, { id: s.counter_id, name: s.counter_name, name_ur: s.counter_name_ur ?? null, city: s.counter_city ?? '', city_ur: s.counter_city_ur ?? null })
    return seen.size > 0 ? Array.from(seen.values()) : counters
  })()

  // Cash handover
  const [handoverAmount, setHandoverAmount] = useState('')
  const [handoverCounterId, setHandoverCounterId] = useState('')
  const [handoverNote, setHandoverNote] = useState('')
  const [submittingHandover, setSubmittingHandover] = useState(false)

  // Payroll dispute
  const [disputeNote, setDisputeNote] = useState('')
  const [sendingDispute, setSendingDispute] = useState(false)

  const load = async () => {
    const { data: v } = await supabase.from('vehicles').select('id, fleet_id, portal_user_id, vehicle_number, vehicle_type').eq('portal_user_id', user!.id).maybeSingle()
    const { data: coDriverRoutes } = await supabase
      .from('vehicle_routes')
      .select('id, origin, destination, origin_ur, destination_ur, departure_time, is_two_way, days_of_week, vehicle_id, route_duration_min, vehicles(fleet_id, vehicle_number, vehicle_type)')
      .eq('co_driver_portal_user_id', user!.id).eq('is_active', true)

    const myRoutes: MyRoute[] = []
    let myFleetId: string | null = (v as { fleet_id: string | null } | null)?.fleet_id ?? null

    if (v) {
      const { data: r } = await supabase.from('vehicle_routes')
        .select('id, origin, destination, origin_ur, destination_ur, departure_time, is_two_way, days_of_week, vehicle_id, route_duration_min')
        .eq('vehicle_id', (v as { id: string }).id).eq('is_active', true)
      for (const row of (r ?? []) as { id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; departure_time: string | null; is_two_way: boolean; days_of_week: number[]; vehicle_id: string; route_duration_min: number | null }[]) {
        myRoutes.push({
          ...row, vehicle_number: (v as { vehicle_number: string | null }).vehicle_number, vehicle_type: (v as { vehicle_type: string | null }).vehicle_type,
          fleet_id: myFleetId!, is_co_driver: false,
        })
      }
    }
    for (const row of (coDriverRoutes ?? []) as unknown as { id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; departure_time: string | null; is_two_way: boolean; days_of_week: number[]; vehicle_id: string; route_duration_min: number | null; vehicles: { fleet_id: string; vehicle_number: string | null; vehicle_type: string | null } | null }[]) {
      if (myRoutes.find((x) => x.id === row.id)) continue
      myFleetId = myFleetId ?? row.vehicles?.fleet_id ?? null
      myRoutes.push({
        id: row.id, origin: row.origin, destination: row.destination, origin_ur: row.origin_ur, destination_ur: row.destination_ur, departure_time: row.departure_time, is_two_way: row.is_two_way,
        days_of_week: row.days_of_week, vehicle_id: row.vehicle_id, vehicle_number: row.vehicles?.vehicle_number ?? null, vehicle_type: row.vehicles?.vehicle_type ?? null,
        fleet_id: row.vehicles?.fleet_id ?? '', is_co_driver: true, route_duration_min: row.route_duration_min,
      })
    }

    setRoutes(myRoutes)
    setFleetId(myFleetId)
    if (myRoutes.length === 0 && !v) {
      const { data: staffRow } = await supabase.from('fleet_staff').select('id').eq('portal_user_id', user!.id).maybeSingle()
      setIsDriverAccount(!!staffRow)
    }
    if (myRoutes.length > 0) {
      supabase.from('route_runs').select('route_id').in('route_id', myRoutes.map((r) => r.id)).is('ended_at', null)
        .then(({ data }) => setActiveRouteIds(new Set((data ?? []).map((row) => (row as { route_id: string }).route_id))))
    }
    if (requestedRouteId && myRoutes.find((r) => r.id === requestedRouteId)) { setRouteId(requestedRouteId); setTab('trip') }
    else if (myRoutes.length > 0 && !routeId) setRouteId(myRoutes[0].id)

    if (myFleetId) {
      const [{ data: ctrs }, { data: att }, { data: pay }, { data: ctx }] = await Promise.all([
        supabase.from('fleet_counters').select('id, name, name_ur, city, city_ur').eq('fleet_id', myFleetId),
        supabase.rpc('my_driver_attendance_status', { p_fleet_id: myFleetId }),
        supabase.rpc('my_driver_payroll', { p_fleet_id: myFleetId }),
        supabase.rpc('my_fleet_staff_context', { p_fleet_id: myFleetId }),
      ])
      setCounters((ctrs ?? []) as { id: string; name: string | null; name_ur: string | null; city: string; city_ur: string | null }[])
      setAttendance(att as AttendanceStatus | null)
      setPayroll(pay as Payroll | null)
      setMyCounterId((ctx as { counter_id: string | null } | null)?.counter_id ?? null)

      if (v) {
        // Round 6 live check, item 2 (money): fleet_vehicle_cash_
        // positions is deliberately owner/accountant-only (see its own
        // 1136/1156/1160/1213/1214/1225/1231/1233 lockdown history) --
        // calling it here as the driver raised a permission error the
        // frontend never checked, silently defaulting to ₨0 on screen
        // even when the driver was genuinely holding real cash. Mig
        // 1379's my_vehicle_cash_position() is inherently self-scoped
        // (no fleet-wide parameter at all), so it needs no such gate.
        const { data: cp } = await supabase.rpc('my_vehicle_cash_position')
        setCashInHand((cp as CashPosition | null)?.cash_in_hand_pkr ?? 0)
      }
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  useEffect(() => {
    const r = routes.find((x) => x.id === routeId)
    if (r && !r.is_two_way && direction !== 'outbound') setDirection('outbound')
  }, [routeId, routes]) // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    if (!routeId) { setStops([]); setRoutePath(null); setStaffedStopIds(new Set()); return }
    (async () => {
      const [{ data }, { data: vr }, { data: staffed }] = await Promise.all([
        supabase.from('route_stops')
          .select('id, label, label_ur, stop_order, counter_id, lat, lng, arrival_time, departure_time, fleet_counters(name, city, name_ur, city_ur)')
          .eq('route_id', routeId).order('stop_order'),
        supabase.from('vehicle_routes').select('route_path').eq('id', routeId).single(),
        supabase.rpc('route_staffed_stop_ids', { p_route_id: routeId }),
      ])
      setStaffedStopIds(new Set((staffed as string[] | null) ?? []))
      // Real gap found while building the alight/KPI features: this used
      // to only pull lat/lng through the stop's linked terminal, so any
      // stop without a counter_id (most of them) had no coordinates at
      // all here — route_stops.lat/lng (717) are real, NOT NULL columns
      // on every stop regardless of a terminal link; use those directly.
      const rows = ((data ?? []) as unknown as { id: string; label: string; label_ur: string | null; stop_order: number; counter_id: string | null; lat: number; lng: number; arrival_time: string | null; departure_time: string | null; fleet_counters: { name: string | null; city: string; name_ur: string | null; city_ur: string | null } | null }[])
        .map((r) => ({
          id: r.id, label: r.label, label_ur: r.label_ur, stop_order: r.stop_order, counter_id: r.counter_id,
          counter_name: r.fleet_counters?.name ?? null, counter_city: r.fleet_counters?.city ?? null,
          counter_name_ur: r.fleet_counters?.name_ur ?? null, counter_city_ur: r.fleet_counters?.city_ur ?? null,
          lat: r.lat, lng: r.lng,
          arrival_time: r.arrival_time, departure_time: r.departure_time,
        }))
      setStops(rows)
      setRoutePath((vr?.route_path as { lat: number; lng: number }[] | null) ?? null)
    })()
  }, [routeId]) // eslint-disable-line react-hooks/exhaustive-deps

  // Real gap found live: nothing on the driver's own screen ever pushed
  // GPS anywhere, even though the admin's Live Fleet Map (fleet_vehicle_
  // locations, 854) and route_live_locations have existed for a while —
  // a fleet driver's dot just never showed up because nobody called
  // ping_route_location (717). Same primitive RouteGroupPanel already
  // uses for village-carpool routes — reused here directly (deliberately
  // NOT the whole RouteGroupPanel, which my-vehicle/routes/page.tsx
  // explicitly excludes for fare_mode='terminal_zone' fleet routes,
  // since its chat/roster/wait-window machinery is for a different
  // booking system; the GPS-share/map primitives themselves are generic).
  // 944: real follow-up — "will everyone reach before the bus leaves"
  // was only ever answered with a binary checked-in flag, because
  // sharing only ever turned on once a run had already started.
  // route_live_locations/ping_route_location were never actually tied
  // to an active run (just route_id + sharing_location) — nothing
  // backend stopped pre-trip sharing except this one condition. Widened
  // to also share in a ±2h window around the scheduled departure, so
  // the admin gets a real live distance/ETA before departure instead of
  // nothing — bounded so a driver's phone isn't pinging GPS all day for
  // a 9pm departure. nowTick (already ticking every second elsewhere in
  // this file) keeps preTripActive fresh without re-firing the RPC
  // every tick — the effect only depends on the derived boolean itself.
  const preTripMinutes = minutesUntilDeparture(routes.find((r) => r.id === routeId)?.departure_time ?? null)
  const preTripActive = preTripMinutes != null && preTripMinutes <= 120 && preTripMinutes >= -120
  // L22: mirrors start_route_run's own "> 120 minutes early" rejection
  // (outbound only -- see the button site for why return isn't covered
  // here). Never true for a route with no departure_time, matching the
  // server's own IF v_route.departure_time IS NOT NULL guard.
  const tooEarlyToStart = direction === 'outbound' && preTripMinutes != null && preTripMinutes > 120
  useEffect(() => {
    if (!routeId) { setSharing(false); return }
    // Real bug found live 2026-11-26: this only ever checked that a run
    // had started, never that it had ALSO ended — so a driver's phone
    // kept pushing live GPS pings for the rest of the day after they'd
    // already tapped "End Trip."
    const runLive = !!chalan?.run_started_at && !chalan?.run_ended_at
    if (!runLive && !preTripActive) { setSharing(false); return }
    supabase.rpc('set_route_location_sharing', { p_route_id: routeId, p_on: true }).then(({ error }) => {
      if (!error) setSharing(true)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId, chalan?.run_started_at, chalan?.run_ended_at, preTripActive])

  const { error: geoError } = useLiveLocation({
    enabled: sharing,
    minIntervalMs: 12000,
    backgroundTitle: t('cm.liveShareNotifTitle'),
    backgroundMessage: t('cm.liveShareNotifBody'),
    onFix: async ({ lat, lng }) => {
      setMyLivePos({ lat, lng })
      // Client-side speed from consecutive fixes — the browser's own
      // GPS speed field is unreliable/often null on low-accuracy fixes,
      // so this derives km/h the same way the design's speed HUD wants
      // it, ignoring gaps too large (backgrounded tab) to mean anything.
      const now = Date.now()
      const last = lastFixRef.current
      if (last) {
        const dtSec = (now - last.t) / 1000
        if (dtSec >= 3 && dtSec <= 60) {
          const km = haversineKm(last, { lat, lng })
          setSpeedKph(Math.min(140, Math.round((km / dtSec) * 3600)))
        }
      }
      lastFixRef.current = { lat, lng, t: now }
      const { error } = await supabase.rpc('ping_route_location', { p_route_id: routeId, p_lat: lat, p_lng: lng })
      if (error) setSharing(false)
    },
  })

  // Onboard roster (938) — "who's on board right now, where are they
  // getting off." Same poll+realtime pattern as the catch-requests
  // card above, triggered by boarded_at changes, free-GPS alight
  // requests, and offloads (board_ride_bookings/mark_ride_booking_
  // alighted/request_mid_route_alight all fire from elsewhere, so this
  // can't rely on a local mutation alone).
  const loadOnboardRoster = async (rid: string) => {
    if (!rid) { setOnboardRoster([]); return }
    // H5, overnight order Dec 28: this never passed direction at all --
    // route_onboard_roster (1305) defaults to 'outbound', so a
    // return-leg trip always read 0 onboard regardless of who'd
    // actually boarded, while route_departure_chalan's own
    // Confirmed/Unconfirmed stat (called with the real direction a few
    // lines below) correctly reflected the return leg.
    const { data } = await supabase.rpc('route_onboard_roster', { p_route_id: rid, p_direction: direction })
    setOnboardRoster((data ?? []) as OnboardRow[])
  }
  const [collectingFareId, setCollectingFareId] = useState<string | null>(null)
  const markFareCollected = async (bookingId: string) => {
    setCollectingFareId(bookingId)
    const { error } = await supabase.rpc('mark_fare_collected_at_boarding', { p_booking_id: bookingId })
    setCollectingFareId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('dr.fareCollectedToast'))
    if (routeId) loadOnboardRoster(routeId)
  }
  useEffect(() => {
    if (!routeId) { setOnboardRoster([]); return }
    loadOnboardRoster(routeId)
    const interval = setInterval(() => loadOnboardRoster(routeId), 12000)
    const channel = supabase
      .channel(`drive_pending_requests:${user!.id}:alight`)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'portal_notifications', filter: `portal_user_id=eq.${user!.id}` },
        (payload) => {
          if ((payload.new as { event_type: string }).event_type === 'route_alight_request') loadOnboardRoster(routeId)
        })
      .subscribe()
    return () => { clearInterval(interval); supabase.removeChannel(channel) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId])

  // Trip-scoped chat (938) — scoped to route_id + today's travel date.
  const loadChat = async (rid: string) => {
    if (!rid) { setChatMessages([]); return }
    const { data } = await supabase.rpc('route_trip_chat_messages', { p_route_id: rid, p_travel_date: today() })
    setChatMessages((data ?? []) as ChatMessage[])
  }
  useEffect(() => {
    if (!routeId) { setChatMessages([]); return }
    loadChat(routeId)
    const channel = supabase
      .channel(`route_trip_chat:${routeId}:${today()}`)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'trip_group_messages', filter: `route_trip_route_id=eq.${routeId}` },
        () => loadChat(routeId))
      .subscribe()
    return () => { supabase.removeChannel(channel) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId])

  // Mid-route "catch" requests (check_catch_feasibility/place_ride_booking,
  // 850/859/920) already only let a rider request a pickup when they're
  // on this route's actual road and still ahead of the bus — that gate
  // is untouched. What was missing entirely was the driver side: before
  // 935, a catch booking confirmed itself instantly with zero driver
  // visibility on /portal/drive. route_today_ad_hoc_bookings already
  // returns every catch row (is_mid_route_catch, catch_lat/lng,
  // seat_accepted_at) — reused as-is, just filtered here to catch rows.
  const loadCatchRequests = async (rid: string) => {
    if (!rid) { setCatchRequests([]); return }
    const { data } = await supabase.rpc('route_today_ad_hoc_bookings', { p_route_id: rid })
    const rows = ((data ?? []) as CatchRequestRow[]).filter((r) => r.is_mid_route_catch)
    setCatchRequests(rows)
  }

  useEffect(() => {
    if (!routeId) { setCatchRequests([]); return }
    loadCatchRequests(routeId)
    const interval = setInterval(() => loadCatchRequests(routeId), 12000)
    // Real crash found live, confirmed via a connected device: this used
    // the exact same channel topic (`pending_requests:${user.id}`) as
    // PendingRequestOverlay.tsx, which the root layout.tsx mounts on
    // every page — Supabase's realtime client reuses a channel object
    // for a repeated topic, so this second `.on()` call landed on an
    // already-`.subscribe()`'d channel and threw ("cannot add
    // postgres_changes callbacks ... after subscribe()"), uncaught,
    // crashing the whole page before anything below it could render.
    // A distinct topic avoids the collision entirely.
    const channel = supabase
      .channel(`drive_pending_requests:${user!.id}`)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'portal_notifications', filter: `portal_user_id=eq.${user!.id}` },
        (payload) => {
          if ((payload.new as { event_type: string }).event_type === 'route_catch_request') loadCatchRequests(routeId)
        })
      .subscribe()
    return () => { clearInterval(interval); supabase.removeChannel(channel) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId])

  // Force the popup open the moment a genuinely NEW catch request shows
  // up (not already-seen), even if the driver had dismissed it for some
  // other reason — urgent, time-boxed, matches the auto-open-on-run-
  // start precedent above but keyed per-booking instead of per-run so
  // it doesn't re-trigger for a request already seen once.
  useEffect(() => {
    const pendingUnseen = catchRequests.filter((r) => !r.seat_accepted_at && !newCatchIdsRef.current.has(r.id))
    if (pendingUnseen.length === 0) return
    for (const r of pendingUnseen) newCatchIdsRef.current.add(r.id)
    setShowTripPopup(true)
  }, [catchRequests])

  useEffect(() => {
    const anyPending = catchRequests.some((r) => !r.seat_accepted_at)
    if (!anyPending) return
    const t = setInterval(() => setNowTick(Date.now()), 1000)
    return () => clearInterval(t)
  }, [catchRequests])

  const acceptCatch = async (id: string) => {
    setCatchActionId(id)
    const { error } = await supabase.rpc('accept_ride_booking_seat', { p_booking_id: id })
    setCatchActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.seatAcceptedToast'))
    loadCatchRequests(routeId)
    reload(routeId, direction)
  }
  const declineCatch = (id: string) => { setDeclineReasonInput(''); setDecliningReason({ kind: 'catch', id }) }
  const submitDeclineCatch = async (id: string, reason: string) => {
    setCatchActionId(id)
    const { error } = await supabase.rpc('decline_ride_booking_seat', { p_booking_id: id, p_reason: reason || null })
    setCatchActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.seatDeclinedToast'))
    loadCatchRequests(routeId)
  }

  // ─── Emergency / Vehicle Check / Safety & Incident / My Profile ────────
  const sendSosAlert = () => {
    if (!navigator.geolocation) { toast.error(t('dr.locationDeniedError')); return }
    setSendingAlert(true)
    navigator.geolocation.getCurrentPosition(
      async (pos) => {
        const { error } = await supabase.rpc('send_driver_sos_alert', { p_lat: pos.coords.latitude, p_lng: pos.coords.longitude })
        setSendingAlert(false)
        if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
        toast.success(t('dr.sosAlertSentToast'))
      },
      () => { setSendingAlert(false); toast.error(t('dr.locationDeniedError')) },
      { enableHighAccuracy: true, timeout: 15000 },
    )
  }

  useEffect(() => {
    if (!showVehicleCheck) return
    setInspectionTyresStatus('not_checked'); setInspectionLightsStatus('not_checked'); setInspectionBrakesStatus('not_checked')
    setInspectionMirrorsStatus('not_checked'); setInspectionDocumentsStatus('not_checked'); setInspectionFuelPct('50'); setInspectionFuelTouched(false); setInspectionRemarks('')
    const vehicleId = routes.find((r) => r.id === routeId)?.vehicle_id
    if (!vehicleId) return
    supabase.rpc('latest_vehicle_inspection', { p_vehicle_id: vehicleId }).then(({ data }) => {
      const d = data as { created_at: string; tyres_status: CheckStatus; lights_status: CheckStatus; brakes_status: CheckStatus; mirrors_status: CheckStatus; documents_status: CheckStatus } | null
      if (!d) { setLastInspection(null); return }
      const statuses = [d.tyres_status, d.lights_status, d.brakes_status, d.mirrors_status, d.documents_status]
      const state = statuses.includes('fail') ? 'failed' : statuses.includes('not_checked') ? 'incomplete' : 'passed'
      setLastInspection({ created_at: d.created_at, state })
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [showVehicleCheck])

  // Part E Stage E3, D5.1: same pass/fail read start_route_run (1362)
  // itself does server-side -- "found today AND every item passed" --
  // computed as soon as a route is picked, not lazily inside the
  // Vehicle Check sheet like the effect above, so the duty card's own
  // button can show "گاڑی چیک کریں" before a tap ever reaches the
  // server-side block.
  useEffect(() => {
    const vehicleId = routes.find((r) => r.id === routeId)?.vehicle_id
    if (!vehicleId) { setVehicleCheckPassedToday(false); return }
    let cancelled = false
    supabase.rpc('latest_vehicle_inspection', { p_vehicle_id: vehicleId }).then(({ data }) => {
      if (cancelled) return
      const d = data as { created_at: string; tyres_ok: boolean; lights_ok: boolean; brakes_ok: boolean; mirrors_ok: boolean; documents_ok: boolean } | null
      const isToday = !!d && new Date(d.created_at).toLocaleDateString('en-CA', { timeZone: 'Asia/Karachi' }) === pktToday()
      setVehicleCheckPassedToday(isToday && !!d.tyres_ok && !!d.lights_ok && !!d.brakes_ok && !!d.mirrors_ok && !!d.documents_ok)
    })
    return () => { cancelled = true }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId, routes, showVehicleCheck])

  const submitVehicleInspection = async () => {
    const vehicleId = routes.find((r) => r.id === routeId)?.vehicle_id
    if (!vehicleId) return
    setSubmittingInspection(true)
    const { error } = await supabase.rpc('submit_vehicle_inspection', {
      p_vehicle_id: vehicleId, p_tyres_ok: inspectionTyresStatus === 'pass', p_lights_ok: inspectionLightsStatus === 'pass', p_brakes_ok: inspectionBrakesStatus === 'pass',
      p_mirrors_ok: inspectionMirrorsStatus === 'pass', p_documents_ok: inspectionDocumentsStatus === 'pass',
      p_tyres_status: inspectionTyresStatus, p_lights_status: inspectionLightsStatus, p_brakes_status: inspectionBrakesStatus,
      p_mirrors_status: inspectionMirrorsStatus, p_documents_status: inspectionDocumentsStatus,
      p_fuel_level_pct: inspectionFuelTouched ? Number(inspectionFuelPct) : null, p_remarks: inspectionRemarks.trim() || null,
    })
    setSubmittingInspection(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('dr.inspectionSubmittedToast'))
    setShowVehicleCheck(false)
  }

  const reportVehicleIncident = async () => {
    const vehicleId = routes.find((r) => r.id === routeId)?.vehicle_id
    if (!vehicleId) return
    if (!incidentType) { toast.error(t('dr.pickIncidentTypeError')); return }
    if (!incidentDescription.trim() && !incidentPhotoUrl) { toast.error(t('dr.incidentFieldsRequiredError')); return }
    setSubmittingIncident(true)
    const { error } = await supabase.rpc('report_vehicle_incident', {
      p_vehicle_id: vehicleId, p_incident_type: incidentType, p_description: incidentDescription.trim() || null, p_photo_url: incidentPhotoUrl || null,
    })
    setSubmittingIncident(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('dr.incidentReportedToast'))
    setIncidentDescription(''); setIncidentPhotoUrl(''); setIncidentType('')
    setShowSafetyIncident(false)
  }

  useEffect(() => {
    if (!showProfile || profileSection !== 'trips' || routes.length === 0) return
    supabase.from('route_runs').select('route_id, started_at, ended_at, vehicle_routes(origin, destination, origin_ur, destination_ur)')
      .in('route_id', routes.map((r) => r.id)).not('ended_at', 'is', null).order('started_at', { ascending: false }).limit(20)
      .then(({ data }) => {
        setTripHistory(((data ?? []) as unknown as { route_id: string; started_at: string; ended_at: string | null; vehicle_routes: { origin: string; destination: string; origin_ur: string | null; destination_ur: string | null } | null }[])
          .map((row) => ({ route_id: row.route_id, origin: row.vehicle_routes?.origin ?? '', destination: row.vehicle_routes?.destination ?? '', origin_ur: row.vehicle_routes?.origin_ur ?? null, destination_ur: row.vehicle_routes?.destination_ur ?? null, started_at: row.started_at, ended_at: row.ended_at })))
      })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [showProfile, profileSection])

  useEffect(() => {
    if (!showProfile || profileSection !== 'documents' || !user) return
    supabase.from('vehicle_registration_requests').select('license_front_url, license_back_url, vehicle_doc_url, driver_photo_url')
      .eq('portal_user_id', user.id).order('created_at', { ascending: false }).limit(1).maybeSingle()
      .then(({ data }) => setMyDocuments(data as { license_front_url: string | null; license_back_url: string | null; vehicle_doc_url: string | null; driver_photo_url: string | null } | null))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [showProfile, profileSection])

  const handleDriverLogout = async () => {
    await supabase.auth.signOut()
    window.location.href = '/portal/login'
  }

  // Offload a specific onboard rider — the real gap this whole card was
  // built to close (938): works identically for a formal-stop proximity
  // alert or a free-GPS alight request, since both just end with
  // "they're off now."
  const offloadRider = async (row: OnboardRow) => {
    setOffloadActionId(row.id)
    const { error } = await supabase.rpc('mark_ride_booking_alighted', { p_booking_id: row.id, p_source: row.source === 'manual' ? 'manual' : 'ride_booking' })
    setOffloadActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('dr.riderOffloadedToast'))
    loadOnboardRoster(routeId)
  }
  const declineAlightRequest = (row: OnboardRow) => { setDeclineReasonInput(''); setDecliningReason({ kind: 'alight', id: row.id }) }
  const submitDeclineAlightRequest = async (id: string, reason: string) => {
    setOffloadActionId(id)
    const { error } = await supabase.rpc('decline_mid_route_alight_request', { p_booking_id: id, p_reason: reason || null })
    setOffloadActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('dr.alightRequestDeclinedToast'))
    loadOnboardRoster(routeId)
  }

  const sendChat = async (override?: string) => {
    const body = (override ?? chatInput).trim()
    if (!body || !routeId) return
    setChatSending(true)
    const { error } = await supabase.rpc('send_route_trip_message', { p_route_id: routeId, p_travel_date: today(), p_body: body })
    setChatSending(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    if (!override) setChatInput('')
    loadChat(routeId)
  }

  const startRoute = async (reason?: string) => {
    if (!routeId) return
    if (!reason && routeLateness?.state === 'ghost_delayed') {
      setLateStartReasonInput(''); setShowLateStartForm(true); return
    }
    setStartingRoute(true)
    const { error } = await supabase.rpc('start_route_run', { p_route_id: routeId, p_direction: direction, p_delay_reason: reason ?? null })
    setStartingRoute(false)
    if (error) {
      // Defensive fallback — routeLateness may not have loaded yet (it's
      // its own separate fetch), so the server's own grace check is the
      // real source of truth; this just catches that same case reactively.
      if (!reason && /enter a reason before starting/i.test(error.message ?? '')) { setLateStartReasonInput(''); setShowLateStartForm(true); return }
      toast.error(friendlyError(error, undefined, isUrdu)); return
    }
    setShowLateStartForm(false)
    toast.success(t('dr.routeStartedToast'))
    reload(routeId, direction)
  }

  // Fix-list, 2026-12-22: "ending a trip shows only a plain browser
  // 'are you sure' box -- show a proper end-trip screen with passengers
  // carried, cash collected and the stop challan." window.confirm() gave
  // no context at all (and can't be styled/localized properly); the
  // sheet below reuses data already loaded on this page (chalan,
  // onboardRoster, masterChallan) rather than fetching anything new.
  const endTripNow = async () => {
    setShowEndTripConfirm(false)
    setEndingTrip(true)
    const { error } = await supabase.rpc('end_route_run', { p_route_id: routeId })
    setEndingTrip(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('dr.tripEndedToast'))
    setShowTripPopup(false)
    notifyTripEnded()
    reload(routeId, direction)
  }

  // Real ask: "driver will always get a job on floating button" — the
  // live trip view opens on its own the moment a run goes active (once
  // per run, via the ref guard), matching the always-visible pattern
  // DriverShuffleFloatingButton already uses for the shuffle status. A
  // driver can still close it and reopen later from the floating button.
  useEffect(() => {
    // Real bug found live 2026-11-26: a run that already ended today
    // kept auto-reopening the full live-trip popup on every fresh page
    // load, because this only ever checked run_started_at.
    if (!chalan?.run_started_at || chalan?.run_ended_at || autoOpenedRunRef.current === chalan.run_started_at) return
    autoOpenedRunRef.current = chalan.run_started_at
    setShowTripPopup(true)
  }, [chalan?.run_started_at, chalan?.run_ended_at])

  // A van-kind vehicle requires explicit seat numbers on every booking
  // (record_manual_booking, 926) — real gap found live: the walk-up
  // form had no seat picker at all, so a sale on a van always rejected
  // with "Pick exactly 1 seat(s)." Rather than make a driver browse a
  // seat map mid-route, auto-assign the next free seat number.
  useEffect(() => {
    const r = routes.find((x) => x.id === routeId)
    if (!r) { setVehicleSeating(null); return }
    (async () => {
      // A2, Dec 29 fix order: this used to be two raw .from('vehicles')/
      // .from('vehicle_categories') selects -- authenticated has no
      // GRANT SELECT on either table at all (see migration 1336's
      // header), so both 403'd for every driver account, vehicleSeating
      // stayed null, and the auto-assign-next-free-seat logic below
      // never ran -- a walk-up sale on a van-kind vehicle always hit
      // "Pick exactly 1 seat(s)." Same curated RPC fleet/bookings'
      // counter sale form now uses (migration 1337).
      const { data } = await supabase.rpc('vehicle_seating_profile', { p_vehicle_ids: [r.vehicle_id] })
      const v = ((data as { total_seats: number; is_van_kind: boolean }[] | null) ?? [])[0] ?? null
      setVehicleSeating(v ? { totalSeats: v.total_seats, isVanKind: v.is_van_kind } : null)
    })()
  }, [routeId, routes]) // eslint-disable-line react-hooks/exhaustive-deps

  // 3.6, Dec 24 review: quote the route's usual fare for a seat bought
  // from wherever the driver currently is (selectedStopKey) through to
  // the route's last stop, same RPC fleet/bookings' own counter-sale
  // form already relies on. A route with no stops configured (fixed
  // fare_mode, most of them) just quotes its flat fare_per_seat_pkr --
  // route_fare_quote ignores both stop ids for that mode.
  useEffect(() => {
    if (!routeId) { setWalkupSuggestedAmount(null); return }
    const seats = Number(walkupSeats) || 1
    const boardStopId = isOriginSelected ? null : selectedStopKey
    const alightStopId = stops.length > 0 ? stops[stops.length - 1].id : null
    supabase.rpc('route_fare_quote', { p_route_id: routeId, p_board_stop_id: boardStopId, p_alight_stop_id: alightStopId, p_seats: seats, p_is_round_trip: false })
      .then(({ data, error }) => {
        const total = !error ? (data as { total_pkr: number } | null)?.total_pkr ?? null : null
        setWalkupSuggestedAmount(total)
        if (total != null && !walkupAmountTouched) { setWalkupAmount(String(total)); setWalkupOverrideReason('') }
      })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId, walkupSeats, selectedStopKey, stops])

  const reload = async (rid: string, dir: Direction) => {
    if (!rid) return
    setLoadingChalan(true)
    const [chalanRes, masterRes] = await Promise.all([
      supabase.rpc('route_departure_chalan', { p_route_id: rid, p_travel_date: today(), p_direction: dir }),
      supabase.rpc('route_master_trip_challan', { p_route_id: rid, p_travel_date: today(), p_direction: dir }),
    ])
    setLoadingChalan(false)
    if (chalanRes.error) toast.error(friendlyError(chalanRes.error, undefined, isUrdu)); else setChalan(chalanRes.data as Chalan)
    if (masterRes.error) toast.error(friendlyError(masterRes.error, undefined, isUrdu)); else setMasterChallan(masterRes.data as MasterChallan)
  }

  useEffect(() => { if (routeId) reload(routeId, direction) }, [routeId, direction]) // eslint-disable-line react-hooks/exhaustive-deps

  // Same stake preview RouteGroupPanel already shows before its own
  // start button — fetched fresh whenever the route/direction changes
  // while no run is active yet, so a changed balance is never stale.
  // Reads `routes` directly rather than the later `currentRoute` const
  // below (computed after an early return earlier in this component, so
  // out of reach for a hook, which must never run conditionally).
  useEffect(() => {
    const vehicleId = routes.find((r) => r.id === routeId)?.vehicle_id
    if (!vehicleId || (chalan?.run_started_at && !chalan?.run_ended_at)) { setStartStakeInfo(null); return }
    supabase.rpc('vehicle_ride_stake_info', { p_vehicle_id: vehicleId }).then(({ data: s }) => setStartStakeInfo(s ?? null))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId, routes, chalan?.run_started_at, chalan?.run_ended_at])

  const checkNeedsSecondDriver = async (rId: string): Promise<boolean> => {
    const [{ data: requires }, { data: coDriver }] = await Promise.all([
      supabase.rpc('route_requires_second_driver', { p_route_id: rId }),
      supabase.rpc('effective_route_co_driver', { p_route_id: rId, p_date: pktToday() }),
    ])
    if (!requires) return false
    const co = (Array.isArray(coDriver) ? coDriver[0] : coDriver) as { fleet_staff_id: string | null; via: string | null } | null
    // Dec 29 second retest item 2/9: a "default" co-driver who's
    // actually driving another bus the same day used to still pass
    // this check -- start_route_run's own gate (1362) now catches
    // it server-side, but this notice stayed silent, so the button
    // read as enabled right up until the real RPC call rejected it.
    if (!co?.fleet_staff_id) return true
    if (co.via === 'default') {
      const { data: violates } = await supabase.rpc('route_day_has_rest_violation', { p_route_id: rId, p_date: pktToday(), p_fleet_staff_id: co.fleet_staff_id })
      return !!violates
    }
    return false
  }

  // Part E Stage E3, D5.1: richer status for the duty card's own
  // display -- effective_route_co_driver (1355) already distinguishes
  // "no co-driver found at all" (via = 'needs_cover'/'no_driver',
  // fleet_staff_id null) from "found, but resting today" (via =
  // 'default' + a rest violation). Calls notify_owner_no_second_driver
  // (1405) once per route/day the first time the "not found" state is
  // actually shown, so the owner learns about the gap instead of only
  // the driver seeing an empty status.
  const getSecondDriverStatus = async (rId: string) => {
    const { data: requires } = await supabase.rpc('route_requires_second_driver', { p_route_id: rId })
    if (!requires) return null
    const { data: coDriver } = await supabase.rpc('effective_route_co_driver', { p_route_id: rId, p_date: pktToday() })
    const co = (Array.isArray(coDriver) ? coDriver[0] : coDriver) as { fleet_staff_id: string | null; driver_name: string | null; via: string | null } | null
    if (!co?.fleet_staff_id) {
      const key = `${rId}:${pktToday()}`
      if (notifiedNoSecondDriverRef.current !== key) {
        notifiedNoSecondDriverRef.current = key
        supabase.rpc('notify_owner_no_second_driver', { p_route_id: rId, p_date: pktToday() })
      }
      return { coDriverName: null, available: false }
    }
    if (co.via === 'default') {
      const { data: violates } = await supabase.rpc('route_day_has_rest_violation', { p_route_id: rId, p_date: pktToday(), p_fleet_staff_id: co.fleet_staff_id })
      return { coDriverName: co.driver_name, available: !violates }
    }
    return { coDriverName: co.driver_name, available: true }
  }

  const renderSecondDriverStatus = (status: { coDriverName: string | null; available: boolean } | null) => {
    if (!status) return null
    if (status.coDriverName === null) {
      return <p className="font-sans text-[11px] font-bold text-[#b91c1c] bg-[#FEF2F2] rounded-lg px-2.5 py-1.5 text-center">{t('dr.secondDriverNotFoundLabel')}</p>
    }
    if (!status.available) {
      return <p className="font-sans text-[11px] font-bold text-[#b45309] bg-[#FFFBEB] rounded-lg px-2.5 py-1.5 text-center">{t('dr.secondDriverRestViolationLabel').replace('{name}', status.coDriverName)}</p>
    }
    return <p className="font-sans text-[11px] font-bold text-[#166534] bg-[#F0FDF4] rounded-lg px-2.5 py-1.5 text-center">{t('dr.secondDriverAvailableLabel').replace('{name}', status.coDriverName)}</p>
  }

  useEffect(() => {
    if (!routeId) { setSecondDriverStatus(null); return }
    let cancelled = false
    getSecondDriverStatus(routeId).then((status) => { if (!cancelled) setSecondDriverStatus(status) })
    return () => { cancelled = true }
  }, [routeId]) // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    if (!routeId) { setNeedsSecondDriver(false); return }
    let cancelled = false
    checkNeedsSecondDriver(routeId).then((needs) => { if (!cancelled) setNeedsSecondDriver(needs) })
    return () => { cancelled = true }
  }, [routeId]) // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    let cancelled = false
    Promise.all(routes.map(async (r) => [r.id, await getSecondDriverStatus(r.id)] as const)).then((pairs) => {
      if (!cancelled) setHomeSecondDriverWarnings(Object.fromEntries(pairs))
    })
    return () => { cancelled = true }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routes])

  // Retest 1.3: only today's actually-scheduled leg should be the
  // default view -- applied once per route load so it doesn't fight a
  // driver who then taps the other direction's own tab. fleet_vehicle_
  // schedule is one row per VEHICLE (not per leg), but scheduled_
  // direction_today is still the right source for this one-time pick.
  useEffect(() => {
    if (!fleetId || !routeId) return
    supabase.rpc('fleet_vehicle_schedule', { p_fleet_id: fleetId }).then(({ data }) => {
      const row = (data as { route_id: string; scheduled_direction_today: Direction | null }[] | null)?.find((r) => r.route_id === routeId)
      if (row?.scheduled_direction_today && scheduledDirectionAppliedRef.current !== routeId) {
        scheduledDirectionAppliedRef.current = routeId
        setDirection(row.scheduled_direction_today)
      }
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [fleetId, routeId])

  // 2.5, Dec 24 review: "the 2 PM trip still offered start trip at 7:30
  // PM" -- this screen never showed how late a not-yet-started trip
  // already was, or that it had been marked not run.
  //
  // Round 6 live check, item 3: this used to read fleet_vehicle_
  // schedule's own per-VEHICLE row regardless of which tab (direction)
  // was open -- a two-way route's return tab showed the outbound leg's
  // own delay/not-run state (confirmed live: QA-COA-03's return tab
  // showed the outbound's "7h45m late" on a day the return doesn't even
  // run). route_direction_lateness (mig 1381) is scoped to one leg,
  // re-fetched on every direction switch below.
  useEffect(() => {
    if (!routeId || (chalan?.run_started_at && !chalan?.run_ended_at)) { setRouteLateness(null); return }
    supabase.rpc('route_direction_lateness', { p_route_id: routeId, p_direction: direction }).then(({ data }) => {
      setRouteLateness(data as { state: string; delay_minutes: number | null; not_run_reason: string | null; not_run_reason_ur: string | null } | null)
    })
  }, [routeId, direction, chalan?.run_started_at, chalan?.run_ended_at])

  // ─── Attendance ─────────────────────────────────────────────────────
  const doCheckIn = () => {
    if (!navigator.geolocation) { toast.error(t('dr.locationDeniedError')); return }
    setCheckingAttendance(true)
    navigator.geolocation.getCurrentPosition(
      async (pos) => {
        const { error } = await supabase.rpc('driver_check_in', { p_lat: pos.coords.latitude, p_lng: pos.coords.longitude })
        setCheckingAttendance(false)
        if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
        toast.success(t('dr.checkedInToast'))
        load()
      },
      () => { setCheckingAttendance(false); toast.error(t('dr.locationDeniedError')) },
      { enableHighAccuracy: true, timeout: 15000 },
    )
  }
  const doCheckOut = async () => {
    setCheckingAttendance(true)
    const { error } = await supabase.rpc('driver_check_out')
    setCheckingAttendance(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('dr.checkedOutToast'))
    load()
  }

  // ─── Trip ops (ported from Chalan's terminal desk, scoped to my route) ──
  const sequencedStops = direction === 'return' ? [...stops].reverse() : stops
  const isLockedToOwnTerminal = !!myCounterId
  const stopOptions: { key: string; label: string; counterId: string | null }[] = [
    { key: 'origin', label: `${t('mv.originStopOption')} · ${chalan ? cityFrom(chalan) : ''}`, counterId: null },
    ...sequencedStops.map((s) => ({ key: s.id, label: stopDisplayLabel(s, t, isUrdu), counterId: s.counter_id })),
  ]
  // Real gap raised by the user: this dropdown used to list every stop on
  // the route flatly — ones already closed today, and ones that have
  // their own dedicated terminal staff (that's staff-only territory;
  // close_route_stop_challan now rejects a driver there too, enforced
  // server-side via driver_blocked_from_staffed_counter, 936/937 — this
  // is just the matching UI declutter, not the only guard).
  const closedStopKeys = new Set((masterChallan?.stop_challans ?? []).map((sc) => sc.stop_id ?? 'origin'))
  const nextStopKey = chalan && chalan.next_stops.length > 0
    ? sequencedStops.find((s) => s.label === chalan.next_stops[0].label)?.id ?? null
    : null
  const visibleStopOptions = stopOptions
    .filter((o) => !isLockedToOwnTerminal || o.counterId === myCounterId)
    .filter((o) => !closedStopKeys.has(o.key))
    .filter((o) => o.counterId === myCounterId || !staffedStopIds.has(o.key))

  useEffect(() => {
    if (visibleStopOptions.length === 0) return
    if (visibleStopOptions.find((o) => o.key === selectedStopKey)) return
    setSelectedStopKey((visibleStopOptions.find((o) => o.key === nextStopKey) ?? visibleStopOptions[0]).key)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [stops, myCounterId, masterChallan, chalan, staffedStopIds])

  const isOriginSelected = selectedStopKey === 'origin'
  const selectedStop = isOriginSelected ? null : stops.find((s) => s.id === selectedStopKey) ?? null
  const deskQueue: Passenger[] = !chalan ? [] : isOriginSelected ? chalan.onboard_now : (chalan.next_stops.find((g) => g.label === selectedStop?.label)?.passengers ?? [])
  const alreadyClosed = !!masterChallan?.stop_challans.find((sc) => (sc.stop_id ?? null) === (isOriginSelected ? null : selectedStopKey))

  const openBoardingLuggage = (p: Passenger) => { setBoardingFor(p.id); setSuitcases(0); setSmallBags(0); setHandCarry(0) }

  // Part E Stage E3, D5.3: "'سکین کریں' button at the top (same
  // scanner as S-3)." fleet_search_bookings (true-latest: 1364)
  // already allows any fleet_staff row, including role = 'driver'
  // (confirmed by direct read of its own auth check) -- same RPC
  // fleet/bookings/page.tsx's own scan-to-board flow already calls,
  // scoped here to the driver's current route. The id+source pair it
  // returns is the same pair route_departure_chalan's own Passenger
  // rows carry, so a match can go straight into the existing luggage-
  // then-board flow instead of a second, separate board path.
  const [showScanner, setShowScanner] = useState(false)
  const [scanLoading, setScanLoading] = useState(false)
  const handleScan = async (code: string) => {
    setShowScanner(false)
    if (navigator.vibrate) navigator.vibrate(80)
    if (!fleetId || !routeId || !chalan) return
    setScanLoading(true)
    const { data, error } = await supabase.rpc('fleet_search_bookings', {
      p_fleet_id: fleetId, p_query: code, p_travel_date: null, p_status: 'all', p_route_id: routeId, p_counter_id: null, p_this_month: false,
    })
    setScanLoading(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    const rows = (data ?? []) as { id: string; source: 'manual' | 'app'; ticket_no: string | null }[]
    const exact = rows.find((r) => r.ticket_no === code) ?? rows[0]
    if (!exact) { toast.error(t('dr.scanNotFoundHint')); return }
    const originMatch = chalan.onboard_now.find((p) => p.id === exact.id && p.source === exact.source)
    if (originMatch) {
      if (originMatch.boarded_at) { toast.error(t('dr.scanAlreadyBoardedHint')); return }
      setSelectedStopKey('origin'); openBoardingLuggage(originMatch); return
    }
    for (const group of chalan.next_stops) {
      const m = group.passengers.find((p) => p.id === exact.id && p.source === exact.source)
      if (m) {
        if (m.boarded_at) { toast.error(t('dr.scanAlreadyBoardedHint')); return }
        const stop = stops.find((s) => s.label === group.label)
        if (stop) setSelectedStopKey(stop.id)
        openBoardingLuggage(m)
        return
      }
    }
    toast.error(t('dr.scanNotFoundHint'))
  }

  const confirmBoarding = async (p: Passenger) => {
    const parts: string[] = []
    if (suitcases > 0) parts.push(`${suitcases} ${t('mv.suitcasesLabel')}`)
    if (smallBags > 0) parts.push(`${smallBags} ${t('mv.smallBagsLabel')}`)
    if (handCarry > 0) parts.push(`${handCarry} ${t('mv.handCarryLabel')}`)
    const luggageNote = parts.length > 0 ? parts.join(', ') : null
    setBusyId(p.id)
    // Real gap found live, 2026-12-22: this desk's board action only ever
    // called board_manual_ticket (walk-up sales only) -- an online
    // ('app'-source) booking's row rendered with a status pill but no
    // action at all, since the buttons below were gated to source ===
    // 'manual'. board_ride_bookings is the matching RPC for an app
    // booking; it also implicitly posts the commission for a still-
    // 'announced' seat (same thing confirm_ride_booking does elsewhere),
    // so one tap here does both steps -- no separate "Confirm" action
    // needed at this desk.
    const { error } = p.source === 'app'
      ? await supabase.rpc('board_ride_bookings', { p_booking_ids: [p.id], p_luggage_note: luggageNote })
      : await supabase.rpc('board_manual_ticket', { p_id: p.id, p_luggage_note: luggageNote })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.passengerBoardedToast'))
    setBoardingFor(null)
    reload(routeId, direction)
  }

  // Retest 2.9, Dec 28: H3 converted the instant-fire actions it was
  // scoped to, but this one was still a bare browser confirm().
  const [pendingNoShow, setPendingNoShow] = useState<Passenger | null>(null)
  const noShowPassenger = async (p: Passenger) => {
    setBusyId(p.id)
    // mark_ride_booking_no_show (1128) is the online-booking counterpart
    // to mark_manual_ticket_no_show -- added so this button, which used
    // to only render for source === 'manual', can now also cover an
    // 'app'-source row.
    const { error } = p.source === 'app'
      ? await supabase.rpc('mark_ride_booking_no_show', { p_booking_id: p.id, p_reason: t('mv.noShowReason') })
      : await supabase.rpc('mark_manual_ticket_no_show', { p_id: p.id, p_reason: t('mv.noShowReason') })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.passengerNoShowToast'))
    reload(routeId, direction)
  }
  const confirmNoShow = async () => {
    if (!pendingNoShow) return
    await noShowPassenger(pendingNoShow)
    setPendingNoShow(null)
  }

  const alightPassenger = async (p: Passenger) => {
    setBusyId(p.id)
    const { error } = p.source === 'app'
      ? await supabase.rpc('mark_ride_booking_alighted', { p_booking_id: p.id, p_source: 'ride_booking' })
      : await supabase.rpc('mark_manual_ticket_alighted', { p_id: p.id })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.passengerAlightedToast'))
    reload(routeId, direction)
  }

  const closeStop = async () => {
    if (!routeId) return
    if (!confirm(t('mv.confirmCloseStopHint'))) return
    setClosing(true)
    const { error } = await supabase.rpc('close_route_stop_challan', {
      p_route_id: routeId, p_travel_date: today(), p_direction: direction,
      p_stop_id: isOriginSelected ? null : selectedStopKey,
      p_driver_advance_pkr: Number(advanceInput || 0), p_other_cash_pkr: Number(otherCashInput || 0), p_note: stopNoteInput.trim() || null,
    })
    setClosing(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.stopChallanCreatedToast'))
    setAdvanceInput('0'); setOtherCashInput('0'); setStopNoteInput('')
    reload(routeId, direction)
  }

  const recordWalkup = async () => {
    if (!routeId || !walkupName.trim() || !walkupAmount) { toast.error(t('mv.walkupFieldsRequiredError')); return }
    const seats = Number(walkupSeats) || 1
    let seatNumbers: number[] | undefined
    if (vehicleSeating?.isVanKind) {
      const { data: taken } = await supabase.rpc('route_seat_status', { p_route_id: routeId, p_travel_date: today(), p_direction: direction })
      const takenSet = new Set((taken as number[]) ?? [])
      const free: number[] = []
      for (let n = 1; n <= vehicleSeating.totalSeats && free.length < seats; n++) if (!takenSet.has(n)) free.push(n)
      if (free.length < seats) { toast.error(t('mv.pickASeatError')); return }
      seatNumbers = free
    }
    setSavingWalkup(true)
    // Real gap found live: this always sold from the origin (board_stop_id
    // omitted = NULL = implicit origin), which record_manual_booking (926)
    // locks once the bus has departed today — exactly the case for a
    // driver selling a seat mid-route. Pass the currently selected stop
    // desk terminal so a walk-up sale boards where the driver actually is.
    //
    // Real bug reported live, 2026-12-03: this always called
    // record_manual_booking regardless of the Outbound/Return tab above
    // (direction) — record_manual_booking has no direction parameter at
    // all, so every walk-up sale landed as 'outbound' (manual_ride_
    // bookings' own column default, 918) even while Return/Wapsi was
    // selected. That's exactly why a passenger added on the wapsi leg
    // then showed up on the departure manifest instead. fleet/bookings'
    // counter-sale screen already branched on direction correctly —
    // this walk-up form just never did.
    // record_manual_return_booking has no p_alight_stop_id param --
    // only attach that for the outbound RPC, which does. It got its
    // own p_override_reason param in the Dec 27 fix order (M3), so
    // that one's now sent on both branches.
    const baseParams = {
      p_route_id: routeId, p_travel_date: today(), p_seats: seats,
      p_passenger_name: walkupName, p_passenger_mobile: walkupMobile.trim() || null,
      p_total_amount_pkr: Number(walkupAmount), p_payment_method: 'cash',
      p_board_stop_id: isOriginSelected ? null : selectedStopKey, p_seat_numbers: seatNumbers,
      p_override_reason: walkupOverrideReason.trim() || null,
      p_passengers: Array.from({ length: seats }, (_, i) => ({ gender: walkupGenders[i] || null, is_free_child: false })),
    }
    const { error } = direction === 'return'
      ? await supabase.rpc('record_manual_return_booking', baseParams)
      : await supabase.rpc('record_manual_booking', {
          ...baseParams,
          p_alight_stop_id: walkupAlightStopId || (stops.length > 0 ? stops[stops.length - 1].id : null),
        })
    setSavingWalkup(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.walkupRecordedToast'))
    setWalkupName(''); setWalkupMobile(''); setWalkupSeats('1'); setWalkupAmount(''); setWalkupAmountTouched(false); setWalkupOverrideReason(''); setWalkupGenders(['']); setWalkupAlightStopId('')
    reload(routeId, direction)
  }

  const submitHandover = async () => {
    const amt = Number(handoverAmount || 0)
    if (!amt || amt <= 0) { toast.error(t('mv.enterRealAmountError')); return }
    // L23, Dec 27 fix order: this used to let p_received_by_counter_id
    // go through as null, so a handover never needed anyone on the
    // receiving end -- an unreconcilable cash record. Required client-
    // side now too, matching submit_route_driver_handover's own new check.
    if (!handoverCounterId) { toast.error(t('mv.pickHandoverCounterError')); return }
    setSubmittingHandover(true)
    const { error } = await supabase.rpc('submit_route_driver_handover', {
      p_route_id: routeId, p_travel_date: today(), p_direction: direction,
      p_amount_pkr: amt, p_received_by_counter_id: handoverCounterId || null, p_note: handoverNote.trim() || null,
    })
    setSubmittingHandover(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('dr.handoverSubmittedToast'))
    setHandoverAmount(''); setHandoverCounterId(''); setHandoverNote('')
    reload(routeId, direction)
  }

  const sendDispute = async () => {
    if (!disputeNote.trim()) { toast.error(t('dr.queryRequiredError')); return }
    setSendingDispute(true)
    const { error } = await supabase.rpc('raise_payroll_dispute', { p_fleet_id: fleetId, p_note: disputeNote.trim() })
    setSendingDispute(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('dr.querySentToast'))
    setDisputeNote('')
  }

  const renderDeskRow = (p: Passenger) => {
    const boarded = !!p.boarded_at
    const alighted = !!p.dropped_off_at
    const noShow = p.status === 'no_show'
    const isBoardingThis = boardingFor === p.id
    return (
      <div key={`${p.source}-${p.id}`} className="px-3.5 py-2.5">
        <div className="flex items-center justify-between gap-2">
          <div className="min-w-0">
            <p className="font-sans text-[12.5px] font-semibold text-[#1e293b] truncate">{p.passenger_name}{p.passenger_mobile ? ` · ${p.passenger_mobile}` : ''}</p>
            <p className="font-sans text-[10.5px] text-[#94a3b8]">{p.seats} {t('mv.seatsSuffix')}</p>
          </div>
          <FleetStatusPill tone={noShow ? 'red' : alighted ? 'gray' : boarded ? 'green' : 'amber'}>
            {noShow ? t('mv.noShowLabel') : alighted ? t('mv.alightedLabel') : boarded ? t('mv.boardedLabel') : t('mv.awaitingBoardingLabel')}
          </FleetStatusPill>
        </div>
        {!noShow && (
          isBoardingThis ? (
            <div className="mt-2 pt-2 border-t border-[#f1f5f9] flex flex-col gap-1.5">
              <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8]">{t('mv.luggageHeading')}</p>
              <Stepper label={t('mv.suitcasesLabel')} value={suitcases} onChange={setSuitcases} />
              <Stepper label={t('mv.smallBagsLabel')} value={smallBags} onChange={setSmallBags} />
              <Stepper label={t('mv.handCarryLabel')} value={handCarry} onChange={setHandCarry} />
              <div className="flex gap-2 mt-1">
                <button onClick={() => confirmBoarding(p)} disabled={busyId === p.id} className="flex-1 py-2 rounded-lg bg-[#166534] text-white font-sans text-[12px] font-bold cursor-pointer disabled:opacity-50">{t('mv.confirmBoardingBtn')}</button>
                <button onClick={() => setBoardingFor(null)} className="flex-1 py-2 rounded-lg border border-[#e5e2d0] font-sans text-[12px] font-semibold text-[#64748b] cursor-pointer">{t('action.cancel')}</button>
              </div>
            </div>
          ) : (
            <div className="flex gap-1.5 mt-2 pt-2 border-t border-[#f1f5f9] flex-wrap">
              {!boarded && (
                <>
                  <button onClick={() => openBoardingLuggage(p)} disabled={busyId === p.id} className="flex-1 min-w-[100px] flex items-center justify-center gap-1 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold cursor-pointer disabled:opacity-50"><CheckCircle2 size={11} /> {t('mv.markBoardedBtn')}</button>
                  <button onClick={() => setPendingNoShow(p)} disabled={busyId === p.id} className="flex-1 min-w-[100px] flex items-center justify-center gap-1 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#b91c1c] cursor-pointer disabled:opacity-50"><UserX size={11} /> {t('mv.markNoShowBtn')}</button>
                </>
              )}
              {boarded && !alighted && (
                <button onClick={() => alightPassenger(p)} disabled={busyId === p.id} className="flex-1 min-w-[100px] flex items-center justify-center gap-1 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#64748b] cursor-pointer disabled:opacity-50"><LogOut size={11} /> {t('mv.markAlightedBtn')}</button>
              )}
            </div>
          )
        )}
      </div>
    )
  }

  // 879's mid-route shuffle button has its own independent data fetch
  // (not derived from this page's state) and was previously only ever
  // mounted on my-vehicle/layout.tsx — this page sits outside that
  // layout entirely (portal/drive isn't under the my-vehicle route
  // group), so a driver using the real driver app never saw it. Mounted
  // unconditionally here, including through the loading/no-route early
  // returns, since the button renders null on its own until a route is
  // actually active.
  if (userLoading || loading) return <><DriverShuffleFloatingButton /><div className="text-center py-12"><LoadingDots /></div></>
  // 2026-12-23: second fix-list item 4 — this used to be one bare line
  // with no menu at all. A driver account can genuinely have no bus yet
  // (just invited, or unassigned since) — the real fix isn't to invent
  // a vehicle, it's to tell them clearly what to do next and give them
  // a way to reach someone, reusing the same Contact Support/Report
  // Issue tel:/wa.me buttons already built for the Home tab's Quick
  // Actions below (site.whatsapp / site.whatsappLink, tenant-wide, no
  // new backend).
  if (routes.length === 0) return (
    <>
      <DriverShuffleFloatingButton />
      <div className="flex flex-col items-center gap-3 text-center py-12 px-4">
        <span className="w-14 h-14 rounded-full bg-[#F0FDF4] text-[#166534] flex items-center justify-center"><Bus size={24} /></span>
        <div>
          <p className="font-sans text-[14px] font-bold text-[#1e293b]">{t(isDriverAccount ? 'mv.noVehicleAssignedHint' : 'dr.notADriverHeading')}</p>
          <p className="font-sans text-[12.5px] text-[#64748b] mt-1 max-w-xs mx-auto">{t(isDriverAccount ? 'dr.noVehicleAskOwnerHint' : 'dr.notADriverHint')}</p>
        </div>
        {isDriverAccount && <div className="grid grid-cols-2 gap-2 w-full max-w-xs mt-1">

          {site.whatsappLink && (
            <a href={`${site.whatsappLink}?text=${encodeURIComponent(t('dr.noVehicleWhatsappMessageTemplate').replace('{name}', user?.full_name ?? ''))}`}
              target="_blank" rel="noopener noreferrer"
              className="flex flex-col items-center gap-1.5 py-3 rounded-xl cursor-pointer" style={{ background: '#FBF2DE' }}>
              <span className="w-10 h-10 rounded-full flex items-center justify-center" style={{ background: '#d4a13c', color: '#2a1c05' }}><MessageCircleQuestion size={18} /></span>
              <span className="font-sans text-[11px] font-bold text-center" style={{ color: '#8a6416' }}>{t('dr.reportIssueLabel')}</span>
            </a>
          )}
          {site.whatsapp && (
            <a href={`tel:${site.whatsapp.replace(/[^0-9+]/g, '')}`}
              className="flex flex-col items-center gap-1.5 py-3 rounded-xl cursor-pointer" style={{ background: '#EFF6FF' }}>
              <span className="w-10 h-10 rounded-full flex items-center justify-center" style={{ background: '#2f6fb0', color: '#fff' }}><Phone size={18} /></span>
              <span className="font-sans text-[11px] font-bold text-center" style={{ color: '#1d4ed8' }}>{t('dr.contactSupportLabel')}</span>
            </a>
          )}
        </div>}
      </div>
    </>
  )

  const currentRoute = routes.find((r) => r.id === routeId)

  return (
    <>
    <div
      // Dec-26 relayed order, Part 3: this page moved into the shared
      // (dashboard) shell, whose <main> always carries its own
      // p-4 sm:p-6 md:p-10 padding (unlike this page's own full-bleed
      // "tr-shell" design, built to own the whole viewport). Same
      // -m-4 sm:-m-6 md:-m-10 cancel-out my-vehicle/layout.tsx's Chrome
      // already uses for exactly this reason.
      //
      // dir, 2026-12-29: mirrors the whole driver screen (header, every
      // tab, bottom nav) in Urdu, same per-screen pattern as donate/water/
      // wazifa -- audited this entire file for physical ml-/pr-/left-/
      // right- classes first (see the Pay-tab fix commit); the only ones
      // found are ltr-num (deliberately stays LTR) and the full-bleed
      // bottom nav's left-0/w-full (direction-independent). Does NOT flip
      // the app-wide LocaleProvider RTL_READY flag, which stays off
      // elsewhere for screens not yet audited this way.
      dir={isUrdu ? 'rtl' : 'ltr'}
      className="tr-shell flex flex-col gap-3 p-3 lg:w-full lg:max-w-[720px] lg:mx-auto -m-4 sm:-m-6 md:-m-10"
      style={{
        paddingTop: 'calc(0.75rem + env(safe-area-inset-top, 0px))',
        // Reserve room for the fixed bottom nav below. Recheck, 2026-12-23:
        // the job calendar (Home's last panel) was sitting under the bar --
        // this used to copy the shared BottomNav.tsx's 3.5rem spacer, but
        // this page's own custom nav (bigger icon pill, its own gaps) runs
        // taller than that one, so the borrowed constant undershot. Bumped
        // with real margin (bar height + 16px) rather than a precise
        // pixel match, so the next taller label/icon doesn't reopen this.
        // Round 5 retest, item K: 5rem only cleared this page's own nav --
        // FloatingBookingsHub (a separate, globally-mounted widget) sits
        // another ~90px above THAT, so its chip could still land directly
        // over whatever panel heading happened to scroll to the bottom
        // (here, "نیا مسافر شامل کریں"). Bumped again to clear both.
        paddingBottom: 'calc(9rem + max(0.75rem, env(safe-area-inset-bottom)))',
      }}
    >
      <DriverShuffleFloatingButton />

      {/* 2026-11-20: real ask — "I need popup module to display these
          things" — this was built as just another scrolling Trip-tab
          card at first. Converted into an actual popup (same fixed-
          overlay pattern DriverShuffleFloatingButton's own confirm
          dialog already uses in this file), auto-opened the moment a
          run goes active and reachable again any time via the trigger
          row on the Trip tab — matching the blueprint's "Trip" screen:
          live map, next stop, and a real done/current/upcoming stop
          timeline (ported from Chalan's own Stop Sequence panel). */}
      {showTripPopup && chalan && (() => {
        // Real visual port of driver-live-trip.html's styling (dark-
        // green/gold/cream token palette, speed HUD + map controls +
        // next-stop ribbon over the map, KPI accent-bar cards, avatar-
        // card alight alerts and rider rows, rail/node/line stop
        // timeline, chat bubbles + quick chips) — but NOT that file's
        // mobile tab-bar pagination, which was the reference HTML's own
        // responsive-breakpoint choice, never something the user asked
        // for. The user's actual original spec (re-read directly):
        // stops "under the map," a sidebar of cards (next stop/speed/
        // ETA) visible alongside, the onboard route group visible, and
        // a chat box "at the bottom" — i.e. one continuous view with
        // chat anchored as a persistent footer, not four screens a
        // driver has to tap between while driving. Restructured to
        // match that: everything below scrolls together in the user's
        // own described order, chat is a fixed bottom section.
        // Stop pins keep a stable id→index lookup so the stop belt
        // (below) can call focusPin on the exact right marker without
        // re-deriving the filter/order logic twice.
        const stopsWithCoords = stops.filter((s) => s.lat != null && s.lng != null)
        const stopPinIndexById = new Map(stopsWithCoords.map((s, i) => [s.id, i]))
        const mapPins: LeafletPin[] = [
          ...stopsWithCoords.map((s): LeafletPin => ({
            lat: s.lat!, lng: s.lng!, iconHtml: STOP_PIN_ICON_HTML, color: '#d4a13c',
            popupHtml: `<b>${stopDisplayLabel(s, t, isUrdu)}</b>`,
          })),
          ...catchRequests.filter((r) => !r.seat_accepted_at && r.catch_lat != null && r.catch_lng != null).map((r): LeafletPin => ({
            lat: r.catch_lat!, lng: r.catch_lng!, emoji: '🙋', color: '#c73c3c',
            popupHtml: `<b>${r.name || t('dr.catchRequestRiderFallback')}</b>`,
          })),
          // A rider's free-GPS "drop me off here" request — the real
          // purpose of this pin: it marks the EXACT point on the road
          // where a boarded passenger wants off, not the next formal
          // stop, so the driver can see it directly on the map, always
          // open (no need to tap it) since it's the thing this view
          // exists to surface.
          ...onboardRoster.filter((r) => r.alight_request_lat != null && r.alight_request_lng != null).map((r): LeafletPin => ({
            lat: r.alight_request_lat!, lng: r.alight_request_lng!, emoji: '🛑', color: '#2f6fb0',
            popupHtml: `<b>${r.name}</b><br/>${t('dr.freeGpsAlightBadge')}`,
            openPopup: true,
          })),
          ...(myLivePos ? [{ lat: myLivePos.lat, lng: myLivePos.lng, emoji: '🚐', color: '#1c6a4c', isVehicle: true, label: t('dr.myBusLabel') } as LeafletPin] : []),
        ]
        const vehiclePinIndex = mapPins.findIndex((p) => p.isVehicle)
        const driverKmNow = (myLivePos && routePath && routePath.length >= 2) ? projectOntoRoute(routePath, myLivePos).distanceAlongKm : null
        const kmAheadOf = (lat: number, lng: number) => (driverKmNow != null && routePath ? Math.max(0, projectOntoRoute(routePath, { lat, lng }).distanceAlongKm - driverKmNow) : null)
        // Item B8's real fallback floor for etaMinutesFor -- the route's
        // own scheduled average pace (its stored route_duration_min
        // against its real road-path length), used instead of a flat
        // 12 km/h guess whenever it's known and faster. A brief red-
        // light/traffic-jam speed reading no longer implies the WHOLE
        // rest of the trip crawls at that instant's pace.
        const scheduledSpeedKph = (currentRoute?.route_duration_min && routePath && routePath.length >= 2)
          ? projectOntoRoute(routePath, routePath[routePath.length - 1]).totalKm / (currentRoute.route_duration_min / 60)
          : null
        // Recheck, 2026-12-23, item B4: chalan is populated by
        // route_departure_chalan as soon as a route is selected, before
        // any trip has actually started -- so this whole popup used to
        // show "سفر ختم کریں" and a live pill even with nothing running.
        // run_started_at is the real signal a trip is underway.
        const tripActive = !!chalan.run_started_at && !chalan.run_ended_at
        const toggleSharing = async () => {
          const on = !sharing
          const { error } = await supabase.rpc('set_route_location_sharing', { p_route_id: routeId, p_on: on })
          if (!error) setSharing(on)
        }
        // 2026-11-21: real ask — "move the stops onto the same belt we
        // already use for vehicle drivers in the old app" (the
        // horizontal stop-pill strip RouteGroupPanel.tsx's own
        // fullscreen map already renders at the bottom of the map,
        // ported verbatim here) instead of a separate full-width
        // card — frees real vertical space for riders/chat, and is the
        // one place "next stop" info needs to live now, so the
        // redundant floating map card this view also had is gone.
        const stopBeltRows = sequencedStops.filter((s) => s.lat != null && s.lng != null).map((s) => {
          const label = stopDisplayLabel(s, t, isUrdu)
          const dist = kmAheadOf(s.lat!, s.lng!)
          // Recheck, 2026-12-23, item B9: a stop the driver has already
          // physically driven past but never formally closed at the stop
          // desk showed "0 منٹ" (etaMinutesFor floors at 0 once dist<=0)
          // instead of reading as passed -- dist<=0 means the vehicle's
          // own GPS projection is already AT OR BEYOND this stop on the
          // route, which is exactly "passed" regardless of whether the
          // stop desk paperwork caught up yet.
          const done = !!masterChallan?.stop_challans.find((sc) => sc.stop_id === s.id) || (dist != null && dist <= 0)
          return {
            id: s.id, label, done,
            isNext: chalan.next_stops[0]?.label === label,
            dist,
            pinIndex: stopPinIndexById.get(s.id) ?? null,
          }
        })
        const alightDue = onboardRoster.map((r) => {
          const isFreeRequest = r.alight_request_lat != null && r.alight_request_lng != null
          const point = isFreeRequest ? { lat: r.alight_request_lat!, lng: r.alight_request_lng! } : (r.alight_lat != null && r.alight_lng != null ? { lat: r.alight_lat, lng: r.alight_lng } : null)
          const kmAhead = point ? kmAheadOf(point.lat, point.lng) : null
          return { r, isFreeRequest, kmAhead }
        }).filter((x) => x.kmAhead != null && (x.isFreeRequest || x.kmAhead <= 5)) as { r: OnboardRow; isFreeRequest: boolean; kmAhead: number }[]
        alightDue.sort((a, b) => a.kmAhead - b.kmAhead)
        const pendingCatch = catchRequests.filter((r) => !r.seat_accepted_at)
        const acceptedCatch = catchRequests.filter((r) => r.seat_accepted_at && !r.boarded_at)
        const QUICK_CHIPS = [t('dr.quickChip1'), t('dr.quickChip2'), t('dr.quickChip3'), t('dr.quickChip4')]

        return (
        <div className="fixed inset-0 bg-black/60 z-[90] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={() => setShowTripPopup(false)}>
          {/* Real bug found live, 2026-11-24, on a real Chrome-on-Android
              phone (never reproduced in CDP, which always reports the
              full/largest viewport): h-[97vh] anchored to the bottom of
              this items-end backdrop pushed the sheet's top — including
              its own close button — up behind the browser's address bar.
              `vh` measures the LARGEST possible viewport (as if the
              toolbar were hidden); the actually-visible area with the
              toolbar showing is shorter, so a 97%-of-the-larger-height
              sheet anchored at the bottom overshoots past the real top
              of the visible screen. `dvh` tracks the current visible
              viewport instead — the standard fix for this exact,
              well-known mobile-browser quirk. */}
          <div className="rounded-t-2xl sm:rounded-2xl w-full sm:max-w-[420px] h-[97dvh] sm:h-[780px] overflow-hidden flex flex-col shadow-2xl" style={{ background: '#f3f1e9' }} onClick={(e) => e.stopPropagation()}>

            {/* Topbar */}
            <div className="flex items-center gap-2.5 px-3.5 py-2.5 shrink-0" style={{ background: 'linear-gradient(180deg,#0f3d2e,#0b2e22)' }}>
              <div className="w-8 h-8 rounded-full flex items-center justify-center shrink-0" style={{ background: 'radial-gradient(120% 120% at 30% 20%,#e8bd63,#b8862f)' }}>
                <Bus size={15} color="#2a1c05" />
              </div>
              <p className="font-sans text-[13px] font-bold text-white truncate flex-1 min-w-0">{t('dr.openLiveTripBtn')}</p>
              {/* Recheck, 2026-12-23, items B4 + B12: this popup also
                  opens from the Home tab's "Live map"/"Ride now"
                  shortcuts before any trip has started -- with no run
                  active there is no sharing state to show, so no live
                  pill at all. Once a trip IS active, this pill is now
                  the single "لائیو" control (tappable, toggles sharing
                  itself) -- the separate full-width green bar further
                  down that duplicated the exact same label is gone. */}
              {tripActive && (
                <button type="button" onClick={toggleSharing} className="inline-flex items-center gap-1.5 shrink-0 rounded-full px-2.5 py-1 font-sans text-[10px] font-bold cursor-pointer" style={{ background: 'rgba(42,138,99,.22)', border: '1px solid rgba(123,214,170,.35)', color: '#b9f0d2' }}>
                  <span className="relative inline-flex w-[7px] h-[7px] rounded-full shrink-0" style={{ background: '#54e39b' }}>
                    {sharing && <span className="absolute -inset-1 rounded-full animate-ping" style={{ border: '2px solid #54e39b' }} />}
                  </span>
                  {sharing ? t('dr.liveSharingOnLabel') : t('dr.liveSharingOffLabel')}
                </button>
              )}
              <button onClick={() => setShowTripPopup(false)} aria-label={t('action.close')} className="w-7 h-7 rounded-lg flex items-center justify-center text-white shrink-0 cursor-pointer" style={{ background: 'rgba(255,255,255,.1)' }}><X size={15}/></button>
            </div>

            {/* Trip strip */}
            <div className="flex items-center gap-2 px-3.5 py-2 shrink-0 flex-wrap" style={{ background: '#14523c' }}>
              <span className="flex items-center gap-2 rounded-full pe-3 ps-1 py-1" style={{ background: 'rgba(0,0,0,.18)', border: '1px solid rgba(255,255,255,.12)' }}>
                <span className="rounded-full px-2 py-0.5 font-sans text-[10px] font-bold ltr-num" style={{ background: '#d4a13c', color: '#2a1c05' }}>{currentRoute?.vehicle_number || currentRoute?.vehicle_type || '—'}</span>
                <RouteLabel from={currentRoute ? cityFrom(currentRoute) : cityFrom(chalan)} to={currentRoute ? cityTo(currentRoute) : cityTo(chalan)} className="font-sans text-[12px] font-bold text-white" />
              </span>
              <span className="font-sans text-[10.5px] text-[#b7cdc0] truncate">{user?.full_name}</span>
              {sharing && geoError && <span className="font-sans text-[10px] text-amber-200 truncate">· {liveShareErrorHint(geoError, t)}</span>}
            </div>

            {/* Fix-list, 2026-12-22: "warn on trips running far over
                expected time" -- route_duration_min is the route's own
                planned duration; 1.5x is a conservative first cut (a
                real jam/detour shouldn't false-positive at a tighter
                margin). Warn only -- auto-closing a run server-side
                needs a safe cutoff the fleet owner should set, not one
                guessed here, so that half is deliberately not built
                yet. */}
            {chalan.run_started_at && currentRoute?.route_duration_min && (Date.now() - new Date(chalan.run_started_at).getTime()) > currentRoute.route_duration_min * 1.5 * 60000 && (
              <div className="flex items-center gap-2 px-3.5 py-2 shrink-0" style={{ background: '#7c2d12' }}>
                <AlertTriangle size={14} className="text-amber-200 shrink-0" />
                <span className="font-sans text-[11px] font-bold text-amber-100">{t('dr.tripOverrunningHint')}</span>
              </div>
            )}

            {/* One continuous scrolling view — map, then stops/KPI
                sidebar cards, then alight alerts, then route group —
                matching the order the user originally described. In
                full-map mode the map card itself is given flex-1/
                min-h-0 so it fills exactly the space available between
                the trip strip and the chat footer — the real cause of
                the "blank space under the map" bug: everything below
                used to just disappear while the scroll container kept
                its full height. */}
            <div className={mapExpanded ? 'flex-1 min-h-0 flex flex-col p-3' : 'flex-1 overflow-y-auto p-3 flex flex-col gap-2.5'}>
              {(() => {
                  return (
                  <>
                  {stops.some((s) => s.lat != null) ? (
                    <div className={`relative rounded-xl overflow-hidden ${mapExpanded ? 'flex-1 min-h-0' : ''}`} style={{ border: '1px solid #e2ded0', background: '#e7eadf' }}>
                      <LeafletMap ref={tripMapRef} pins={mapPins} route={routePath ?? undefined} height={mapExpanded ? '100%' : 300} hideDefaultZoomControl />

                      {/* Full-map toggle sits first in the top-start
                          corner; the speed HUD (compact view only)
                          stacks directly below it in the same column
                          instead of overlapping it — the real alignment
                          bug from the previous pass. */}
                      <button
                        onClick={() => setMapExpanded((v) => !v)}
                        className="absolute z-[5] flex items-center gap-1.5 rounded-full px-3 py-2 font-sans text-[12px] font-bold cursor-pointer"
                        style={mapExpanded
                          ? { top: 10, insetInlineEnd: 10, background: '#14523c', color: '#fff' }
                          : { top: 10, insetInlineStart: 10, background: '#14523c', color: '#fff' }}
                      >
                        {mapExpanded ? <Minimize2 size={14} /> : <Maximize2 size={14} />} {t(mapExpanded ? 'dr.exitFullMapBtn' : 'dr.fullMapBtn')}
                      </button>

                      {!mapExpanded && (
                        <>
                          {/* Fix-list, 2026-12-22: "hide speed, ETA and
                              distance boxes when there is no GPS instead
                              of showing '—'" -- myLivePos is the real
                              signal for "do we have a fix at all", speedKph
                              can still be momentarily null between two
                              fixes even while sharing is live, so gate on
                              the position, not the derived speed. */}
                          {/* Recheck, 2026-12-23, item B10: "پورا نقشہ"
                              overlapped this box -- its own text grew
                              with the new sizing scale above, so the old
                              top:54 gap under the button no longer
                              cleared it. Bumped with real margin, same
                              reasoning as every other spacing fix this
                              session (don't re-tune to a tight pixel
                              match that reopens the moment anything
                              above it grows again). */}
                          {myLivePos && (
                          <div className="absolute z-[5] rounded-xl px-3.5 py-2.5 text-center min-w-[84px]" style={{ top: 62, insetInlineStart: 10, background: 'rgba(11,46,34,.88)', border: '1px solid rgba(255,255,255,.14)', backdropFilter: 'blur(6px)' }}>
                            <p className="font-sans text-[30px] font-bold text-white leading-none ltr-num">{speedKph ?? 0}</p>
                            <p className="font-sans text-[9.5px] mt-0.5" style={{ color: '#b7cdc0' }}>{t('dr.kphUnit')}</p>
                            <div className="mt-1.5 mx-auto rounded-full overflow-hidden" style={{ width: 60, height: 4, background: 'rgba(255,255,255,.16)' }}>
                              <div className="h-full rounded-full" style={{ width: `${Math.min(100, ((speedKph ?? 0) / 90) * 100)}%`, background: 'linear-gradient(90deg,#e8bd63,#7be3ac)' }} />
                            </div>
                          </div>
                          )}

                          <div className="absolute z-[5] flex flex-col gap-1.5" style={{ top: 10, insetInlineEnd: 10 }}>
                            <button onClick={() => tripMapRef.current?.zoomIn()} className="w-8 h-8 rounded-[10px] flex items-center justify-center cursor-pointer" style={{ background: 'rgba(255,255,255,.94)', color: '#0f3d2e' }}><Plus size={14} /></button>
                            <button onClick={() => tripMapRef.current?.zoomOut()} className="w-8 h-8 rounded-[10px] flex items-center justify-center cursor-pointer" style={{ background: 'rgba(255,255,255,.94)', color: '#0f3d2e' }}><Minus size={14} /></button>
                            {vehiclePinIndex >= 0 && (
                              <button onClick={() => tripMapRef.current?.focusPin(vehiclePinIndex, 14)} className="w-8 h-8 rounded-[10px] flex items-center justify-center cursor-pointer" style={{ background: '#14523c', color: '#fff' }}><Crosshair size={14} /></button>
                            )}
                          </div>
                        </>
                      )}

                      {mapExpanded && vehiclePinIndex >= 0 && (
                        <div className="absolute z-[5] flex flex-col gap-1.5" style={{ top: 10, insetInlineStart: 10 }}>
                          <button onClick={() => tripMapRef.current?.zoomIn()} className="w-8 h-8 rounded-[10px] flex items-center justify-center cursor-pointer" style={{ background: 'rgba(255,255,255,.94)', color: '#0f3d2e' }}><Plus size={14} /></button>
                          <button onClick={() => tripMapRef.current?.zoomOut()} className="w-8 h-8 rounded-[10px] flex items-center justify-center cursor-pointer" style={{ background: 'rgba(255,255,255,.94)', color: '#0f3d2e' }}><Minus size={14} /></button>
                          <button onClick={() => tripMapRef.current?.focusPin(vehiclePinIndex, 14)} className="w-8 h-8 rounded-[10px] flex items-center justify-center cursor-pointer" style={{ background: '#14523c', color: '#fff' }}><Crosshair size={14} /></button>
                        </div>
                      )}

                      {/* Legend — full-map mode only */}
                      {mapExpanded && (
                        <div className="absolute z-[5] rounded-xl p-2.5 flex flex-col gap-1" style={{ bottom: 150, insetInlineEnd: 10, background: 'rgba(11,46,34,.85)' }}>
                          {[
                            { color: '#1c6a4c', label: t('dr.legendBusLabel'), shape: 'circle' },
                            { color: '#54e39b', label: t('dr.legendRouteLabel'), shape: 'line' },
                            { color: '#2a8a63', label: t('dr.legendStartLabel'), shape: 'pin' },
                            { color: '#c73c3c', label: t('dr.legendDestLabel'), shape: 'pin' },
                          ].map((l) => (
                            <div key={l.label} className="flex items-center gap-1.5">
                              {l.shape === 'line' ? (
                                <span style={{ width: 10, height: 3, borderRadius: 2, background: l.color }} />
                              ) : (
                                <span className="rounded-full" style={{ width: 8, height: 8, background: l.color }} />
                              )}
                              <span className="font-sans text-[9.5px]" style={{ color: '#f4f7f3' }}>{l.label}</span>
                            </div>
                          ))}
                        </div>
                      )}

                      {/* A single small remaining-distance chip — full-
                          map mode only. "Next stop" is no longer
                          duplicated here: it's what the stop belt below
                          is for, and the compact-mode KPI strip already
                          covers remaining distance when the map isn't
                          expanded. */}
                      {mapExpanded && (() => {
                        const remainingKm = routePath && routePath.length >= 2 && driverKmNow != null ? Math.max(0, projectOntoRoute(routePath, routePath[routePath.length - 1]).distanceAlongKm - driverKmNow) : null
                        return (
                          <div className="absolute z-[5] flex items-center gap-1.5 rounded-xl px-3 py-2" style={{ top: 62, insetInlineEnd: 10, background: 'rgba(11,46,34,.88)', border: '1px solid rgba(255,255,255,.14)' }}>
                            <RouteIcon size={13} style={{ color: '#b7cdc0' }} />
                            <p className="font-sans text-[12px] font-bold text-white">{remainingKm != null ? <><bdi dir="ltr" className="ltr-num">≈{remainingKm.toFixed(0)}</bdi> {t('dr.kmUnit')}</> : '—'}</p>
                          </div>
                        )
                      })()}

                      {/* Stop belt — ported from the horizontal stop
                          strip RouteGroupPanel.tsx's own fullscreen map
                          already uses for drivers elsewhere in this app
                          ("the same old belt"). Always on, compact and
                          full-map alike, so there's one single place
                          "next stop" lives instead of a card repeating
                          what this already shows. */}
                      {stopBeltRows.length > 0 && (
                        <div className="absolute inset-x-0 bottom-0 pt-7 pb-2 px-4 z-[4]" style={{ background: 'linear-gradient(to top, rgba(10,30,22,.5), transparent)' }}>
                          <div className="flex gap-2 overflow-x-auto" style={{ scrollbarWidth: 'none' }}>
                            {stopBeltRows.map((s) => (
                              <button
                                key={s.id}
                                type="button"
                                onClick={() => { if (s.pinIndex != null) tripMapRef.current?.focusPin(s.pinIndex, 14) }}
                                className="shrink-0 rounded-xl px-3 py-2 w-[118px] text-start cursor-pointer"
                                style={{ background: '#fff', border: s.isNext ? '1.5px solid #d4a13c' : '1px solid transparent' }}
                              >
                                {/* Recheck, 2026-12-23: long stop names
                                    (e.g. "GT Road Terminal · Peshawar") got
                                    cut mid-word instead of ellipsizing —
                                    `truncate` never clipped because the
                                    button had only a min-width, so it just
                                    grew to fit the text. A fixed width
                                    above makes the ellipsis actually
                                    apply. */}
                                <p className="font-sans text-[11px] font-bold truncate" style={{ color: s.done ? '#94a3b8' : '#16221c', textDecorationLine: s.done ? 'line-through' : 'none' }}>{s.label}</p>
                                <p className="font-sans text-[10px] font-bold flex items-center gap-1" style={{ color: s.done ? '#94a3b8' : s.isNext ? '#b8862f' : '#166534' }}>
                                  {s.done ? <><CheckCircle2 size={11} /> {t('dr.stopPassedHint')}</> : s.dist != null ? <span className="ltr-num" dir="auto">{fmtEtaDuration(etaMinutesFor(s.dist, speedKph, scheduledSpeedKph ?? 12), t)}</span> : '—'}
                                </p>
                              </button>
                            ))}
                          </div>
                        </div>
                      )}
                    </div>
                  ) : (
                    <p className="font-sans text-[12px] text-center py-6" style={{ color: '#7a857d' }}>{t('dr.noMoreStopsHint')}</p>
                  )}

                  {!mapExpanded && (
                  <>
                  {/* KPI strip -- fix-list, 2026-12-22: hide this whole
                      strip (not just each value) once there's no GPS fix
                      at all, instead of rendering 3 cards full of "—".
                      Recheck, 2026-12-23, item B11: Speed was shown
                      here AND in the map's own speed HUD above -- down
                      to 2 cards, the HUD already covers it. Every
                      stripe is the one brand green now instead of a
                      green/yellow/blue traffic-light set that implied a
                      status these are just plain metrics, not alerts. */}
                  {myLivePos && (() => {
                    const remainingKm = routePath && routePath.length >= 2 && driverKmNow != null ? Math.max(0, projectOntoRoute(routePath, routePath[routePath.length - 1]).distanceAlongKm - driverKmNow) : null
                    return (
                      <div className="grid grid-cols-2 gap-2">
                        {[
                          { icon: <Clock size={13} />, label: t('dr.etaToDestLabel'), value: remainingKm != null ? fmtEtaDuration(etaMinutesFor(remainingKm, speedKph, scheduledSpeedKph ?? 12), t) : '—', unit: '' },
                          { icon: <RouteIcon size={13} />, label: t('dr.remainingDistLabel'), value: remainingKm != null ? remainingKm.toFixed(1) : '—', unit: t('dr.kmUnit') },
                        ].map((kpi, i) => (
                          <div key={i} className="relative rounded-xl p-2.5 overflow-hidden" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                            <span className="absolute inset-y-0 start-0" style={{ width: 4, background: '#166534' }} />
                            <p className="flex items-center gap-1.5 font-sans text-[10px]" style={{ color: '#7a857d' }}>{kpi.icon}{kpi.label}</p>
                            <p className="font-sans text-[18px] font-bold mt-0.5 ltr-num" style={{ color: '#16221c' }}>{kpi.value}{kpi.unit && <span className="font-sans text-[10.5px] font-semibold ms-1" style={{ color: '#7a857d' }}>{kpi.unit}</span>}</p>
                          </div>
                        ))}
                      </div>
                    )
                  })()}

                  {/* Alight alerts */}
                  {alightDue.length > 0 && (
                    <div className="rounded-2xl overflow-hidden" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                      <div className="flex items-center gap-2 px-3.5 py-2.5" style={{ borderBottom: '1px solid #f1f5f9', background: '#faf8f2' }}>
                        <span className="w-8 h-8 rounded-[10px] flex items-center justify-center" style={{ background: '#fbf2de', color: '#b8862f' }}><UserX size={15} /></span>
                        <p className="font-sans text-[13px] font-bold flex-1" style={{ color: '#16221c' }}>{t('dr.alightAlertsHeading')}</p>
                        <span className="rounded-full px-2.5 py-1 font-sans text-[11px] font-bold ltr-num" style={{ background: '#eeece3', color: '#4a564e' }}>{alightDue.length}</span>
                      </div>
                      <div className="p-2.5 flex flex-col gap-2">
                        {alightDue.map(({ r, isFreeRequest, kmAhead }) => {
                          const urgent = kmAhead <= 2
                          return (
                            <div key={r.id} className="relative rounded-xl p-2.5 pe-3 ps-3 flex gap-2.5 overflow-hidden" style={{ background: urgent ? 'linear-gradient(180deg,#fbe9e9,#fff)' : 'linear-gradient(180deg,#fbf2de,#fff)', border: `1px solid ${urgent ? 'rgba(179,43,43,.35)' : 'rgba(184,134,47,.4)'}` }}>
                              <span className="absolute inset-y-0 start-0" style={{ width: 4, background: urgent ? '#c73c3c' : '#d4a13c' }} />
                              <span className="w-10 h-10 rounded-xl flex items-center justify-center shrink-0 font-sans text-[14px] font-bold text-white" style={{ backgroundImage: avatarBackground(r.id) }}>{r.name.trim().charAt(0).toUpperCase() || '?'}</span>
                              <div className="min-w-0 flex-1">
                                <div className="flex items-center justify-between gap-2">
                                  <p className="font-sans text-[13.5px] font-bold truncate" style={{ color: '#16221c' }}>{r.name}</p>
                                  {isFreeRequest && <span className="shrink-0 rounded-full px-2 py-0.5 font-sans text-[9px] font-bold" style={{ background: '#2f6fb0', color: '#fff' }}>{t('dr.freeGpsAlightBadge')}</span>}
                                </div>
                                <p className="font-sans text-[11px] mt-0.5" style={{ color: '#4a564e' }}>
                                  {!isFreeRequest && r.alight_label ? r.alight_label : t('dr.freeGpsAlightBadge')} · <span className="ltr-num">{r.seats}</span> {t('dr.catchRequestSeatsLabel').replace('{n}', '').trim()}
                                </p>
                                <p className="font-sans text-[11.5px] font-bold mt-1" style={{ color: urgent ? '#b32b2b' : '#b8862f' }}>
                                  {urgent ? t('dr.alightNowHint') : t('dr.alightSoonHint')} — <span className="ltr-num">{kmAhead.toFixed(1)}</span> {t('dr.kmUnit')} · <span className="ltr-num">{etaMinutesFor(kmAhead, speedKph)}</span> {t('dr.minUnit')}
                                </p>
                                <div className="flex gap-2 mt-2">
                                  <button onClick={() => offloadRider(r)} disabled={offloadActionId === r.id} className="flex-1 py-1.5 rounded-full font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50" style={{ background: urgent ? 'linear-gradient(180deg,#c73c3c,#b32b2b)' : 'linear-gradient(180deg,#d4a13c,#b8862f)', color: urgent ? '#fff' : '#2a1c05' }}>{t('dr.offloadPassengerBtn')}</button>
                                  {isFreeRequest && (
                                    <button onClick={() => declineAlightRequest(r)} disabled={offloadActionId === r.id} className="flex-1 py-1.5 rounded-full font-sans text-[11.5px] font-semibold cursor-pointer disabled:opacity-50" style={{ background: '#fff', border: '1px solid #cfc9b6', color: '#4a564e' }}>{t('dr.cantStopHereBtn')}</button>
                                  )}
                                </div>
                              </div>
                            </div>
                          )
                        })}
                      </div>
                    </div>
                  )}

                  {/* Mid-route catch requests */}
                  {(pendingCatch.length > 0 || acceptedCatch.length > 0) && (
                    <div className="rounded-2xl overflow-hidden" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                      <div className="flex items-center gap-2 px-3.5 py-2.5" style={{ borderBottom: '1px solid #f1f5f9', background: '#faf8f2' }}>
                        <span className="w-8 h-8 rounded-[10px] flex items-center justify-center" style={{ background: '#fbf2de', color: '#b8862f' }}><Navigation size={15} /></span>
                        <p className="font-sans text-[13px] font-bold flex-1" style={{ color: '#16221c' }}>{t('dr.catchRequestsHeading')}</p>
                      </div>
                      <div className="p-2.5 flex flex-col gap-2">
                        {pendingCatch.map((r) => {
                          const msLeft = r.catch_request_expires_at ? new Date(r.catch_request_expires_at).getTime() - nowTick : null
                          const expired = msLeft != null && msLeft <= 0
                          const mm = msLeft != null && msLeft > 0 ? Math.floor(msLeft / 60000) : 0
                          const ss = msLeft != null && msLeft > 0 ? Math.floor((msLeft % 60000) / 1000) : 0
                          const alightStop = stops.find((s) => s.id === r.alight_stop_id)
                          const distKm = myLivePos && r.catch_lat != null && r.catch_lng != null ? haversineKm(myLivePos, { lat: r.catch_lat, lng: r.catch_lng }) : null
                          // Restyled, 2026-12-05, to match a reference
                          // driver-app mockup's "Ride Now" card exactly
                          // (urgent-request banner, labeled field rows,
                          // Accept Request/Reject buttons) -- the trigger
                          // and data are unchanged (still this same real
                          // pendingCatch list, same acceptCatch/declineCatch
                          // RPCs), only the visual layout changed. Pickup
                          // Location has no real place name in this flow
                          // (a mid-route catch is the rider's raw live GPS,
                          // not a fixed terminal) -- shown as distance-
                          // ahead-on-route instead, the real signal this
                          // page actually has for it.
                          return (
                            <div key={r.id} className="rounded-2xl overflow-hidden" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                              <div className="flex items-start gap-2.5 px-3.5 py-3" style={{ background: '#E6F4EC' }}>
                                <span className="w-9 h-9 rounded-full flex items-center justify-center shrink-0" style={{ background: '#166534', color: '#fff' }}><Navigation size={16} /></span>
                                <div className="min-w-0 flex-1">
                                  <div className="flex items-center justify-between gap-2">
                                    <p className="font-sans text-[13.5px] font-bold" style={{ color: '#14532d' }}>{t('dr.urgentRequestLabel')}</p>
                                    <span className="shrink-0 rounded-full px-2 py-0.5 font-sans text-[10px] font-bold" style={{ background: expired ? '#eeece3' : '#fff', color: expired ? '#7a857d' : '#166534', border: expired ? 'none' : '1px solid rgba(22,101,52,.3)' }}>
                                      {expired ? t('dr.catchRequestExpiredLabel') : t('dr.catchRequestExpiresLabel').replace('{mmss}', `${mm}:${String(ss).padStart(2, '0')}`)}
                                    </span>
                                  </div>
                                  <p className="font-sans text-[10.5px] mt-0.5 leading-snug" style={{ color: '#2f6b4a' }}>{t('dr.urgentRequestHint')}</p>
                                </div>
                              </div>
                              <div className="p-3 flex flex-col gap-2">
                                <div className="rounded-lg px-3 py-2" style={{ background: '#faf8f2', border: '1px solid #e2ded0' }}>
                                  <p className="font-sans text-[10px]" style={{ color: '#7a857d' }}>{t('dr.catchPickupLabel')}</p>
                                  <p className="font-sans text-[13px] font-semibold" style={{ color: '#16221c' }}>
                                    {distKm != null ? t('dr.catchPickupAheadValue').replace('{km}', distKm.toFixed(1)) : '—'}
                                    {alightStop ? ` · ${t('dr.catchRequestAlightLabel').replace('{stop}', stopDisplayLabel(alightStop, t, isUrdu))}` : ''}
                                  </p>
                                </div>
                                <div className="rounded-lg px-3 py-2" style={{ background: '#faf8f2', border: '1px solid #e2ded0' }}>
                                  <p className="font-sans text-[10px]" style={{ color: '#7a857d' }}>{t('dr.catchPassengerNameLabel')}</p>
                                  <p className="font-sans text-[13px] font-semibold" style={{ color: '#16221c' }}>{r.name || t('dr.catchRequestRiderFallback')}</p>
                                </div>
                                {r.mobile && (
                                  <a href={`tel:${r.mobile.replace(/[^0-9+]/g, '')}`} className="rounded-lg px-3 py-2 cursor-pointer" style={{ background: '#faf8f2', border: '1px solid #e2ded0' }}>
                                    <p className="font-sans text-[10px]" style={{ color: '#7a857d' }}>{t('dr.catchPhoneLabel')}</p>
                                    <p className="font-sans text-[13px] font-semibold ltr-num flex items-center gap-1.5" style={{ color: '#166534' }}><Phone size={12} /> {r.mobile}</p>
                                  </a>
                                )}
                                <div className="rounded-lg px-3 py-2" style={{ background: '#faf8f2', border: '1px solid #e2ded0' }}>
                                  <p className="font-sans text-[10px]" style={{ color: '#7a857d' }}>{t('dr.catchSeatsRequestedLabel')}</p>
                                  <p className="font-sans text-[13px] font-semibold ltr-num" style={{ color: '#16221c' }}>{r.seats}</p>
                                </div>
                                <div className="grid grid-cols-2 gap-2 mt-1">
                                  <button onClick={() => acceptCatch(r.id)} disabled={catchActionId === r.id || expired} className="flex items-center justify-center gap-1.5 py-2.5 rounded-xl font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50" style={{ background: '#166534', color: '#fff' }}><CheckCircle2 size={14} /> {t('dr.acceptCatchBtn')}</button>
                                  <button onClick={() => declineCatch(r.id)} disabled={catchActionId === r.id} className="flex items-center justify-center gap-1.5 py-2.5 rounded-xl font-sans text-[12.5px] font-semibold cursor-pointer disabled:opacity-50" style={{ background: '#fff', border: '1px solid #cfc9b6', color: '#b32b2b' }}><X size={14} /> {t('dr.declineCatchBtn')}</button>
                                </div>
                              </div>
                            </div>
                          )
                        })}
                        {acceptedCatch.length > 0 && (
                          <p className="font-sans text-[11px]" style={{ color: '#4a564e' }}>{t('dr.acceptedCatchHeading')}: {acceptedCatch.map((r) => r.name || t('dr.catchRequestRiderFallback')).join(isUrdu ? '، ' : ', ')}</p>
                        )}
                      </div>
                    </div>
                  )}

                  {/* Stops no longer get their own card here — they live
                      on the belt attached to the map above now (the
                      real point of moving them there: this frees the
                      space for Riders/Chat below). */}
                  <div className="rounded-2xl overflow-hidden" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                    {/* Lightening pass: collapsed by default -- real feedback
                        was that this full avatar-by-avatar list (every
                        boarded passenger, every scroll of the trip) was one
                        of the heaviest always-on sections in the popup, and
                        a driver already manages boarding/no-show/alight at
                        the stop desk (Trip tab) -- this is reference-only,
                        so it opens on tap instead of taking space by default. */}
                    <button type="button" onClick={() => setRosterOpen((v) => !v)} className="w-full flex items-center gap-2 px-3.5 py-2.5 cursor-pointer" style={{ borderBottom: rosterOpen ? '1px solid #f1f5f9' : 'none', background: '#faf8f2' }}>
                      <span className="w-8 h-8 rounded-[10px] flex items-center justify-center shrink-0" style={{ background: '#e3f2ea', color: '#14523c' }}><Users2 size={15} /></span>
                      <p className="font-sans text-[13px] font-bold flex-1 text-start" style={{ color: '#16221c' }}>{t('dr.onboardRosterHeading')}</p>
                      <span className="rounded-full px-2.5 py-1 font-sans text-[11px] font-bold ltr-num" style={{ background: '#eeece3', color: '#4a564e' }}>{onboardRoster.reduce((sum, r) => sum + r.seats, 0)}</span>
                      {rosterOpen ? <ChevronUp size={15} style={{ color: '#7a857d' }} /> : <ChevronDown size={15} style={{ color: '#7a857d' }} />}
                    </button>
                    {rosterOpen && (
                    <div className="p-2.5 flex flex-col overflow-y-auto" style={{ maxHeight: 280 }}>
                      {onboardRoster.length > 0 && (
                        <button type="button" onClick={() => setShowManifest(true)}
                          className="self-end flex items-center gap-1 mb-1.5 px-2.5 py-1 rounded-full font-sans text-[10.5px] font-bold cursor-pointer" style={{ background: '#eeece3', color: '#4a564e' }}>
                          <Printer size={11} /> {t('dr.printManifestBtn')}
                        </button>
                      )}
                      {onboardRoster.length === 0 ? (
                        <p className="font-sans text-[12px] text-center py-4" style={{ color: '#7a857d' }}>{t('dr.noOneOnboardHint')}</p>
                      ) : onboardRoster.map((r) => {
                        const point = r.alight_request_lat != null ? { lat: r.alight_request_lat, lng: r.alight_request_lng! } : (r.alight_lat != null ? { lat: r.alight_lat, lng: r.alight_lng! } : null)
                        const kmAhead = point ? kmAheadOf(point.lat, point.lng) : null
                        const soon = kmAhead != null && kmAhead <= 5
                        return (
                          <div key={r.id} className="flex items-center gap-2.5 py-2" style={{ borderTop: '1px solid #f1f5f9' }}>
                            <span className="w-9 h-9 rounded-xl flex items-center justify-center shrink-0 font-sans text-[12.5px] font-bold text-white" style={{ backgroundImage: avatarBackground(r.id) }}>{r.name.trim().charAt(0).toUpperCase() || '?'}</span>
                            <div className="min-w-0 flex-1">
                              <p className="font-sans text-[12.5px] font-semibold truncate" style={{ color: '#16221c' }}>{r.name}</p>
                              <p className="font-sans text-[10.5px] truncate" style={{ color: '#7a857d' }}>{r.alight_request_lat != null ? t('dr.freeGpsAlightBadge') : (r.alight_label ?? '—')} · <span className="ltr-num">{r.seats}</span></p>
                            </div>
                            {r.announced_method === 'pay_at_boarding' && !r.fare_collected_at ? (
                              <button onClick={() => markFareCollected(r.id)} disabled={collectingFareId === r.id} className="shrink-0 rounded-full px-2.5 py-1 font-sans text-[10.5px] font-bold cursor-pointer disabled:opacity-50" style={{ background: '#fbf2de', color: '#b8862f' }}>
                                {collectingFareId === r.id ? t('action.loading') : <>{t('dr.markFareCollectedBtn')} <bdi dir="ltr" className="ltr-num">₨{Math.round(r.total_amount_pkr ?? 0)}</bdi></>}
                              </button>
                            ) : (
                              <span className="shrink-0 rounded-full px-2.5 py-1 font-sans text-[10.5px] font-bold" style={{ background: soon ? '#fbf2de' : '#e3f2ea', color: soon ? '#b8862f' : '#14523c' }}>{soon ? t('dr.riderStateSoon') : t('dr.riderStateOn')}</span>
                            )}
                          </div>
                        )
                      })}
                    </div>
                    )}
                  </div>

                  <div className="rounded-2xl p-3 flex flex-col gap-2" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                    {/* Recheck, 2026-12-23, item B12: this full-width bar
                        used to repeat the exact same سفر شروع/لائیو
                        toggle the topbar pill above now owns -- gone,
                        the pill is the one control for it. */}
                    {tripActive ? (
                      <div className="grid grid-cols-2 gap-2">
                        <button onClick={() => { setShowTripPopup(false); setTab('trip') }} className="py-2.5 rounded-full font-sans text-[12.5px] font-semibold cursor-pointer" style={{ background: '#fff', border: '1px solid #cfc9b6', color: '#4a564e' }}>{t('dr.openStopDeskBtn')}</button>
                        <button onClick={() => setShowEndTripConfirm(true)} disabled={endingTrip} className="py-2.5 rounded-full font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50" style={{ background: 'linear-gradient(180deg,#c73c3c,#b32b2b)', color: '#fff' }}>{endingTrip ? t('action.loading') : t('dr.endTripBtn')}</button>
                      </div>
                    ) : (
                      <>
                        {/* L22, Dec 27 fix order: this button used to
                            stay enabled hours before departure with no
                            hint at all -- a tap would just fail server-
                            side (start_route_run's own 2-hour cutoff).
                            Mirrors that same real threshold client-side
                            (outbound only -- preTripMinutes is derived
                            from departure_time, which this page never
                            fetches for the return leg) so the state
                            shown matches what a tap does, instead of
                            only disabling after a failed attempt. Only
                            gates "too early", never "too late" --
                            start_route_run has no late-side cutoff. */}
                        {/* H5, overnight order Dec 28: this popup's own
                            disabled check never read routeLateness at
                            all -- on a day staff marked "did not run",
                            the Trip tab's Start correctly disabled but
                            this shortcut stayed enabled for the same
                            route/day. Same three checks as the Trip
                            tab's own Start button below. */}
                        {renderSecondDriverStatus(secondDriverStatus)}
                        {/* Part E Stage E3, D5.1: start_route_run (1362)
                            has always required today's passing check
                            before it lets a trip start -- this makes
                            that an actual step in the sequence instead
                            of a server error after a tap on Start. */}
                        {!vehicleCheckPassedToday ? (
                          <button onClick={() => setShowVehicleCheck(true)} className="w-full flex items-center justify-center gap-2 py-3 rounded-full font-sans text-[13px] font-bold cursor-pointer" style={{ background: '#b45309', color: '#fff' }}>
                            <Wrench size={14} /> {t('dr.vehicleCheckBtn')}
                          </button>
                        ) : (
                          <>
                            <button onClick={() => startRoute()} disabled={startingRoute || tooEarlyToStart || needsSecondDriver || routeLateness?.state === 'not_run' || routeLateness?.state === 'not_scheduled_today' || (startStakeInfo?.applies && !startStakeInfo.can_afford)} className="w-full flex items-center justify-center gap-2 py-3 rounded-full font-sans text-[13px] font-bold cursor-pointer disabled:opacity-50" style={{ background: '#166534', color: '#fff' }}>
                              <Play size={14} /> {startingRoute ? t('action.loading') : t('dr.startRouteBtn')}
                            </button>
                            {tooEarlyToStart && (
                              <p className="font-sans text-[10.5px] text-[#94a3b8] text-center">
                                {t('dr.startRouteTooEarlyHint').replace('{time}', fmtDepartureTime(minusTwoHours(routes.find((r) => r.id === routeId)?.departure_time ?? '00:00:00')))}
                              </p>
                            )}
                          </>
                        )}
                      </>
                    )}
                  </div>
                  </>
                  )}
                  </>
                  )
              })()}
            </div>

            {/* Chat — on-demand now, not a permanently-expanded footer.
                Lightening pass, 2026-12-05: real feedback was that the
                full log + quick chips + input was taking fixed vertical
                space on every trip whether or not there was anything to
                say, directly competing with the map/KPI/alerts a driver
                actually needs while moving. Collapsed to a single bar by
                default; chatUnseen (declared up top) surfaces a badge
                for messages that arrived while it was closed, so closing
                it never means missing something. */}
            <div className="shrink-0 flex flex-col" style={{ borderTop: '1px solid #e2ded0', background: '#faf8f2' }}>
              <button type="button" onClick={() => setChatOpen((v) => !v)} className="w-full flex items-center gap-1.5 px-3 py-2.5 cursor-pointer">
                <MessageCircle size={13} style={{ color: '#14523c' }} />
                <p className="font-sans text-[11px] font-bold flex-1 text-start" style={{ color: '#14523c' }}>{t('dr.tripChatHeading')}</p>
                {chatUnseen > 0 && !chatOpen && <span className="rounded-full px-1.5 py-0.5 font-sans text-[9.5px] font-bold ltr-num text-white" style={{ background: '#c73c3c' }}>{chatUnseen}</span>}
                {chatMessages.length > 0 && <span className="rounded-full px-1.5 py-0.5 font-sans text-[9.5px] font-bold ltr-num" style={{ background: '#eeece3', color: '#4a564e' }}>{chatMessages.length}</span>}
                {chatOpen ? <ChevronDown size={14} style={{ color: '#7a857d' }} /> : <ChevronUp size={14} style={{ color: '#7a857d' }} />}
              </button>
              {chatOpen && (
              <>
              <div ref={chatScrollRef} className="flex flex-col gap-2 px-3 pt-1.5 pb-1 overflow-y-auto scroll-smooth" style={{ maxHeight: 170 }}>
                {chatMessages.length === 0 ? (
                  <p className="font-sans text-[10.5px] text-center py-3" style={{ color: '#7a857d' }}>{t('dr.noChatMessagesHint')}</p>
                ) : chatMessages.map((m) => (
                  <div key={m.id} className="max-w-[82%] rounded-2xl px-3 py-2" style={m.is_me
                    ? { alignSelf: 'flex-end', background: 'linear-gradient(180deg,#2a8a63,#1c6a4c)', color: '#fff', borderStartStartRadius: 16, borderEndEndRadius: 5, boxShadow: '0 1px 4px rgba(20,82,60,.25)' }
                    : { alignSelf: 'flex-start', background: '#fff', border: '1px solid #e2ded0', color: '#16221c', borderStartEndRadius: 16, borderEndStartRadius: 5, boxShadow: '0 1px 3px rgba(0,0,0,.05)' }}>
                    {!m.is_me && <p className="font-sans text-[9.5px] font-bold mb-0.5" style={{ color: '#14523c' }}>{m.sender_name}</p>}
                    <p className="font-sans text-[12.5px] leading-snug">{m.body}</p>
                    <p className="font-sans text-[8.5px] mt-1 text-end" style={{ color: m.is_me ? 'rgba(255,255,255,.65)' : '#9ca8a0' }} dir="auto">
                      {fmtDepartureTime(new Date(m.created_at).toTimeString().slice(0, 8))}
                    </p>
                  </div>
                ))}
              </div>
              <div className="flex gap-2 overflow-x-auto px-4 pt-2" style={{ scrollbarWidth: 'none' }}>
                {QUICK_CHIPS.map((c) => (
                  <button key={c} onClick={() => sendChat(c)} disabled={chatSending} className="shrink-0 whitespace-nowrap rounded-full px-3 py-1.5 font-sans text-[11px] cursor-pointer disabled:opacity-50" style={{ background: '#fff', border: '1px solid #cfc9b6', color: '#4a564e' }}>{c}</button>
                ))}
              </div>
              <div className="flex items-center gap-2 p-2.5">
                <input value={chatInput} onChange={(e) => setChatInput(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter') sendChat() }} placeholder={t('dr.chatPlaceholder')} className="flex-1 px-3.5 py-2.5 rounded-full font-sans text-[13px]" style={{ background: '#fff', border: '1px solid #cfc9b6', color: '#16221c' }} />
                {/* Recheck, 2026-12-23, item B13: a dark-green gradient
                    at low opacity read as "disabled" even with text
                    typed in -- now plain muted grey until there's
                    something to send, full brand green the moment
                    there is, so the one state that's actually tappable
                    is the one that looks it. */}
                <button onClick={() => sendChat()} disabled={chatSending || !chatInput.trim()} className="w-10 h-10 rounded-full flex items-center justify-center cursor-pointer disabled:cursor-default shrink-0 transition-colors" style={chatInput.trim() ? { backgroundImage: 'linear-gradient(145deg,#2a8a63,#14523c)', color: '#fff' } : { background: '#e5e2d0', color: '#9ca8a0' }}><Send size={16} /></button>
              </div>
              </>
              )}
            </div>
          </div>
        </div>
        )
      })()}
      {/* Real gap found live, 2026-11-27: this standalone screen (no
          portal sidebar/header by design — my-vehicle/layout.tsx
          permanently redirects a fleet's own employee-driver here, away
          from the dashboard shell) had zero navigation anywhere in the
          whole file — a driver who landed here had no way to sign out
          or change their password at all. /portal/account (sign-out,
          profile link) and /portal/profile (password change) already
          exist and already work; they were just unreachable from this
          one dead-end screen. */}
      {/* Wrapped in its own card, 2026-12-04: this row used to sit as bare
          text directly under the system status bar (no safe-area padding
          anywhere on this standalone screen, no background band like
          every other portal page's sticky header gets from
          (dashboard)/layout.tsx) — real report, looked broken/unfinished
          next to the rest of the app. Padding moved to the shared outer
          wrapper above; this card now gives the title row the same visual
          weight as every FleetPanel below it instead of floating loose. */}
      {/* Dark-green app-bar look, 2026-12-05: reskinned to match a
          reference driver-app mockup directly compared live (green
          header bar, white title/icon) — was a plain white card with
          dark-green text, which read as a generic portal panel rather
          than a real app's top bar. Same dp-primary token the public
          site's own BottomNav.tsx already uses, not a one-off hex. */}
      <div className="flex items-center justify-between gap-2 bg-dp-primary rounded-2xl px-3.5 py-3">
        <div className="flex items-center gap-1.5 min-w-0">
          {openMobileNav && (
            <button type="button" onClick={openMobileNav} aria-label={t('g.toggleMenu')} className="md:hidden shrink-0 w-8 h-8 rounded-full bg-white/10 flex items-center justify-center text-white cursor-pointer">
              <Menu size={16} />
            </button>
          )}
          <h1 className="t-title text-white flex items-center gap-2 truncate"><Bus size={19} /> {t('dr.appTitle')}</h1>
        </div>
        <div className="flex items-center gap-1.5 shrink-0">
          {/* SOS as a persistent top-bar button (design brief, step 1) --
              same setShowEmergency trigger the Quick Actions tile used to
              call; moved here so it's reachable from every tab, not just
              Home, and removed from the tile grid below so there's one
              SOS entry point, not two. */}
          <button
            type="button"
            onClick={() => setShowEmergency(true)}
            aria-label={t('dr.sosAlertLabel')}
            className="min-w-[44px] min-h-[44px] px-3 rounded-full flex items-center justify-center gap-1 cursor-pointer"
            style={{ background: '#c73c3c', color: '#fff' }}
          >
            <Siren size={16} /><span className="font-sans text-[12px] font-bold ltr-num">SOS</span>
          </button>
          {/* Opens the new in-page My Profile overlay (mockup match)
              instead of navigating away to the generic /portal/account
              catch-all -- that page is a 25-item list built for every
              OTHER portal role, not this driver-specific one. */}
          <button type="button" onClick={() => { setShowProfile(true); setProfileSection(null) }} aria-label={t('dr.accountLinkAlt')} className="shrink-0 w-9 h-9 rounded-full bg-white/10 flex items-center justify-center text-white cursor-pointer">
            <UserCog size={17} />
          </button>
        </div>
      </div>

      {tab === 'home' && (
        <>
          {/* Trip card, moved to the top of Home (recheck, 2026-12-23):
              this used to be a "My Routes" list far down the page, each
              row just a small link into the Trip tab -- a driver's
              actual trip wasn't the first thing Home showed. Same
              routes/activeRouteIds state, same setRouteId+setTab('trip')
              navigation (Trip tab still owns the real gating -- chalan
              loaded, stake check, already-started vs not -- this is
              still just a bigger, earlier doorway into it, not a second
              copy of that logic). One full-width button per route: most
              drivers have exactly one, but a co-driver or two-way route
              can mean more than one, and each still deserves the same
              treatment rather than only the first being promoted. */}
          {routes.length === 0 ? (
            <FleetPanel>
              <FleetPanelBody className="p-4 flex flex-col items-center gap-2 text-center">
                <MapPin size={22} style={{ color: '#94a3b8' }} />
                <p className="font-sans text-[12px] text-[#94a3b8]">{t('dr.noRouteAssignedHint')}</p>
              </FleetPanelBody>
            </FleetPanel>
          ) : (
            <div className="flex flex-col gap-3">
              {routes.map((r) => {
                const isLive = activeRouteIds.has(r.id)
                // H5, overnight order Dec 28: this card's "Start Trip"
                // button used to render identically whether departure
                // was 9 hours away or 9 minutes away -- the real >120min
                // gate (tooEarlyToStart) only ever lived on the Trip
                // tab's own Start button, one tap further in. Mirrors
                // that same outbound-only formula (every route here is
                // still pre-start, so the relevant leg is always the
                // upcoming outbound departure) using data already on
                // hand in this list, no extra fetch needed. Still
                // navigates either way -- the Trip tab is where the
                // actual Start gate and its full reason text live.
                // Round 7, item 13: this card always showed the route's
                // static outbound origin/destination/departure_time, even
                // on a day whose scheduled leg for THIS route is actually
                // the return leg -- a return-only day (QA-COA-03's own Dec
                // 30: departs Karachi 15:00, no outbound that day) showed
                // the outbound "Peshawar -> Karachi 2:00 PM" instead. The
                // job-calendar panel below already computes this correctly
                // per date (Round 6 item 3's is_return_leg fix); reuse its
                // same entry for today instead of re-deriving it here.
                const todayJob = jobCalendar.find((j) => j.route_id === r.id && j.the_date === today())
                const displayRoute = todayJob
                  ? { origin: todayJob.origin, destination: todayJob.destination, origin_ur: todayJob.origin_ur, destination_ur: todayJob.destination_ur, departure_time: todayJob.departure_time }
                  : r
                const minsUntilDeparture = isLive ? null : minutesUntilDeparture(displayRoute.departure_time ?? null)
                const startsTooEarly = !isLive && minsUntilDeparture != null && minsUntilDeparture > 120
                return (
                  <FleetPanel key={r.id}>
                    <FleetPanelBody className="p-4 flex flex-col gap-3">
                      <div className="flex items-center gap-2.5">
                        <span className="shrink-0 w-10 h-10 rounded-xl flex items-center justify-center text-white" style={{ background: 'linear-gradient(145deg,#1c6a4c,#0f3d2e)' }}><Bus size={18} /></span>
                        <div className="min-w-0 flex-1">
                          <RouteLabel from={cityFrom(displayRoute)} to={cityTo(displayRoute)} className="font-sans text-[13.5px] font-bold text-[#1e293b]" />
                          <p className="font-sans text-[11px] text-[#94a3b8] mt-0.5"><span className="ltr-num" dir="auto">{r.vehicle_number || r.vehicle_type}</span>{displayRoute.departure_time ? <><span className="mx-1.5 opacity-60">·</span><span dir="auto">{fmtDepartureTime(displayRoute.departure_time)}</span></> : null}</p>
                        </div>
                        <div className="shrink-0 flex items-center gap-1.5">
                          {r.is_co_driver && <FleetStatusPill tone="blue">{t('dr.coDriverLabel')}</FleetStatusPill>}
                          {isLive && <FleetStatusPill tone="green">{t('dr.liveSharingOnLabel')}</FleetStatusPill>}
                        </div>
                      </div>
                      {!isLive && renderSecondDriverStatus(homeSecondDriverWarnings[r.id] ?? null)}
                      <button type="button" onClick={() => { setRouteId(r.id); setTab('trip') }}
                        className="w-full h-[52px] shrink-0 rounded-xl flex items-center justify-center gap-2 font-sans text-[14px] font-bold text-white cursor-pointer"
                        style={{ background: startsTooEarly ? '#94a3b8' : 'linear-gradient(180deg,#1c6a4c,#0f3d2e)' }}>
                        <Play size={16} /> {isLive ? t('dr.openLiveTripBtn') : startsTooEarly ? t('dr.startsInHint').replace('{time}', formatMinutesDuration(minsUntilDeparture!, t)) : t('dr.startTripHomeBtn')}
                      </button>
                    </FleetPanelBody>
                  </FleetPanel>
                )
              })}
            </div>
          )}

          {/* Item 4.8, Dec 28 design pass: dropped both the Quick
              Actions panel and the 6-tile shortcut grid that used to
              sit here (2026-12-05) -- real clutter, and 4 of those 6
              tiles were already pure duplicates of other nav (Live
              Map/Ride Now open the same popup the Trip tab's own card
              does; Passengers/Cash Settlement just switched to tabs
              the bottom nav already reaches directly). The two tiles
              that weren't reachable any other way (Vehicle Check,
              Safety) plus Contact Support now live in the Profile
              overlay instead, next to Salary/Documents -- see that
              overlay's own note. Report Issue needed no new home at
              all: it's the same wa.me message the app-wide
              FloatingWhatsAppButton (root layout) already sends. */}

          <FleetPanel>
            <FleetPanelHead icon={<Clock size={14} />} title={t('dr.attendanceHeading')}
              action={attendance?.checked_in ? <FleetStatusPill tone="green">{t('dr.checkedInStatusLabel')}</FleetStatusPill> : undefined} />
            <FleetPanelBody className="p-3.5 flex flex-col gap-2">
              {!attendance?.has_terminal ? (
                <p className="font-sans text-[12px] text-[#94a3b8]">{t('dr.attendanceNoTerminalHint')}</p>
              ) : (
                <>
                  <p className="font-sans text-[12px] text-[#1e293b]">
                    {attendance.checked_in
                      ? t('dr.attendanceCheckedInHint').replace('{terminal}', attendance.counter_name
                          ? (isUrdu && attendance.counter_name_ur && attendance.counter_city_ur ? `${attendance.counter_name_ur} · ${attendance.counter_city_ur}` : `${attendance.counter_name} · ${attendance.counter_city}`)
                          : attendance.counter_city ?? '').replace('{time}', attendance.since ? formatTime12(new Date(attendance.since)) : '')
                      : t('dr.attendanceNotCheckedInHint')}
                  </p>
                  {attendance.checked_in ? (
                    <button onClick={doCheckOut} disabled={checkingAttendance} className="flex items-center justify-center gap-1.5 py-2.5 rounded-xl border border-[#e5e2d0] font-sans text-[12.5px] font-semibold text-[#b91c1c] cursor-pointer disabled:opacity-50">
                      <LogOut size={14} /> {checkingAttendance ? t('dr.gettingLocationHint') : t('dr.checkOutBtn')}
                    </button>
                  ) : (
                    <button onClick={doCheckIn} disabled={checkingAttendance} className="flex items-center justify-center gap-1.5 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
                      <LogIn size={14} /> {checkingAttendance ? t('dr.gettingLocationHint') : t('dr.checkInBtn')}
                    </button>
                  )}
                </>
              )}
            </FleetPanelBody>
          </FleetPanel>

          {/* 942: "when and where is my next job" — merges my own
              default routes with any day I've been roster-assigned to
              cover someone else's, and my own upcoming leave days. */}
          {(jobCalendar.length > 0 || leaveDays.length > 0) && (() => {
            const shortDate = (d: string) => formatUrduDateShort(new Date(d + 'T00:00:00'), true)
            const overrideJobs = jobCalendar.filter((j) => j.via === 'roster_override')
            const defaultJobs = jobCalendar.filter((j) => j.via !== 'roster_override')
            // Round 6 live check, item 3: my_driver_job_calendar already
            // returns is_return_leg per entry, but this grouped purely
            // by route_id -- outbound and return legs share the same
            // route_id, so every return day silently merged into
            // whichever leg's entry happened to sort first for the
            // week, showing only that leg's origin/destination/time
            // for every date in the group.
            const groups = new Map<string, JobCalendarEntry[]>()
            for (const j of defaultJobs) {
              const key = `${j.route_id}|${j.is_return_leg}`
              groups.set(key, [...(groups.get(key) ?? []), j])
            }
            return (
            <FleetPanel>
              <FleetPanelHead icon={<CalendarDays size={14} />} title={t('dr.jobCalendarHeading')} description={t('dr.jobCalendarDesc')} />
              <div className="flex flex-col divide-y divide-[#f1f5f9]">
                {[...groups.entries()].map(([routeId, days]) => {
                  const first = days[0]
                  const isOpen = expandedJobRoutes.has(routeId)
                  return (
                    <div key={routeId}>
                      <button
                        type="button"
                        onClick={() => {
                          // Round 6 live check, item 5 (dead taps): a
                          // single-day entry had no expand to toggle, so
                          // this button did nothing at all -- opens the
                          // Trip tab for that route/direction instead,
                          // same setRouteId+setTab('trip') the home-tab
                          // shortcuts already use.
                          if (days.length > 1) {
                            setExpandedJobRoutes((prev) => {
                              const next = new Set(prev)
                              if (next.has(routeId)) next.delete(routeId); else next.add(routeId)
                              return next
                            })
                          } else {
                            setRouteId(first.route_id)
                            setDirection(first.is_return_leg ? 'return' : 'outbound')
                            setTab('trip')
                          }
                        }}
                        className="w-full px-3.5 py-2.5 flex items-center justify-between gap-2 text-start cursor-pointer"
                      >
                        <div className="min-w-0">
                          <RouteLabel from={cityFrom(first)} to={cityTo(first)} className="font-sans text-[12.5px] font-semibold text-[#1e293b]" />
                          <p className="font-sans text-[10.5px] text-[#94a3b8]">
                            <span dir="auto">{shortDate(first.the_date)}</span>
                            {first.departure_time ? <><span className="mx-1.5 opacity-60">·</span><span dir="auto">{fmtDepartureTime(first.departure_time)}</span></> : null}<span className="mx-1.5 opacity-60">·</span><span className="ltr-num" dir="auto">{first.vehicle_number || first.vehicle_type}</span>
                            {days.length > 1 ? <><span className="mx-1.5 opacity-60">·</span><span dir="auto">{t('dr.jobCalendarMoreDays').replace('{n}', String(days.length - 1)).replace('{date}', shortDate(days[days.length - 1].the_date))}</span></> : null}
                          </p>
                        </div>
                        {days.length > 1 && (isOpen ? <ChevronUp size={15} style={{ color: '#94a3b8' }} /> : <ChevronDown size={15} style={{ color: '#94a3b8' }} />)}
                      </button>
                      {isOpen && days.length > 1 && (
                        <div className="pb-1.5 flex flex-col">
                          {days.slice(1).map((j) => (
                            <p key={j.the_date} className="px-3.5 py-1.5 font-sans text-[11px] text-[#7a857d]" dir="auto" style={{ paddingInlineStart: '2.25rem' }}>{shortDate(j.the_date)}</p>
                          ))}
                        </div>
                      )}
                    </div>
                  )
                })}
                {overrideJobs.map((j) => (
                  <div key={`${j.route_id}|${j.the_date}`} className="px-3.5 py-2.5 flex items-center justify-between gap-2">
                    <div className="min-w-0">
                      <RouteLabel from={cityFrom(j)} to={cityTo(j)} className="font-sans text-[12.5px] font-semibold text-[#1e293b]" />
                      <p className="font-sans text-[10.5px] text-[#94a3b8]">
                        <span dir="auto">{shortDate(j.the_date)}</span>
                        {j.departure_time ? <><span className="mx-1.5 opacity-60">·</span><span dir="auto">{fmtDepartureTime(j.departure_time)}</span></> : null}<span className="mx-1.5 opacity-60">·</span><span className="ltr-num" dir="auto">{j.vehicle_number || j.vehicle_type}</span>
                      </p>
                    </div>
                    <FleetStatusPill tone="amber">{t('dr.coveringForLabel')}</FleetStatusPill>
                  </div>
                ))}
                {leaveDays.map((l) => (
                  <div key={l.the_date} className="px-3.5 py-2.5 flex items-center justify-between gap-2" style={{ background: '#FEF2F2' }}>
                    <p className="font-sans text-[12px] font-semibold text-[#b91c1c]">
                      {t('dr.onLeaveLabel')} · {shortDate(l.the_date)}{l.reason ? ` · ${l.reason}` : ''}
                    </p>
                  </div>
                ))}
              </div>
            </FleetPanel>
            )
          })()}
        </>
      )}

      {tab === 'trip' && (
        <>
          {routes.length > 1 && (
            <select value={routeId} onChange={(e) => setRouteId(e.target.value)} className="px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
              {routes.map((r) => <option key={r.id} value={r.id} dir={routeIsRtl(r) ? 'rtl' : 'ltr'}>{r.vehicle_number || r.vehicle_type} · {cityFrom(r)} {routeIsRtl(r) ? '←' : '→'} {cityTo(r)}</option>)}
            </select>
          )}
          {/* Segmented control, not two independent buttons -- real gap
              found live, 2026-12-04: a gap-2 row of two separately
              bordered/filled buttons reads as two unrelated controls, not
              one outbound/return toggle. One rounded track with the active
              side filled is the same affordance every other binary switch
              in the app already uses. */}
          {currentRoute?.is_two_way && (
            <div className="flex p-1 bg-[#F1F5F9] rounded-full">
              <button onClick={() => setDirection('outbound')} className={`flex-1 py-1.5 rounded-full font-sans text-[12px] font-bold cursor-pointer transition-colors ${direction === 'outbound' ? 'bg-[#166534] text-white shadow-sm' : 'text-[#64748b]'}`}>{t('mv.directionOutboundTab')}</button>
              <button onClick={() => setDirection('return')} className={`flex-1 py-1.5 rounded-full font-sans text-[12px] font-bold cursor-pointer transition-colors ${direction === 'return' ? 'bg-[#166534] text-white shadow-sm' : 'text-[#64748b]'}`}>{t('mv.directionReturnTab')}</button>
            </div>
          )}

          {loadingChalan ? (
            <div className="text-center py-8"><LoadingDots /></div>
          ) : !chalan ? (
            <p className="font-sans text-[12px] text-[#94a3b8] text-center py-8">{t('mv.noScheduleYetHint')}</p>
          ) : (
            <>
              {/* FleetKpiRow, not an extra bordered FleetPanelBody wrapper --
                  real gap found live: each FleetStat tile already draws its
                  own card border, so wrapping all three in a second
                  bg-white/border/rounded box nested them card-in-card-in-
                  card. Matches exactly how the Cash and Pay tabs below
                  already lay out their own stat rows. */}
              {/* valueClassName's text-[28px]!/font-extrabold! (Tailwind
                  v4 important-modifier syntax) deliberately override
                  FleetStat's own hardcoded text-[18px] -- recheck,
                  2026-12-23: these 3 numbers are the Trip tab's main
                  figures and read too small next to the sample page's
                  28px KPIs. Scoped to just these three, not FleetStat's
                  shared default, since Cash/Pay's own stat rows below
                  weren't part of that complaint. */}
              <FleetKpiRow cols={3}>
                <FleetStat label={t('mv.confirmedLabel')} icon={<Users2 size={12} />} value={chalan.total_confirmed_count} valueClassName="text-[28px]! font-extrabold! text-[#166534]" />
                <FleetStat label={t('mv.unconfirmedLabel')} icon={<Users2 size={12} />} value={chalan.total_unconfirmed_count} valueClassName="text-[28px]! font-extrabold! text-[#92400e]" />
                <FleetStat label={t('mv.cashLabel')} icon={<Wallet size={12} />} value={`₨${fmt(chalan.cash_collected_pkr)}`} valueClassName="text-[28px]! font-extrabold! text-[#1e293b]" />
              </FleetKpiRow>

              {chalan.run_started_at && !chalan.run_ended_at ? (
                <button onClick={() => setShowTripPopup(true)} className="flex items-center justify-between gap-2 px-3.5 py-2.5 rounded-2xl bg-[#102a36] text-white cursor-pointer">
                  <span className="flex items-center gap-2 font-sans text-[12.5px] font-bold"><Navigation size={14} /> {t('dr.openLiveTripBtn')}</span>
                  <FleetStatusPill tone={sharing ? 'green' : 'amber'}><Radio size={9} className={sharing ? 'animate-pulse' : ''} /> {sharing ? t('dr.liveSharingOnLabel') : t('dr.liveSharingOffLabel')}</FleetStatusPill>
                </button>
              ) : (
                <div className="flex flex-col gap-1.5">
                  {routeLateness?.state === 'not_run' ? (
                    <p className="font-sans text-[10.5px] rounded-lg px-2 py-1.5 bg-[#1f2937] text-white font-semibold">
                      {t('mv.scheduleNotRun')}{(isUrdu ? routeLateness.not_run_reason_ur : routeLateness.not_run_reason) ? ` — ${isUrdu ? routeLateness.not_run_reason_ur : routeLateness.not_run_reason}` : ''}
                    </p>
                  ) : routeLateness?.state === 'not_scheduled_today' ? (
                    // Retest 1.3: this direction's day doesn't match
                    // the route's schedule today -- same slot the
                    // 'not_run' badge above uses, routeRunState.ts's
                    // own label/Urdu text for this state. Round 6 live
                    // check, item 3: now that this is computed per-leg
                    // (route_direction_lateness), say which leg isn't
                    // running today instead of the generic "Not today".
                    <p className="font-sans text-[10.5px] rounded-lg px-2 py-1.5 bg-[#F1F5F9] text-[#64748b] font-semibold">
                      {t(direction === 'return' ? 'dr.noReturnToday' : 'dr.noOutboundToday')}
                    </p>
                  ) : routeLateness?.delay_minutes != null && (
                    <p className="font-sans text-[10.5px] rounded-lg px-2 py-1 bg-rose-50 text-rose-700 font-semibold">
                      {t('mv.delayedBadge').replace('{dur}', formatMinutesDuration(routeLateness.delay_minutes, t))}
                    </p>
                  )}
                  {startStakeInfo?.applies && (
                    <p className={`font-sans text-[10.5px] rounded-lg px-2 py-1 ${startStakeInfo.can_afford ? 'bg-white border border-[#e5e2d0] text-[#64748b]' : 'bg-rose-50 text-rose-700 font-semibold'}`}>
                      {t('mv.startingStakeNote').replace('{stake}', String(startStakeInfo.stake_pkr)).replace('{balance}', String(Math.round(startStakeInfo.balance_pkr)))}
                    </p>
                  )}
                  {renderSecondDriverStatus(secondDriverStatus)}
                  {/* L22, Dec 27 fix order: see tooEarlyToStart's own
                      comment above -- same fix, same caveat (outbound only). */}
                  {/* Part E Stage E3, D5.1: same gate as the Start
                      popup above -- see its own comment. */}
                  {!vehicleCheckPassedToday ? (
                    <button onClick={() => setShowVehicleCheck(true)} className="flex items-center justify-center gap-2 px-3.5 py-2.5 rounded-2xl text-white cursor-pointer" style={{ background: '#b45309' }}>
                      <Wrench size={14} /> <span className="font-sans text-[12.5px] font-bold">{t('dr.vehicleCheckBtn')}</span>
                    </button>
                  ) : (
                    <>
                      <button onClick={() => startRoute()} disabled={startingRoute || tooEarlyToStart || needsSecondDriver || routeLateness?.state === 'not_run' || routeLateness?.state === 'not_scheduled_today' || (startStakeInfo?.applies && !startStakeInfo.can_afford)}
                        className="flex items-center justify-center gap-2 px-3.5 py-2.5 rounded-2xl bg-[#166534] text-white cursor-pointer disabled:opacity-50">
                        <Play size={14} /> <span className="font-sans text-[12.5px] font-bold">{startingRoute ? t('action.loading') : t('dr.startRouteBtn')}</span>
                      </button>
                      {tooEarlyToStart && (
                        <p className="font-sans text-[10.5px] text-[#94a3b8] text-center">
                          {t('dr.startRouteTooEarlyHint').replace('{time}', fmtDepartureTime(minusTwoHours(routes.find((r) => r.id === routeId)?.departure_time ?? '00:00:00')))}
                        </p>
                      )}
                    </>
                  )}
                </div>
              )}

              <FleetPanel>
                <FleetPanelHead icon={<ClipboardCheck size={14} />} title={t('mv.terminalStopDeskHeading')} description={isLockedToOwnTerminal ? t('mv.yourTerminalHint') : undefined} />
                <FleetPanelBody className="flex flex-col gap-2 p-2.5">
                  {/* Part E Stage E3, D5.3: "'سکین کریں' button at the
                      top (same scanner as S-3)." See handleScan's own
                      comment above for the real RPC reuse. */}
                  <button type="button" onClick={() => setShowScanner(true)} disabled={scanLoading} className="w-full flex items-center justify-center gap-2 py-2.5 rounded-xl font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50" style={{ background: '#102a36', color: '#fff' }}>
                    <ScanLine size={14} /> {scanLoading ? t('action.loading') : t('dr.scanTicketBtn')}
                  </button>
                  {visibleStopOptions.length === 0 ? (
                    <p className="font-sans text-[12px] text-[#94a3b8] text-center py-4">{t('mv.noTerminalAssignedHint')}</p>
                  ) : (
                    <>
                      {!isLockedToOwnTerminal && (
                        <select value={selectedStopKey} onChange={(e) => setSelectedStopKey(e.target.value)} className="px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                          {visibleStopOptions.map((o) => <option key={o.key} value={o.key}>{o.label}</option>)}
                        </select>
                      )}
                      {deskQueue.length === 0 ? (
                        <p className="font-sans text-[12px] text-[#94a3b8] text-center py-4">{t('mv.noBookingsFoundHint')}</p>
                      ) : (
                        <div className="flex flex-col divide-y divide-[#f1f5f9] -mx-2.5">{deskQueue.map(renderDeskRow)}</div>
                      )}
                      {alreadyClosed ? (
                        <p className="font-sans text-[11.5px] text-[#166534] font-semibold text-center py-2 bg-[#F0FDF4] rounded-lg">{t('mv.stopAlreadyClosedHint')}</p>
                      ) : (
                        <div className="flex flex-col gap-2 pt-2 border-t border-[#f1f5f9]">
                          {/* Real bug reported live, 2026-11-27 ("lol look at
                              this screen") — both fields default their value
                              to the literal string '0' (so p_driver_advance_pkr/
                              p_other_cash_pkr never choke on an empty input),
                              but the only label either one ever had was its own
                              placeholder — which an input only ever shows while
                              its value is genuinely empty. With a real default
                              value already sitting in the box, the placeholder
                              could never once render, so the driver saw two
                              bare "0" boxes with no indication of what either
                              one meant. Real, visible labels added, matching
                              the FleetFormField convention this same screen
                              already uses one panel below for the walk-up
                              passenger form. */}
                          <div className="grid grid-cols-2 gap-2">
                            <div>
                              <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.driverAdvanceLabel')}</label>
                              <input type="number" min="0" value={advanceInput} onChange={(e) => setAdvanceInput(e.target.value)} className="w-full px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                            </div>
                            <div>
                              <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.otherCashPaymentLabel')}</label>
                              <input type="number" min="0" value={otherCashInput} onChange={(e) => setOtherCashInput(e.target.value)} className="w-full px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                            </div>
                          </div>
                          <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.stopChallanNoteLabel')}</label>
                          <input value={stopNoteInput} onChange={(e) => setStopNoteInput(e.target.value)} placeholder="" className="px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
                          {/* B22, Dec 29 fix order: closing boarding at the
                              origin stop had no time gate at all -- a
                              driver/staffer could close it (and no-show
                              every waiting passenger) the moment a route
                              was scheduled, up to 12h+ before departure.
                              Only the origin stop is gated: an
                              intermediate stop's "close boarding" is
                              about that stop's own arrival, not the
                              route's overall departure, so tooEarlyToStart
                              (outbound-only, same L22 caveat) doesn't
                              apply there. */}
                          <button onClick={closeStop} disabled={closing || (isOriginSelected && tooEarlyToStart)} className="py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">{closing ? t('action.loading') : t('mv.closeStopBtn')}</button>
                          {isOriginSelected && tooEarlyToStart && (
                            <p className="font-sans text-[10.5px] text-[#94a3b8] text-center">
                              {t('dr.closeStopTooEarlyHint').replace('{time}', fmtDepartureTime(minusTwoHours(routes.find((r) => r.id === routeId)?.departure_time ?? '00:00:00')))}
                            </p>
                          )}
                        </div>
                      )}
                    </>
                  )}
                </FleetPanelBody>
              </FleetPanel>

              <FleetPanel>
                <FleetPanelHead icon={<Plus size={14} />} title={t('mv.addWalkupPassengerHeading')} />
                <FleetPanelBody>
                  <FleetFormGrid>
                    <FleetFormField label={t('mv.passengerNameLabel')} full>
                      <input value={walkupName} onChange={(e) => setWalkupName(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
                    </FleetFormField>
                    <FleetFormField label={t('mv.passengerMobileOptionalLabel')} optional full>
                      <input type="tel" value={walkupMobile} onChange={(e) => setWalkupMobile(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                    </FleetFormField>
                    {direction !== 'return' && stops.length > 0 && (
                      <FleetFormField label={t('mv.alightStopLabel')} full>
                        <select value={walkupAlightStopId} onChange={(e) => setWalkupAlightStopId(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                          <option value="">{stopDisplayLabel(stops[stops.length - 1], t, isUrdu)}</option>
                          {stops.map((s) => <option key={s.id} value={s.id}>{stopDisplayLabel(s, t, isUrdu)}</option>)}
                        </select>
                      </FleetFormField>
                    )}
                    <FleetFormField label={t('mv.seatsSuffix')}>
                      <input type="number" min={1} value={walkupSeats} onChange={(e) => {
                        setWalkupSeats(e.target.value)
                        const n = Number(e.target.value) || 1
                        setWalkupGenders((prev) => Array.from({ length: n }, (_, i) => prev[i] || ''))
                      }} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                    </FleetFormField>
                    <FleetFormField label={t('mv.seatGenderPromptLabel')} full>
                      <div className="flex flex-col gap-1.5">
                        {walkupGenders.map((g, i) => (
                          <select key={i} value={g} onChange={(e) => setWalkupGenders((prev) => prev.map((x, j) => j === i ? e.target.value : x))}
                            className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                            {/* Section 4, Dec 28 design pass: this read
                                "Gender — Seat(s) 1" -- mv.seatsSuffix is
                                the plural-with-parenthetical label
                                ("seat(s)"), nonsensical paired with a
                                specific index. mv.seatNumberLabel gives
                                each row its own real "Seat {n}". */}
                            <option value="">{t('mv.seatNumberLabel').replace('{n}', String(i + 1))} — {t('mv.genderPlaceholder')}</option>
                            <option value="male">{t('mv.genderMale')}</option>
                            <option value="female">{t('mv.genderFemale')}</option>
                          </select>
                        ))}
                      </div>
                    </FleetFormField>
                    <FleetFormField label={t('mv.cashCollectedLabel')}>
                      <input type="number" value={walkupAmount} onChange={(e) => { setWalkupAmount(e.target.value); setWalkupAmountTouched(true) }} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                      {walkupSuggestedAmount != null && Number(walkupAmount || 0) !== walkupSuggestedAmount && (
                        <p className="font-sans text-[10.5px] text-[#b45309] mt-1">{t('mv.usualFareHint').replace('{amount}', fmt(walkupSuggestedAmount))}</p>
                      )}
                    </FleetFormField>
                    {walkupSuggestedAmount != null && Number(walkupAmount || 0) !== walkupSuggestedAmount && (
                      <FleetFormField label={t('mv.fareChangeReasonLabel')} full>
                        <input value={walkupOverrideReason} onChange={(e) => setWalkupOverrideReason(e.target.value)} placeholder={t('mv.fareChangeReasonPlaceholder')} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
                      </FleetFormField>
                    )}
                    <FleetFormField label="" full>
                      <button onClick={recordWalkup} disabled={savingWalkup} className="w-full bg-[#166534] text-white rounded-xl py-2.5 font-sans font-semibold text-[13.5px] cursor-pointer disabled:opacity-50">
                        {savingWalkup ? t('action.saving') : t('mv.recordWalkupBtn')}
                      </button>
                    </FleetFormField>
                  </FleetFormGrid>
                </FleetPanelBody>
              </FleetPanel>
            </>
          )}
        </>
      )}

      {tab === 'cash' && (
        <>
          <FleetKpiRow cols={2}>
            <FleetStat label={t('mv.cashInHandLabel')} icon={<Wallet size={12} />} value={cashInHand !== null ? `₨${fmt(cashInHand)}` : '—'} />
            <FleetStat label={t('mv.driverCashFloatLabel')} icon={<Banknote size={12} />} value={masterChallan ? `₨${fmt(masterChallan.driver_cash_float_pkr)}` : '—'} valueClassName={(masterChallan?.driver_cash_float_pkr ?? 0) > 0 ? 'text-[#b45309]' : 'text-[#166534]'} />
          </FleetKpiRow>

          {masterChallan && (
            <FleetPanel>
              <FleetPanelHead icon={<HandCoins size={14} />} title={t('mv.masterChallanHeading')} />
              <FleetPanelBody className="flex flex-col gap-2 p-2.5">
                <FleetKpiRow cols={2}>
                  <FleetStat label={t('mv.driverAdvancesLabel')} value={`₨${fmt(masterChallan.driver_advances_pkr)}`} valueClassName="text-[#1e293b]" />
                  <FleetStat label={t('mv.driverHandoversLabel')} value={`₨${fmt(masterChallan.driver_handovers_pkr)}`} valueClassName="text-[#1e293b]" />
                </FleetKpiRow>
                {masterChallan.handovers.length > 0 && (
                  <div className="flex flex-col divide-y divide-[#f1f5f9] mt-1">
                    {masterChallan.handovers.map((h) => (
                      <div key={h.id} className="py-1.5 flex items-center justify-between gap-2">
                        <span className="font-sans text-[12px] text-[#1e293b]">₨{fmt(h.amount_pkr)}{h.counter_city ? ` · ${h.counter_city}` : ''}</span>
                        <FleetStatusPill tone={h.status === 'confirmed' ? 'green' : 'amber'}>{h.status === 'confirmed' ? t('dr.confirmedHandoverLabel') : t('dr.pendingHandoverLabel')}</FleetStatusPill>
                      </div>
                    ))}
                  </div>
                )}
                <div className="flex flex-col gap-2 pt-2 border-t border-[#f1f5f9]">
                  <input type="number" min="0" value={handoverAmount} onChange={(e) => setHandoverAmount(e.target.value)} placeholder={t('mv.handoverAmountLabel')} className="px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                  <select value={handoverCounterId} onChange={(e) => setHandoverCounterId(e.target.value)} className="px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                    <option value="">{t('mv.handoverReceivedAtLabel')}</option>
                    {routeCounters.map((c) => <option key={c.id} value={c.id}>{(() => { const nm = isUrdu && c.name_ur ? c.name_ur : c.name; const ct = isUrdu && c.city_ur ? c.city_ur : c.city; return nm ? `${nm} · ${ct}` : ct })()}</option>)}
                  </select>
                  <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.handoverNoteLabel')}</label>
                  <input value={handoverNote} onChange={(e) => setHandoverNote(e.target.value)} placeholder="" className="px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
                  <button onClick={submitHandover} disabled={submittingHandover || !handoverCounterId || !handoverAmount} className="py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
                    {submittingHandover ? t('action.loading') : t('dr.submitHandoverBtn')}
                  </button>
                </div>
              </FleetPanelBody>
            </FleetPanel>
          )}
        </>
      )}

      {tab === 'pay' && payroll && (
        // dir now set once on the page's own root (see above) -- this tab
        // just inherits it.
        <>
          <FleetPanel>
            <FleetPanelHead icon={<Wallet size={14} />} title={t('dr.myPayHeading')} />
            <FleetPanelBody className="p-3.5 flex flex-col gap-2">
              {payroll.current_monthly_salary_pkr != null ? (
                <div className="flex items-center justify-between">
                  <span className="font-sans text-[11px] text-[#64748b]">{t('dr.currentSalaryLabel')}</span>
                  <span className="font-sans text-[14px] font-bold text-[#166534] ltr-num">{`₨${fmt(payroll.current_monthly_salary_pkr)}`}</span>
                </div>
              ) : (
                <div className="flex flex-col gap-0.5">
                  <span className="font-sans text-[11px] text-[#64748b]">{t('dr.currentSalaryLabel')}</span>
                  <span className="font-sans text-[12px] text-[#94a3b8]">{t('dr.noSalarySetHint')}</span>
                </div>
              )}
              <FleetKpiRow cols={2}>
                <FleetStat label={t('dr.commissionThisMonthLabel')} icon={<TrendingUp size={12} />} value={`₨${fmt(payroll.commission_this_month_pkr)}`} />
                <FleetStat label={t('dr.overtimeThisMonthLabel')} icon={<Clock size={12} />} value={`₨${fmt(payroll.overtime_this_month_pkr)}`} />
              </FleetKpiRow>
              {/* Part C / B23: real figures from recorded duty shifts
                  (driver_duty_shifts), not the manual log above --
                  computed overtime is at 2x the hourly rate derived
                  from the monthly salary (RTWO 1961 s.4, s.8). */}
              <FleetKpiRow cols={2}>
                <FleetStat label={t('dr.hoursDrivenThisMonthLabel')} icon={<Clock size={12} />} value={`${fmt(payroll.hours_driven_this_month)} ${t('dr.hoursUnit')}`} />
                <FleetStat
                  label={t('dr.restSinceLastDutyLabel')}
                  icon={<Clock size={12} />}
                  value={payroll.rest_hours_since_last_duty != null ? `${fmt(payroll.rest_hours_since_last_duty)} ${t('dr.hoursUnit')}` : '—'}
                  foot={payroll.rest_hours_since_last_duty == null ? t('dr.noDutyYetHint') : undefined}
                />
              </FleetKpiRow>
              {payroll.overtime_hours_this_month_computed > 0 && (
                <div className="flex items-center justify-between pt-1 border-t border-[#f1f5f9]">
                  <span className="font-sans text-[11px] text-[#64748b]">{t('dr.computedOvertimeLabel')}</span>
                  <span className="font-sans text-[12.5px] font-bold text-[#166534]"><bdi dir="ltr" className="ltr-num">{fmt(payroll.overtime_hours_this_month_computed)}</bdi> {t('dr.hoursUnit')} · <bdi dir="ltr" className="ltr-num">₨{fmt(payroll.overtime_pkr_this_month_computed)}</bdi></span>
                </div>
              )}
            </FleetPanelBody>
          </FleetPanel>

          {payroll.recent_overtime.length > 0 && (
            <FleetPanel>
              <FleetPanelHead title={t('dr.recentOvertimeHeading')} />
              <div className="flex flex-col divide-y divide-[#f1f5f9]">
                {payroll.recent_overtime.map((o) => (
                  <div key={o.id} className="px-3.5 py-2 flex items-center justify-between gap-2">
                    <span className="font-sans text-[12px] text-[#1e293b]"><bdi dir="ltr" className="ltr-num">{o.work_date}</bdi>{o.hours ? <> · <bdi dir="ltr" className="ltr-num">{o.hours}</bdi> {t('dr.hoursUnit')}</> : ''}</span>
                    <span className="font-sans text-[12px] font-bold text-[#166534] ltr-num">₨{fmt(Number(o.amount_pkr))}</span>
                  </div>
                ))}
              </div>
            </FleetPanel>
          )}

          {payroll.recent_commissions.length > 0 && (
            <FleetPanel>
              <FleetPanelHead title={t('dr.recentCommissionsHeading')} />
              <div className="flex flex-col divide-y divide-[#f1f5f9]">
                {payroll.recent_commissions.map((c) => (
                  <div key={c.id} className="px-3.5 py-2 flex items-center justify-between gap-2">
                    <span className="font-sans text-[12px] text-[#1e293b]"><bdi dir="ltr" className="ltr-num">{formatUrduDateShort(new Date(c.created_at))}</bdi> · <bdi dir="ltr" className="ltr-num">{c.seats}</bdi> {t('mv.seatsSuffix')}</span>
                    <span className="font-sans text-[12px] font-bold text-[#166534] ltr-num">₨{fmt(Number(c.amount_pkr))}</span>
                  </div>
                ))}
              </div>
            </FleetPanel>
          )}

          {payroll.recent_salary_payments.length > 0 && (
            <FleetPanel>
              <FleetPanelHead title={t('dr.recentSalaryPaymentsHeading')} />
              <div className="flex flex-col divide-y divide-[#f1f5f9]">
                {payroll.recent_salary_payments.map((s) => (
                  <div key={s.id} className="px-3.5 py-2 flex items-center justify-between gap-2">
                    <span className="font-sans text-[12px] text-[#1e293b] ltr-num">{s.paid_on}</span>
                    <span className="font-sans text-[12px] font-bold text-[#166534] ltr-num">₨{fmt(Number(s.amount_pkr))}</span>
                  </div>
                ))}
              </div>
            </FleetPanel>
          )}

          <FleetPanel>
            <FleetPanelHead icon={<MessageCircleQuestion size={14} />} title={t('dr.raiseQueryBtn')} />
            <FleetPanelBody className="p-3.5 flex flex-col gap-2">
              <textarea value={disputeNote} onChange={(e) => setDisputeNote(e.target.value)} rows={2} placeholder={t('dr.queryPlaceholder')} className="px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
              <button onClick={sendDispute} disabled={sendingDispute} className="py-2 rounded-xl border border-[#e5e2d0] font-sans text-[12.5px] font-semibold text-[#166534] cursor-pointer disabled:opacity-50">
                {sendingDispute ? t('action.loading') : t('dr.raiseQueryBtn')}
              </button>
            </FleetPanelBody>
          </FleetPanel>
        </>
      )}

      {/* Emergency screen, 2026-12-05: matches the reference mockup's own
          Emergency screen. "Call Now" is a plain tel: link (same real
          Rescue 1122 number Quick Actions' SOS tile already uses) --
          needs no backend. "Send Alert" calls the new
          send_driver_sos_alert RPC (mig 992), which really does notify
          the fleet owner/staff with the driver's live location. */}
      {showEmergency && (
        <div className="fixed inset-0 bg-black/60 z-[95] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={() => setShowEmergency(false)}>
          <div className="rounded-t-2xl sm:rounded-2xl w-full sm:max-w-[380px] overflow-hidden flex flex-col" style={{ background: '#fff' }} onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between gap-2 px-3.5 py-3" style={{ background: '#7f1d1d' }}>
              <p className="font-sans text-[14px] font-bold text-white">{t('dr.emergencyHeading')}</p>
              <button onClick={() => setShowEmergency(false)} aria-label={t('action.close')} className="w-7 h-7 rounded-lg flex items-center justify-center text-white cursor-pointer" style={{ background: 'rgba(255,255,255,.15)' }}><X size={15}/></button>
            </div>
            <div className="p-5 flex flex-col items-center gap-3 text-center">
              <span className="w-20 h-20 rounded-full flex items-center justify-center" style={{ background: '#fee2e2', color: '#dc2626' }}><Siren size={36} /></span>
              <p className="font-sans text-[15px] font-bold" style={{ color: '#16221c' }}>{t('dr.emergencyAssistanceLabel')}</p>
              <p className="font-sans text-[12px]" style={{ color: '#7a857d' }}>{t('dr.emergencyLocationHint')}</p>
              <a href="tel:1122" className="w-full flex items-center justify-center gap-2 py-3 rounded-xl font-sans text-[13.5px] font-bold text-white cursor-pointer mt-2" style={{ background: '#dc2626' }}>
                <Phone size={15} /> {t('dr.callNowBtn')}
              </a>
              <p className="font-sans text-[11px]" style={{ color: '#94a3b8' }}>{t('dr.orLabel')}</p>
              <button onClick={sendSosAlert} disabled={sendingAlert} className="w-full flex items-center justify-center gap-2 py-3 rounded-xl font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50" style={{ background: '#fff', border: '1px solid #e5e2d0', color: '#16221c' }}>
                <Send size={15} /> {sendingAlert ? t('action.loading') : t('dr.sendAlertBtn')}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Vehicle Check, 2026-12-05: matches the reference mockup's
          inspection-checklist screen. Real submit via
          submit_vehicle_inspection (mig 992) -- not a fake form with
          nowhere for the data to go.
          Dec 24 review (D3): every box now starts unticked (see the
          state/effect above) rather than copying the vehicle's last
          submission -- a failed item here now also blocks
          start_route_run server-side (1184) and already alerts the
          owner/fleet staff (submit_vehicle_inspection's own
          portal_notifications insert, unchanged). */}
      {showScanner && <BarcodeScannerModal onDetected={handleScan} onClose={() => setShowScanner(false)} />}

      {showVehicleCheck && (
        <div className="fixed inset-0 bg-black/60 z-[95] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={() => setShowVehicleCheck(false)}>
          <div className="rounded-t-2xl sm:rounded-2xl w-full sm:max-w-[420px] max-h-[90dvh] overflow-y-auto flex flex-col" style={{ background: '#f3f1e9' }} onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between gap-2 px-3.5 py-3 shrink-0" style={{ background: '#0f3d2e' }}>
              <p className="font-sans text-[14px] font-bold text-white flex items-center gap-2"><Wrench size={16} /> {t('dr.vehicleCheckHeading')}</p>
              <button onClick={() => setShowVehicleCheck(false)} aria-label={t('action.close')} className="w-7 h-7 rounded-lg flex items-center justify-center text-white cursor-pointer" style={{ background: 'rgba(255,255,255,.15)' }}><X size={15}/></button>
            </div>
            <div className="p-3.5 flex flex-col gap-3">
              <div className="rounded-xl p-3 flex items-center gap-3" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                <span className="w-12 h-12 rounded-xl flex items-center justify-center text-white shrink-0" style={{ background: 'linear-gradient(145deg,#1c6a4c,#0f3d2e)' }}><Bus size={22} /></span>
                <div className="min-w-0">
                  <p className="font-sans text-[13px] font-bold truncate">{currentRoute?.vehicle_number || currentRoute?.vehicle_type}</p>
                  <p className="font-sans text-[11px] text-[#7a857d] truncate">{t('dr.driverIdLabel')}: {user?.full_name}</p>
                </div>
              </div>

              {lastInspection && (
                <p className="font-sans text-[11px] text-[#7a857d]">
                  {t('dr.lastCheckLabel')}: {new Date(lastInspection.created_at).toLocaleString('en-US', { timeZone: 'Asia/Karachi', hour: '2-digit', minute: '2-digit', day: '2-digit', month: 'short' })}
                  {' · '}<span style={{ color: lastInspection.state === 'passed' ? '#166534' : lastInspection.state === 'failed' ? '#b91c1c' : '#b45309', fontWeight: 700 }}>
                    {t(lastInspection.state === 'passed' ? 'dr.lastCheckPassed' : lastInspection.state === 'failed' ? 'dr.lastCheckFailed' : 'dr.lastCheckIncomplete')}
                  </span>
                </p>
              )}

              <div className="rounded-2xl overflow-hidden" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                <div className="px-3.5 py-2.5" style={{ borderBottom: '1px solid #f1f5f9', background: '#faf8f2' }}>
                  <p className="font-sans text-[12.5px] font-bold">{t('dr.inspectionChecklistHeading')}</p>
                </div>
                <div className="p-2.5 flex flex-col gap-1.5">
                  {([
                    ['dr.tyresLabel', inspectionTyresStatus, setInspectionTyresStatus],
                    ['dr.lightsLabel', inspectionLightsStatus, setInspectionLightsStatus],
                    ['dr.brakesLabel', inspectionBrakesStatus, setInspectionBrakesStatus],
                    ['dr.mirrorsLabel', inspectionMirrorsStatus, setInspectionMirrorsStatus],
                    ['dr.documentsLabel', inspectionDocumentsStatus, setInspectionDocumentsStatus],
                  ] as [string, CheckStatus, (v: CheckStatus) => void][]).map(([labelKey, val, setter]) => (
                    <div key={labelKey} className="flex items-center justify-between gap-2 px-2.5 py-2 rounded-lg flex-wrap" style={{ background: '#F9F9F6' }}>
                      <span className="font-sans text-[12.5px]" style={{ color: '#16221c' }}>{t(labelKey)}</span>
                      {/* Item 4.8, Dec 28: these were plain icon-only circles
                          (aria-label only, nothing a sighted driver could
                          read) -- a red X and green check read clearly
                          enough on their own, but "not checked" has no
                          universal icon, so every state now carries its own
                          short text alongside the icon. */}
                      <div className="flex items-center gap-1">
                        <button type="button" onClick={() => setter('fail')}
                          className="flex items-center gap-1 pl-2 pr-2.5 h-7 rounded-full cursor-pointer"
                          style={{ background: val === 'fail' ? '#b91c1c' : '#eeece3', color: val === 'fail' ? '#fff' : '#94a3b8' }}>
                          <XCircle size={14} /><span className="font-sans text-[10.5px] font-semibold">{t('dr.checkFailLabel')}</span>
                        </button>
                        <button type="button" onClick={() => setter('not_checked')}
                          className="flex items-center gap-1 pl-2 pr-2.5 h-7 rounded-full cursor-pointer"
                          style={{ background: val === 'not_checked' ? '#b45309' : '#eeece3', color: val === 'not_checked' ? '#fff' : '#94a3b8' }}>
                          <Circle size={14} /><span className="font-sans text-[10.5px] font-semibold">{t('dr.checkNotCheckedLabel')}</span>
                        </button>
                        <button type="button" onClick={() => setter('pass')}
                          className="flex items-center gap-1 pl-2 pr-2.5 h-7 rounded-full cursor-pointer"
                          style={{ background: val === 'pass' ? '#166534' : '#eeece3', color: val === 'pass' ? '#fff' : '#94a3b8' }}>
                          <CheckCircle2 size={14} /><span className="font-sans text-[10.5px] font-semibold">{t('dr.checkPassLabel')}</span>
                        </button>
                      </div>
                    </div>
                  ))}
                  <div className="px-2.5 py-2">
                    {/* Item 4.8, Dec 28: ltr-num used to wrap this whole
                        paragraph, label text included -- that class sets
                        font-family to Geist Mono for the LTR digits it's
                        meant for, which has zero Urdu glyph coverage (same
                        root cause as the customer-mobile placeholder bug
                        documented above in globals.css). Scoped to just
                        the digit+% segment now; the label and "not set"
                        text (both real Urdu strings) render in the app's
                        normal font again. */}
                    <p className="font-sans text-[11px] mb-1" style={{ color: '#7a857d' }}>{t('dr.fuelLevelLabel')} ({inspectionFuelTouched ? <span className="ltr-num">{inspectionFuelPct}%</span> : t('dr.fuelLevelNotSetLabel')})</p>
                    {/* Real gap found live: this slider's thumb always sat
                        at the 50 the state defaults to, even while the
                        label above correctly says "not set" -- looked set
                        to half tank when it wasn't. Shows empty (0) until
                        actually touched; the untouched/no-opinion case is
                        still submitted as null via inspectionFuelTouched,
                        unchanged. */}
                    <input type="range" min={0} max={100} step={5} value={inspectionFuelTouched ? inspectionFuelPct : 0}
                      onChange={(e) => { setInspectionFuelPct(e.target.value); setInspectionFuelTouched(true) }}
                      className="w-full" style={{ opacity: inspectionFuelTouched ? 1 : 0.5 }} />
                  </div>
                </div>
              </div>

              <p className="font-sans text-[11px] mb-1" style={{ color: '#7a857d' }}>{t('dr.remarksOptionalLabel')}</p>
              <textarea value={inspectionRemarks} onChange={(e) => setInspectionRemarks(e.target.value)} rows={2} placeholder="" className="px-3 py-2.5 rounded-xl font-sans text-[13px]" style={{ background: '#fff', border: '1px solid #e2ded0' }} />

              <button onClick={submitVehicleInspection} disabled={submittingInspection} className="py-3 rounded-xl font-sans text-[13.5px] font-bold text-white cursor-pointer disabled:opacity-50" style={{ background: '#166534' }}>
                {submittingInspection ? t('action.loading') : t('dr.submitReportBtn')}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Safety & Incident, 2026-12-05: matches the reference mockup's
          incident-report screen. Real submit via report_vehicle_incident
          (mig 992), photo upload reuses the same ImageUpload component
          every other portal form already uses. */}
      {showSafetyIncident && (
        <div className="fixed inset-0 bg-black/60 z-[95] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={() => setShowSafetyIncident(false)}>
          <div className="rounded-t-2xl sm:rounded-2xl w-full sm:max-w-[420px] max-h-[90dvh] overflow-y-auto flex flex-col" style={{ background: '#f3f1e9' }} onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between gap-2 px-3.5 py-3 shrink-0" style={{ background: '#0f3d2e' }}>
              <p className="font-sans text-[14px] font-bold text-white flex items-center gap-2"><AlertTriangle size={16} /> {t('dr.safetyIncidentHeading')}</p>
              <button onClick={() => setShowSafetyIncident(false)} aria-label={t('action.close')} className="w-7 h-7 rounded-lg flex items-center justify-center text-white cursor-pointer" style={{ background: 'rgba(255,255,255,.15)' }}><X size={15}/></button>
            </div>
            <div className="p-3.5 flex flex-col gap-3">
              <div className="rounded-xl p-3 flex items-center gap-3" style={{ background: '#FBF2DE', border: '1px solid rgba(184,134,47,.3)' }}>
                <span className="w-10 h-10 rounded-full flex items-center justify-center shrink-0" style={{ background: '#d4a13c', color: '#2a1c05' }}><AlertTriangle size={18} /></span>
                <p className="font-sans text-[12px] font-semibold" style={{ color: '#8a6416' }}>{t('dr.reportAnIncidentLabel')}</p>
              </div>

              <div>
                <p className="font-sans text-[11px] mb-1" style={{ color: '#7a857d' }}>{t('dr.selectTypeLabel')}</p>
                <select value={incidentType} onChange={(e) => setIncidentType(e.target.value)} className="w-full px-3 py-2.5 rounded-xl font-sans text-[13px]" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                  <option value="">{t('dr.incidentTypePlaceholder')}</option>
                  <option value="accident">{t('dr.incidentTypeAccident')}</option>
                  <option value="breakdown">{t('dr.incidentTypeBreakdown')}</option>
                  <option value="other">{t('dr.incidentTypeOther')}</option>
                </select>
              </div>

              <div>
                <p className="font-sans text-[11px] mb-1" style={{ color: '#7a857d' }}>{t('dr.descriptionLabel')}</p>
                <textarea value={incidentDescription} onChange={(e) => setIncidentDescription(e.target.value)} rows={3} placeholder={t('dr.descriptionPlaceholder')} className="w-full px-3 py-2.5 rounded-xl font-sans text-[13px]" style={{ background: '#fff', border: '1px solid #e2ded0' }} />
              </div>

              <ImageUpload bucket="images" currentUrl={incidentPhotoUrl || undefined} onUpload={setIncidentPhotoUrl} label={t('dr.addPhotoLabel')} />

              <button onClick={reportVehicleIncident} disabled={submittingIncident} className="py-3 rounded-xl font-sans text-[13.5px] font-bold text-white cursor-pointer disabled:opacity-50" style={{ background: '#dc2626' }}>
                {submittingIncident ? t('action.loading') : t('dr.reportIncidentBtn')}
              </button>
            </div>
          </div>
        </div>
      )}

      {showEndTripConfirm && (
        <div className="fixed inset-0 bg-black/60 z-[96] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={() => setShowEndTripConfirm(false)}>
          <div className="rounded-t-2xl sm:rounded-2xl w-full sm:max-w-[420px] flex flex-col" style={{ background: '#f3f1e9' }} onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between gap-2 px-3.5 py-3 shrink-0" style={{ background: '#c73c3c' }}>
              <p className="font-sans text-[14px] font-bold text-white">{t('dr.endTripConfirmHeading')}</p>
              <button onClick={() => setShowEndTripConfirm(false)} aria-label={t('action.close')} className="w-7 h-7 rounded-lg flex items-center justify-center text-white cursor-pointer" style={{ background: 'rgba(255,255,255,.15)' }}><X size={15}/></button>
            </div>
            <div className="p-3.5 flex flex-col gap-3">
              <p className="font-sans text-[12.5px]" style={{ color: '#4a564e' }}>{t('dr.endTripConfirmSubHint')}</p>
              <div className="rounded-2xl p-3.5 flex flex-col gap-2.5" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                <div className="flex items-center justify-between gap-2">
                  <span className="font-sans text-[12.5px]" style={{ color: '#4a564e' }}>{t('dr.endTripOnboardLabel')}</span>
                  <span className="font-sans text-[14px] font-bold ltr-num">{onboardRoster.reduce((sum, r) => sum + r.seats, 0)}</span>
                </div>
                <div className="flex items-center justify-between gap-2">
                  <span className="font-sans text-[12.5px]" style={{ color: '#4a564e' }}>{t('dr.endTripCashLabel')}</span>
                  <span className="font-sans text-[14px] font-bold ltr-num" style={{ color: '#166534' }}>₨{fmt(chalan?.cash_collected_pkr ?? 0)}</span>
                </div>
                {masterChallan && (
                  <div className="flex items-center justify-between gap-2">
                    <span className="font-sans text-[12.5px]" style={{ color: '#4a564e' }}>{t('dr.endTripChallanLabel')}</span>
                    <span className="font-sans text-[14px] font-bold ltr-num">{masterChallan.closed_stops} / {masterChallan.total_stops}</span>
                  </div>
                )}
              </div>
              <div className="grid grid-cols-2 gap-2">
                <button onClick={() => setShowEndTripConfirm(false)} className="py-2.5 rounded-full font-sans text-[12.5px] font-bold cursor-pointer" style={{ background: '#fff', border: '1px solid #e2ded0', color: '#16221c' }}>{t('action.cancel')}</button>
                <button onClick={endTripNow} disabled={endingTrip} className="py-2.5 rounded-full font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50" style={{ background: 'linear-gradient(180deg,#c73c3c,#b32b2b)', color: '#fff' }}>{endingTrip ? t('action.loading') : t('dr.endTripBtn')}</button>
              </div>
            </div>
          </div>
        </div>
      )}

      {showManifest && (
        <div className="fixed inset-0 bg-black/60 z-[96] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={() => setShowManifest(false)}>
          <div className="rounded-t-2xl sm:rounded-2xl w-full sm:max-w-[480px] max-h-[85vh] flex flex-col" style={{ background: '#f3f1e9' }} onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between gap-2 px-3.5 py-3 shrink-0" style={{ background: '#14523c' }}>
              <p className="font-sans text-[14px] font-bold text-white">{t('dr.manifestTitle')}</p>
              <button onClick={() => setShowManifest(false)} aria-label={t('action.close')} className="w-7 h-7 rounded-lg flex items-center justify-center text-white cursor-pointer" style={{ background: 'rgba(255,255,255,.15)' }}><X size={15}/></button>
            </div>
            <div className="p-3.5 flex flex-col gap-3 overflow-y-auto">
              <div ref={manifestRef} className="rounded-2xl p-3.5 flex flex-col gap-2" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                <div className="flex items-center justify-between gap-2 pb-2" style={{ borderBottom: '1px solid #e2ded0' }}>
                  <div>
                    <p className="font-sans text-[13px] font-bold" style={{ color: '#16221c' }}><RouteLabel from={currentRoute ? cityFrom(currentRoute) : ''} to={currentRoute ? cityTo(currentRoute) : ''} /></p>
                    <p className="font-sans text-[10.5px]" style={{ color: '#7a857d' }}>{today()} · {currentRoute?.vehicle_number ?? '—'}</p>
                  </div>
                  <span className="font-sans text-[11px] font-bold px-2.5 py-1 rounded-full" style={{ background: '#e3f2ea', color: '#14523c' }}>{t('dr.manifestTotalLabel')}: <bdi dir="ltr" className="ltr-num">{onboardRoster.reduce((sum, r) => sum + r.seats, 0)}</bdi></span>
                </div>
                {onboardRoster.map((r, i) => (
                  <div key={r.id} className="flex items-center gap-2.5 py-1.5" style={{ borderBottom: i < onboardRoster.length - 1 ? '1px solid #f1f5f9' : 'none' }}>
                    <span className="w-5 h-5 rounded border shrink-0" style={{ borderColor: '#cfc9b6' }} />
                    <div className="min-w-0 flex-1">
                      <p className="font-sans text-[12.5px] font-semibold truncate" style={{ color: '#16221c' }}>{r.name}{r.mobile ? <span className="ltr-num font-normal" style={{ color: '#7a857d' }}> · {r.mobile}</span> : ''}</p>
                      <p className="font-sans text-[10.5px] truncate" style={{ color: '#7a857d' }}>{t('dr.manifestAlightLabel')} {r.alight_label ?? '—'}</p>
                    </div>
                    <span className="shrink-0 font-sans text-[12px] font-bold" style={{ color: '#4a564e' }}><bdi dir="ltr" className="ltr-num">{r.seats}</bdi> {t('dr.manifestSeatsLabel')}</span>
                  </div>
                ))}
              </div>
              <button onClick={() => { if (manifestRef.current) printNodeInPopup(manifestRef.current, t('dr.manifestTitle')) }} className="py-2.5 rounded-full font-sans text-[12.5px] font-bold cursor-pointer flex items-center justify-center gap-1.5" style={{ background: '#14523c', color: '#fff' }}>
                <Printer size={13} /> {t('dr.manifestPrintBtn')}
              </button>
            </div>
          </div>
        </div>
      )}

      {showLateStartForm && (
        <div className="fixed inset-0 bg-black/60 z-[96] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={() => setShowLateStartForm(false)}>
          <div className="rounded-t-2xl sm:rounded-2xl w-full sm:max-w-[420px] flex flex-col" style={{ background: '#f3f1e9' }} onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between gap-2 px-3.5 py-3 shrink-0" style={{ background: '#b45309' }}>
              <p className="font-sans text-[14px] font-bold text-white">{t('dr.lateStartConfirmHeading')}</p>
              <button onClick={() => setShowLateStartForm(false)} aria-label={t('action.close')} className="w-7 h-7 rounded-lg flex items-center justify-center text-white cursor-pointer" style={{ background: 'rgba(255,255,255,.15)' }}><X size={15}/></button>
            </div>
            <div className="p-3.5 flex flex-col gap-3">
              <p className="font-sans text-[12.5px]" style={{ color: '#4a564e' }}>
                {t('dr.lateStartConfirmHint').replace('{reason}', (isUrdu ? routeLateness?.not_run_reason_ur : routeLateness?.not_run_reason) ?? '')}
              </p>
              <textarea value={lateStartReasonInput} onChange={(e) => setLateStartReasonInput(e.target.value)} placeholder={t('dr.lateStartReasonPlaceholder')} rows={3}
                className="w-full px-3 py-2 border border-[#e2ded0] rounded-lg font-sans text-[12.5px]" />
              <div className="grid grid-cols-2 gap-2">
                <button onClick={() => setShowLateStartForm(false)} className="py-2.5 rounded-full font-sans text-[12.5px] font-bold cursor-pointer" style={{ background: '#fff', border: '1px solid #e2ded0', color: '#16221c' }}>{t('action.cancel')}</button>
                <button onClick={() => startRoute(lateStartReasonInput.trim())} disabled={startingRoute || !lateStartReasonInput.trim()} className="py-2.5 rounded-full font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50" style={{ background: '#166534', color: '#fff' }}>{startingRoute ? t('action.loading') : t('dr.startRouteBtn')}</button>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* My Profile, 2026-12-05: matches the reference mockup's own
          Profile screen, reached from the header's account icon
          instead of navigating away to /portal/account (that page is a
          25-item catch-all list built for every other portal role).
          Trip History/Documents are real data (route_runs, the
          driver's own vehicle_registration_requests row) fetched only
          when their section is expanded; Logout reuses the exact same
          supabase.auth.signOut() + redirect /portal/account already
          uses. */}
      {showProfile && (
        <div className="fixed inset-0 bg-black/60 z-[95] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={() => { setShowProfile(false); setProfileSection(null) }}>
          <div className="rounded-t-2xl sm:rounded-2xl w-full sm:max-w-[420px] max-h-[90dvh] overflow-y-auto flex flex-col" style={{ background: '#f3f1e9' }} onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between gap-2 px-3.5 py-3 shrink-0" style={{ background: '#0f3d2e' }}>
              <p className="font-sans text-[14px] font-bold text-white">{t('dr.myProfileHeading')}</p>
              <button onClick={() => { setShowProfile(false); setProfileSection(null) }} aria-label={t('action.close')} className="w-7 h-7 rounded-lg flex items-center justify-center text-white cursor-pointer" style={{ background: 'rgba(255,255,255,.15)' }}><X size={15}/></button>
            </div>
            <div className="p-3.5 flex flex-col gap-3">
              <div className="rounded-2xl p-3.5 flex items-center gap-3" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                <span className="w-12 h-12 rounded-full flex items-center justify-center font-sans text-[16px] font-bold text-white shrink-0" style={{ backgroundImage: avatarBackground(user?.id ?? '') }}>{(user?.full_name ?? '?').charAt(0)}</span>
                <div className="min-w-0 flex-1">
                  <p className="font-sans text-[14px] font-bold truncate">{user?.full_name}</p>
                  <p className="font-sans text-[11px] text-[#94a3b8] ltr-num truncate">{user?.mobile}</p>
                </div>
                <FleetStatusPill tone="green">{t('dr.activeStatusLabel')}</FleetStatusPill>
              </div>

              <div className="rounded-2xl overflow-hidden" style={{ background: '#fff', border: '1px solid #e2ded0' }}>
                <button type="button" onClick={() => setProfileSection(profileSection === 'trips' ? null : 'trips')} className="w-full flex items-center gap-2.5 px-3.5 py-3 cursor-pointer" style={{ borderBottom: '1px solid #f1f5f9' }}>
                  <ClipboardCheck size={16} style={{ color: '#166534' }} />
                  <span className="font-sans text-[13px] flex-1 text-start">{t('dr.tripHistoryLabel')}</span>
                  {profileSection === 'trips' ? <ChevronUp size={15} /> : <ChevronDown size={15} />}
                </button>
                {profileSection === 'trips' && (
                  <div className="px-3.5 pb-2 flex flex-col divide-y divide-[#f1f5f9]">
                    {tripHistory.length === 0 ? <p className="font-sans text-[11.5px] text-[#94a3b8] py-2">{t('dr.noTripHistoryHint')}</p> : tripHistory.map((h, i) => (
                      <div key={i} className="py-2">
                        <RouteLabel from={cityFrom(h)} to={cityTo(h)} className="font-sans text-[12px] font-semibold" />
                        <p className="font-sans text-[10.5px] text-[#94a3b8] ltr-num">{formatUrduDateShort(new Date(h.started_at))}</p>
                      </div>
                    ))}
                  </div>
                )}

                <button type="button" onClick={() => { setShowProfile(false); setTab('pay') }} className="w-full flex items-center gap-2.5 px-3.5 py-3 cursor-pointer" style={{ borderBottom: '1px solid #f1f5f9' }}>
                  <Banknote size={16} style={{ color: '#166534' }} />
                  <span className="font-sans text-[13px] flex-1 text-start">{t('dr.salaryOvertimeLabel')}</span>
                  <ChevronDown size={15} style={{ transform: 'rotate(-90deg)' }} />
                </button>

                {/* Item 4.8, Dec 28: Vehicle Check/Safety had no entry point
                    other than Home's own 6-tile shortcut grid, now dropped
                    -- moved in here next to the other less-frequent actions,
                    same home SOS got (step 1 above) when it needed one
                    reachable spot instead of a tile nobody outside Home
                    could reach. Contact Support moves in alongside them;
                    Report Issue didn't need a new home at all -- it's the
                    same wa.me message the app-wide FloatingWhatsAppButton
                    (root layout) already sends. */}
                <button type="button" onClick={() => { setShowProfile(false); setShowVehicleCheck(true) }} className="w-full flex items-center gap-2.5 px-3.5 py-3 cursor-pointer" style={{ borderBottom: '1px solid #f1f5f9' }}>
                  <Wrench size={16} style={{ color: '#166534' }} />
                  <span className="font-sans text-[13px] flex-1 text-start">{t('dr.vehicleCheckShortcut')}</span>
                  <ChevronDown size={15} style={{ transform: 'rotate(-90deg)' }} />
                </button>

                <button type="button" onClick={() => { setShowProfile(false); setShowSafetyIncident(true) }} className="w-full flex items-center gap-2.5 px-3.5 py-3 cursor-pointer" style={{ borderBottom: '1px solid #f1f5f9' }}>
                  <AlertTriangle size={16} style={{ color: '#166534' }} />
                  <span className="font-sans text-[13px] flex-1 text-start">{t('dr.safetyShortcut')}</span>
                  <ChevronDown size={15} style={{ transform: 'rotate(-90deg)' }} />
                </button>

                {site.whatsapp && (
                  <a href={`tel:${site.whatsapp.replace(/[^0-9+]/g, '')}`} className="w-full flex items-center gap-2.5 px-3.5 py-3 cursor-pointer" style={{ borderBottom: '1px solid #f1f5f9' }}>
                    <Phone size={16} style={{ color: '#166534' }} />
                    <span className="font-sans text-[13px] flex-1 text-start">{t('dr.contactSupportLabel')}</span>
                    <ChevronDown size={15} style={{ transform: 'rotate(-90deg)' }} />
                  </a>
                )}

                <button type="button" onClick={() => setProfileSection(profileSection === 'documents' ? null : 'documents')} className="w-full flex items-center gap-2.5 px-3.5 py-3 cursor-pointer" style={{ borderBottom: '1px solid #f1f5f9' }}>
                  <FileText size={16} style={{ color: '#166534' }} />
                  <span className="font-sans text-[13px] flex-1 text-start">{t('dr.myDocumentsLabel')}</span>
                  {profileSection === 'documents' ? <ChevronUp size={15} /> : <ChevronDown size={15} />}
                </button>
                {profileSection === 'documents' && (
                  <div className="px-3.5 pb-2 flex flex-col gap-1.5">
                    {!myDocuments || (!myDocuments.license_front_url && !myDocuments.license_back_url && !myDocuments.vehicle_doc_url && !myDocuments.driver_photo_url) ? (
                      <p className="font-sans text-[11.5px] text-[#94a3b8] py-2">{t('dr.noDocumentsHint')}</p>
                    ) : (
                      <>
                        {myDocuments.driver_photo_url && <a href={myDocuments.driver_photo_url} target="_blank" rel="noopener noreferrer" className="font-sans text-[12px] font-semibold text-[#166534] py-1">{t('dr.driverPhotoDocLabel')}</a>}
                        {myDocuments.license_front_url && <a href={myDocuments.license_front_url} target="_blank" rel="noopener noreferrer" className="font-sans text-[12px] font-semibold text-[#166534] py-1">{t('vp.docLicenseFront')}</a>}
                        {myDocuments.license_back_url && <a href={myDocuments.license_back_url} target="_blank" rel="noopener noreferrer" className="font-sans text-[12px] font-semibold text-[#166534] py-1">{t('vp.docLicenseBack')}</a>}
                        {myDocuments.vehicle_doc_url && <a href={myDocuments.vehicle_doc_url} target="_blank" rel="noopener noreferrer" className="font-sans text-[12px] font-semibold text-[#166534] py-1">{t('dr.vehicleDocLabel')}</a>}
                      </>
                    )}
                  </div>
                )}

                <div className="flex items-center gap-2.5 px-3.5 py-3" style={{ borderBottom: '1px solid #f1f5f9' }}>
                  <Info size={16} style={{ color: '#166534' }} />
                  <span className="font-sans text-[13px] flex-1">{t('dr.languageLabel')}</span>
                  <div className="flex gap-1 p-0.5 rounded-full" style={{ background: '#eeece3' }}>
                    <button type="button" onClick={() => setLocale('en')} className={`px-2.5 py-1 rounded-full font-sans text-[11px] font-bold cursor-pointer ${!isUrdu ? 'bg-[#166534] text-white' : 'text-[#64748b]'}`}>EN</button>
                    <button type="button" onClick={() => setLocale('ur')} className={`px-2.5 py-1 rounded-full font-sans text-[11px] font-bold cursor-pointer ${isUrdu ? 'bg-[#166534] text-white' : 'text-[#64748b]'}`}>UR</button>
                  </div>
                </div>

                <Link href="/portal/profile" className="w-full flex items-center gap-2.5 px-3.5 py-3" style={{ borderBottom: '1px solid #f1f5f9' }}>
                  <ShieldCheck size={16} style={{ color: '#166534' }} />
                  <span className="font-sans text-[13px] flex-1">{t('dr.changePasswordLabel')}</span>
                  <ChevronDown size={15} style={{ transform: 'rotate(-90deg)' }} />
                </Link>

                <button type="button" onClick={() => setProfileSection(profileSection === 'about' ? null : 'about')} className="w-full flex items-center gap-2.5 px-3.5 py-3 cursor-pointer">
                  <Info size={16} style={{ color: '#166534' }} />
                  <span className="font-sans text-[13px] flex-1 text-start">{t('dr.aboutSafarLabel')}</span>
                  {profileSection === 'about' ? <ChevronUp size={15} /> : <ChevronDown size={15} />}
                </button>
                {profileSection === 'about' && (
                  <p className="px-3.5 pb-3 font-sans text-[11.5px] text-[#4a564e]">{t('dr.aboutSafarBody')}</p>
                )}
              </div>

              <button onClick={handleDriverLogout} className="py-3 rounded-xl font-sans text-[13px] font-bold cursor-pointer" style={{ background: '#fff', border: '1px solid #e5e2d0', color: '#b91c1c' }}>
                {t('dr.logoutLabel')}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Fixed bottom nav, 2026-12-05: reskinned from a top segmented-pill
          control into a persistent bottom bar — directly matching a
          reference driver-app mockup's own bottom nav, and reusing the
          exact bg-dp-primary / active-pill pattern the public site's own
          BottomNav.tsx already established, not a new one-off look. The
          content div's paddingBottom above reserves room so nothing
          sits hidden behind this.

          lg:hidden added live, 2026-12-29: on desktop this fixed element
          centers against the whole viewport (left-1/2/-translate-x-1/2),
          while the content column above centers only within the
          dashboard's <main>, which is itself offset by the sidebar --
          two different reference frames, so the bar never actually
          lined up with the cards above it. The sidebar already carries
          these same links on desktop (BottomNav2.tsx hides its own
          public-site equivalent the same way), so this is redundant
          there, not just misplaced. */}
      <nav
        className="fixed bottom-0 left-0 w-full lg:hidden z-50 flex justify-around items-center px-2 pt-2 bg-dp-primary shadow-lg"
        style={{ paddingBottom: 'max(0.75rem, env(safe-area-inset-bottom))' }}
      >
        {([
          ['home', t('dr.homeTab'), HomeIcon],
          ['trip', t('dr.tripTab'), RouteIcon],
          ['cash', t('dr.cashTab'), Wallet],
          ['pay', t('dr.payTab'), Banknote],
        ] as [Tab, string, LucideIcon][]).map(([key, label, Icon]) => {
          const active = tab === key
          return (
            <button
              key={key}
              type="button"
              onClick={() => setTab(key)}
              className={`flex flex-col items-center justify-center gap-0.5 py-1 px-2 transition-transform active:scale-95 cursor-pointer ${active ? 'text-white' : 'text-white/70'}`}
            >
              <span className={`flex items-center justify-center rounded-full px-3.5 py-1 ${active ? 'bg-dp-secondary-container text-dp-on-secondary-container' : ''}`}>
                <Icon size={18} />
              </span>
              <span className="text-[10px] font-sans font-semibold">{label}</span>
            </button>
          )
        })}
      </nav>
    </div>
    <ConfirmDialog open={!!pendingNoShow} title={pendingNoShow?.passenger_name ?? t('action.confirm')} message={t('mv.confirmMarkNoShowHint')}
      confirmLabel={t('action.confirm')} onConfirm={confirmNoShow} onCancel={() => setPendingNoShow(null)} />
    {decliningReason && (
      <MobilityBottomSheet title={t('mp.rejectReasonPrompt')} onClose={() => setDecliningReason(null)}>
        <textarea value={declineReasonInput} onChange={(e) => setDeclineReasonInput(e.target.value)} rows={3}
          className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-3" />
        <button
          onClick={() => {
            const { kind, id } = decliningReason
            const reason = declineReasonInput.trim()
            setDecliningReason(null)
            if (kind === 'catch') submitDeclineCatch(id, reason)
            else submitDeclineAlightRequest(id, reason)
          }}
          className="w-full py-2.5 rounded-lg bg-[#166534] text-white font-sans text-[13px] font-bold cursor-pointer">
          {t('action.next')}
        </button>
      </MobilityBottomSheet>
    )}
    </>
  )
}
