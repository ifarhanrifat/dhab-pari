'use client'

// 860/864: Bookings tab — counter walk-up booking (855's record_manual_
// booking) plus the station-manager workflow researched this session:
// find an existing booking (by passenger name/mobile), reschedule or
// cancel it, see all of today's bookings, and check the seat position
// of a run departing a few days out. Real gaps confirmed before
// building this: the old version hardcoded every date to today and had
// no search/reschedule at all, across either booking source.

import { useEffect, useRef, useState } from 'react'
import Link from 'next/link'
import { useSearchParams } from 'next/navigation'
import { Ticket, Search, X, Phone, MessageCircle, Printer, UserCheck, Baby, Plus, Mail, CalendarDays, Percent, Bell, ScanLine } from 'lucide-react'
import { BarcodeScannerModal } from '@/components/shared/BarcodeScannerModal'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetColumnLabels, FleetStatusPill } from '@/components/portal/FleetPanel'
import { RouteLabel, routeArrowText } from '@/components/transport/RouteLabel'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { normalizePakPhone, printNodeInPopup } from '@/lib/receiptExport'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { ActionConfirmSheet } from '@/components/transport/ActionConfirmSheet'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { SeatPickerField } from '@/components/mobility/SeatPickerField'
import { ManualTicketDocument, type ManualTicketData } from '@/components/mobility/ManualTicketDocument'
import { TerminalStopPicker, type PickableStop } from '@/components/mobility/TerminalStopPicker'
import { PickupPinMapPicker } from '@/components/mobility/PickupPinMapPicker'
import { AvailabilityCalendarPicker } from '@/components/mobility/AvailabilityCalendarPicker'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { formatUrduDateShort, fmtTime12 } from '@/lib/urduFormat'
import { today as pktToday, pktNowTimeHHMM } from '@/lib/dateRangePresets'
import { statusFor } from '@/lib/status'
import { hasDepartedToday as sharedHasDepartedToday } from '@/lib/mobility/routeRunState'

interface FleetVehicle { id: string; owner_name: string; vehicle_type: string; vehicle_number: string | null }
// 2026-11-19: real bug fix — is_two_way is what actually decides
// whether "Return" can even be offered. Every real route here IS
// two-way (confirmed directly against production data), with the
// vehicle running the SAME route_id back — there is no separate
// reverse-direction route row to search for, which is the wrong
// model the old Return flow was built on.
interface Route { id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; departure_time: string | null; fare_per_seat_pkr: number; is_two_way: boolean; fare_mode: string | null; route_duration_min: number | null; luggage_allowance: string | null; reporting_minutes: number | null; cnic_required: boolean; days_of_week: number[] }
// 2026-11-17: real gap confirmed by deep audit and the user directly —
// "what if there will be 100+ buses and hundreds of routes, how would
// we book the manual ride as per the demand and search of the rider?"
// A flat two-step vehicle→route dropdown genuinely doesn't scale past
// a handful of buses. SearchableRoute merges what the old cascading
// dropdowns needed separately (vehicle_routes + vehicles + seat kind)
// into one row a destination search can filter directly.
interface SearchableRoute extends Route {
  vehicle_id: string; owner_name: string; vehicle_type: string; vehicle_number: string | null; service_code: string | null
  total_seats: number; is_van_kind: boolean; is_sleeper: boolean
}
interface VehicleSeating { totalSeats: number; isVanKind: boolean; isSleeper: boolean; ladiesSeatNumbers: number[] | null }
interface Counter { id: string; city: string; city_ur: string | null; name: string | null; name_ur: string | null }
interface StaffContext { is_owner: boolean; role: string | null; counter_id: string | null; bookings_unlocked: boolean }
interface PassengerHistory { trip_count: number; last_full_name?: string; last_travel_date?: string; last_origin?: string; last_destination?: string }
interface FoundBooking {
  id: string; source: 'manual' | 'app'; passenger_name: string; passenger_mobile: string | null
  route_id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; owner_name: string
  travel_date: string; seats: number; amount_pkr: number; status: string; payment_method: string | null
  vehicle_id: string; is_van_kind: boolean; total_seats: number; is_sleeper: boolean; seat_numbers: number[] | null
  ticket_no: string | null; boarded_at: string | null; vehicle_number: string | null; service_code: string | null
  emergency_contact_phone: string | null; luggage_note: string | null; counter_id: string | null
  // 960/961: real gap found live — an app booking that genuinely missed
  // its bus had no status, and no way for fleet staff to move a seat to
  // another bus. seat_accepted_at/dropped_off_at let the UI tell apart
  // "never confirmed" / "confirmed, on the bus" / "confirmed, trip over"
  // for an app booking the same way boarded_at already did for manual.
  seat_accepted_at: string | null; dropped_off_at: string | null
  // 1161-item-3: ticket correction needs the current stop to prefill its
  // picker, and a label to show without a second round trip.
  board_stop_id: string | null; board_stop_label: string | null; board_stop_label_ur: string | null
  alight_stop_id: string | null; alight_stop_label: string | null; alight_stop_label_ur: string | null
  // Item 8, 2026-12-24: so a reprint can show the same discount a fresh
  // ticket would — only manual (counter) bookings ever carry a discount.
  discount_pct: number | null; discount_value: number | null
  // 1.4, 2026-12-24: so a cancelled booking shows its own history — why,
  // and what refund it carried — right where staff search finds it again.
  cancellation_reason: string | null; refund_pct: number | null; refund_amount_pkr: number | null; cancelled_at: string | null
  // 2026-12-26: who recorded a counter sale (null for an app/online
  // self-booking) and when — the "where did the money go" ask folded
  // in from the short-lived separate Terminal Ledger panel.
  booked_by_name: string | null; created_at: string; return_leg_of: string | null
}
// 2026-11-17: booking wizard Phase A — the reference computes a real
// suggested fare per passenger type (Adult/Child/Infant-own-seat all
// seated and priced differently; a lap infant is the existing
// FreeChild, already unseated and free). No per-stop stage-fare table
// exists in dhab-pari to prorate by boarding segment the way the
// reference does, so this is base fare_per_seat_pkr × type multiplier
// only — a real, honest suggestion, not a fabricated segment price.
const PASSENGER_TYPE_MULTIPLIER: Record<string, number> = { adult: 1, child: 0.75, infant_seat: 0.5 }
interface PaidPassenger { full_name: string; gender: string; type: string }
interface FreeChild { full_name: string; age: string }

function fmt(n: number) {
  return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 })
}
// A3, Dec 29 fix order: the 2026-12-26 fix noted here (reading the
// device's own local getFullYear/getMonth/getDate instead of
// toISOString) only actually fixes this when the device's ambient
// timezone happens to be PKT -- live-reproduced this still
// defaulting to yesterday's date at 01:07 PKT, so that wasn't always
// true. pktToday() is a fixed UTC+5 offset, immune to the device's
// own clock/timezone setting either way.
function today() { return pktToday() }
// Dec 29 retest 2.6: the counter's own route picker had no departed/
// late rule at all -- staff could still sell today's already-departed
// 7 AM QA-BUS-01 trip. Now the one shared routeRunState.ts export, also
// used by marketplace/buses/page.tsx and (round 5 retest, item B) the
// departures board, so this blocking rule can't drift between screens
// again the way it just had.
function hasDepartedToday(date: string, timeStr: string | null) {
  return sharedHasDepartedToday(pktToday, pktNowTimeHHMM, date, timeStr)
}
// Best-effort match — bookings don't carry a stop_id, just an origin
// city string, so this is a city-name match against the fleet's own
// counters rather than a real foreign key.
function matchTerminal(counters: { city: string; address: string | null; address_ur: string | null; phone: string | null }[] | undefined, city: string | null | undefined) {
  if (!counters || !city) return null
  return counters.find((c) => c.city === city) ?? null
}
// 1160-item-0: "list only this counter's trips, next departure first" —
// a trip not yet due today sorts by how soon it leaves; one already due
// today sorts to the back behind tomorrow's trips at the same clock time,
// same idea the departures board already uses for "next departure".
function minutesUntilNextDeparture(departureTime: string | null): number {
  if (!departureTime) return Infinity
  const [h, m] = departureTime.split(':').map(Number)
  const now = new Date()
  return ((h * 60 + m) - (now.getHours() * 60 + now.getMinutes()) + 1440) % 1440
}

export default function FleetBookingsPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()
  // Dec 29 retest 4.1: the board/alight-stop summary fell back to
  // bs.terminal_city/bs.label with no Urdu variant at all, same gap as
  // TerminalStopPicker's own title before this retest.
  const stopLabel = (s: PickableStop | null | undefined) => s
    ? (s.terminal_city ? `${isUrdu && s.terminal_city_ur ? s.terminal_city_ur : s.terminal_city}${s.terminal_name ? ` · ${isUrdu && s.terminal_name_ur ? s.terminal_name_ur : s.terminal_name}` : ''}` : (isUrdu && s.label_ur ? s.label_ur : s.label))
    : null
  // 2026-11-17: deep-linked from the Routes page's "Record walk-up" —
  // a fleet vehicle now lands here with its vehicle/route already
  // picked, instead of a thinner duplicate booking sheet.
  const searchParams = useSearchParams()
  const presetVehicleId = searchParams.get('vehicle')
  const presetRouteId = searchParams.get('route')

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [vehicles, setVehicles] = useState<FleetVehicle[]>([])
  const [vehicleId, setVehicleId] = useState('')
  // Part 2, 2026-12-25 follow-up: the printed ticket used to show
  // nothing of who actually operates the bus beyond the owner's own
  // name — vehicle_payment_info already safely resolves a vehicle's
  // fleet (name/logo/confirmed help number/counters), so it's reused
  // here too instead of inventing a second lookup.
  const [companyInfo, setCompanyInfo] = useState<{
    service_name: string | null; service_name_ur: string | null; logo_url: string | null; main_help_number: string | null
    counters: { city: string; address: string | null; address_ur: string | null; phone: string | null }[]
  } | null>(null)
  useEffect(() => {
    if (!vehicleId) { setCompanyInfo(null); return }
    const supabase = createClient()
    supabase.rpc('vehicle_payment_info', { p_vehicle_id: vehicleId }).then(({ data }) => setCompanyInfo(data as typeof companyInfo))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [vehicleId])
  const [routes, setRoutes] = useState<Route[]>([])
  const [routeId, setRouteId] = useState('')
  const [pendingRouteId, setPendingRouteId] = useState<string | null>(null)
  // Part E Stage E2, D4.2: "three-step sale sheet" -- the form below
  // (trip -> passenger -> payment) is kept in its existing field order
  // and existing validation (recordBooking's own checks, reused on
  // "Next" rather than duplicated); this just gates which part of it
  // is visible at once instead of showing all ~20 fields together.
  // Seat count/seat-map stay grouped with Payment rather than Trip --
  // they're one tightly-coupled row with the payment-method select in
  // the current markup, and splitting that specific row across two
  // steps would mean actually moving code, not just gating visibility.
  const [bookingStep, setBookingStep] = useState<1 | 2 | 3>(1)
  const [allRoutes, setAllRoutes] = useState<SearchableRoute[]>([])
  // Round 6 live check, item 4 (Round 5 item B not fully fixed): the
  // search picker's own "departed" badge below used to mean only
  // "scheduled time passed" -- same has_run_today fix as the rider
  // bus list (marketplace/buses/page.tsx).
  const [runningByRouteId, setRunningByRouteId] = useState<Record<string, { has_run_today: boolean }>>({})
  const [routeSearchQuery, setRouteSearchQuery] = useState('')
  const [seatsAvailByRoute, setSeatsAvailByRoute] = useState<Record<string, number>>({})
  const [staffContext, setStaffContext] = useState<StaffContext | null>(null)
  // Dec 29 second retest item 4: the online booking gate
  // (route_sale_blocked_by_company_profile, 1357/1360) only showed up
  // in the rider-facing route panel -- a counter staffer filled out
  // this whole manual-sale form and only hit the server-side block
  // after submitting. Every route here belongs to the one fleet this
  // page manages, so the block state is the same for all of them --
  // one fetch, not one per route.
  const [companyProfileBlocked, setCompanyProfileBlocked] = useState(false)
  const [passengerHistory, setPassengerHistory] = useState<PassengerHistory | null>(null)
  const [counters, setCounters] = useState<Counter[]>([])
  const [counterId, setCounterId] = useState('')
  const [myCounter, setMyCounter] = useState<Counter | null>(null)
  // Real ask, 2026-12-26: "a list which will have all the seats in
  // this month booked by the terminal staff on this whole terminal,
  // maybe multiple users, labeled who booked it, payment status, and
  // where did the money go". First cut was a separate read-only
  // "Terminal Ledger" panel/RPC -- the user caught it duplicating the
  // actionable "Find a booking" search below (same underlying
  // bookings, one list that could act on a row and one that
  // couldn't). Folded into the search itself instead: "this terminal,
  // this month" is just another filter mode on runSearch now.
  const [monthMode, setMonthMode] = useState(false)
  const [monthModeCounterId, setMonthModeCounterId] = useState('')
  const [monthModeAllTime, setMonthModeAllTime] = useState(false)
  const [passengerName, setPassengerName] = useState('')
  const [passengerMobile, setPassengerMobile] = useState('')
  const [seats, setSeats] = useState(1)
  const [amount, setAmount] = useState('')
  const [method, setMethod] = useState('cash')
  const [recording, setRecording] = useState(false)
  const [noCounterConfirmOpen, setNoCounterConfirmOpen] = useState(false)
  const [emergencyPhone, setEmergencyPhone] = useState('')
  const [showPassengers, setShowPassengers] = useState(false)
  const [paidPassengers, setPaidPassengers] = useState<PaidPassenger[]>([{ full_name: '', gender: '', type: 'adult' }])
  const [freeChildren, setFreeChildren] = useState<FreeChild[]>([])
  const [printedTicket, setPrintedTicket] = useState<ManualTicketData | null>(null)
  // Part E Stage E10 (design checklist item 6, "no confirm()"):
  // window.prompt() for the email-ticket address replaced with a
  // real sheet, same MobilityBottomSheet this file already mounts
  // for scan results and cancel-booking.
  const [emailingTicket, setEmailingTicket] = useState<ManualTicketData | null>(null)
  const [emailInput, setEmailInput] = useState('')
  const ticketRef = useRef<HTMLDivElement>(null)
  // 1160-item-0: the "+ بکنگ درج کریں" panel head reads as a tappable
  // new-booking button but isn't one -- the real picker is the search
  // box + trip list below it, easy to miss on phone. Scrolling to and
  // focusing the search box on tap (and from the phone-only FAB below)
  // makes the header and FAB behave like the button they look like.
  const routeSearchRef = useRef<HTMLInputElement>(null)
  const openTripPicker = () => {
    routeSearchRef.current?.scrollIntoView({ behavior: 'smooth', block: 'center' })
    routeSearchRef.current?.focus()
  }
  const [routeStops, setRouteStops] = useState<PickableStop[]>([])
  const [boardStopId, setBoardStopId] = useState<string | null>(null)
  const [showStopPicker, setShowStopPicker] = useState(false)
  // Item 6, 2026-12-24: drop-off stop was entirely missing from the
  // new-booking form (unlike the correction flow, which already has
  // correctAlightStopId) — terminal_zone/stop_pair fare quoting needs
  // both ends to price the segment, not just the board stop.
  const [alightStopId, setAlightStopId] = useState<string | null>(null)
  const [showAlightStopPicker, setShowAlightStopPicker] = useState(false)
  const [zoneQuoteFare, setZoneQuoteFare] = useState<number | null>(null)
  const [fareOverrideReason, setFareOverrideReason] = useState('')
  const lastAutoFareRef = useRef<string | null>(null)
  // Real ask: "a currently booking position of any bus which is going
  // to depart after few days" — the whole form used to hardcode today.
  const [bookTravelDate, setBookTravelDate] = useState(today())
  const [seating, setSeating] = useState<VehicleSeating | null>(null)
  const [takenSeats, setTakenSeats] = useState<number[]>([])
  const [selectedSeats, setSelectedSeats] = useState<number[]>([])
  // 2026-11-17: booking wizard rebuild Phase B — map-pickup pin (free
  // GPS point, not just a listed stop) and a Return leg booked in the
  // same flow, linked back to the outbound booking as two real rows.
  const [pickupMode, setPickupMode] = useState<'stop' | 'map'>('stop')
  const [pickupLat, setPickupLat] = useState<number | null>(null)
  const [pickupLng, setPickupLng] = useState<number | null>(null)
  const [pickupPoint, setPickupPoint] = useState('')
  const [showPickupPicker, setShowPickupPicker] = useState(false)
  // 2026-11-19: real bug fix — Return used to search for a second,
  // independent route. Every real route is is_two_way=true with no
  // separate reverse row; the vehicle runs the SAME route_id back.
  // dhab-pari already has a real mechanism for this on the rider-app
  // side (book_standalone_return_seat, 727/877) — record_manual_
  // return_booking (918) mirrors it for a counter sale. The return
  // leg is just: same route, a later/valid date, its own boarding
  // stop and seats — never a route picker.
  const [isReturn, setIsReturn] = useState(false)
  const [returnDate, setReturnDate] = useState('')
  const [returnBoardStopId, setReturnBoardStopId] = useState<string | null>(null)
  const [showReturnStopPicker, setShowReturnStopPicker] = useState(false)
  const [returnAmount, setReturnAmount] = useState('')
  const [returnFareOverrideReason, setReturnFareOverrideReason] = useState('')
  const [returnTakenSeats, setReturnTakenSeats] = useState<number[]>([])
  const [returnSelectedSeats, setReturnSelectedSeats] = useState<number[]>([])
  // 2026-11-27: real asks — a real month calendar (colored by seat
  // availability, "like the air ticket is use to do") instead of a
  // plain date input, and a discount section that never existed
  // anywhere on a manual/counter ticket before. One discount control
  // per leg since outbound and return are two independent fares.
  const [showDatePicker, setShowDatePicker] = useState(false)
  const [showReturnDatePicker, setShowReturnDatePicker] = useState(false)
  const [discountMode, setDiscountMode] = useState<'pct' | 'value'>('pct')
  const [discountAmount, setDiscountAmount] = useState('')
  const [returnDiscountMode, setReturnDiscountMode] = useState<'pct' | 'value'>('pct')
  const [returnDiscountAmount, setReturnDiscountAmount] = useState('')

  // "Find a booking" — unified across both sources (855's counter sales
  // + rider self-bookings), defaults to today so it doubles as "all of
  // today's bookings" with zero query typed.
  const [searchDate, setSearchDate] = useState(today())
  const [searchQuery, setSearchQuery] = useState('')
  const [showScanner, setShowScanner] = useState(false)
  // Part E Stage E2, D4.3: سوار کریں scanner result sheet -- a scan
  // used to just drop the code into the search box and leave the
  // clerk to find and tap the right row themselves. 'not_found' is its
  // own state (not just an empty FoundBooking[]) since the result
  // sheet needs to tell those two cases apart with different wording.
  const [scanResult, setScanResult] = useState<FoundBooking | 'not_found' | null>(null)
  const [scanLoading, setScanLoading] = useState(false)
  // 2026-11-18: real gap from the button-by-button audit — the RPC
  // used to hard-filter to confirmed(+announced) bookings only, so a
  // cancelled or pending one could never be found or reviewed here at
  // all. Defaulting the filter to 'all' (917) is the fix; the mockup's
  // own filter options (All/Confirmed/Unconfirmed/Cancelled) map to
  // dhab-pari's real statuses as all/confirmed/pending/cancelled.
  const [statusFilter, setStatusFilter] = useState('all')
  // Item 7, 2026-12-24: real gap — this list had no trip scope at all,
  // so staff checking one departure's bookings saw every other bus's
  // bookings for the day mixed in. Defaults to scoping to the route
  // currently selected in the booking form above (which is how staff
  // normally land here with a specific trip in mind); "All routes"
  // stays available for a genuine cross-fleet name/mobile search.
  const [tripOnly, setTripOnly] = useState(true)
  const [found, setFound] = useState<FoundBooking[]>([])
  const [searching, setSearching] = useState(false)
  const [rescheduling, setRescheduling] = useState<FoundBooking | null>(null)
  const [rescheduleDate, setRescheduleDate] = useState('')
  const [rescheduleTakenSeats, setRescheduleTakenSeats] = useState<number[]>([])
  const [rescheduleSeats, setRescheduleSeats] = useState<number[]>([])
  // 1161-item-3: "درستگی کریں" — name/phone/stops/fare, none of which
  // could be edited at all until now. Seat change stays in Reschedule
  // (it already works there; only its toast was wrong, fixed above).
  const [correcting, setCorrecting] = useState<FoundBooking | null>(null)
  const [correctName, setCorrectName] = useState('')
  const [correctMobile, setCorrectMobile] = useState('')
  const [correctBoardStopId, setCorrectBoardStopId] = useState<string | null>(null)
  const [correctAlightStopId, setCorrectAlightStopId] = useState<string | null>(null)
  const [correctAmount, setCorrectAmount] = useState('')
  const [correctionStops, setCorrectionStops] = useState<PickableStop[]>([])
  const [showCorrectBoardPicker, setShowCorrectBoardPicker] = useState(false)
  const [showCorrectAlightPicker, setShowCorrectAlightPicker] = useState(false)
  const [busyId, setBusyId] = useState<string | null>(null)
  const [luggageDrafts, setLuggageDrafts] = useState<Record<string, string>>({})
  // "What is the status when fleet manager will confirm his seat to the
  // next available bus" — real gap, no mechanism existed at all
  // (reschedule only ever moves a date on the SAME bus). Reuses this
  // page's own `allRoutes` fleet route list as the picker.
  const [reassigning, setReassigning] = useState<FoundBooking | null>(null)
  // 1.4, 2026-12-24: cancel used to be one click on the browser's own
  // confirm() box, with a hardcoded reason and no visibility into what
  // refund (if any) the owner's refund tiers actually gave. Now a real
  // dialog: fetches the same refund quote cancelling will use, requires
  // a typed reason, and only then cancels with that reason.
  const [cancelling, setCancelling] = useState<FoundBooking | null>(null)
  const [cancelQuote, setCancelQuote] = useState<{ refund_pct: number; refund_amount_pkr: number; total_amount_pkr: number } | null>(null)
  const [cancelQuoteLoading, setCancelQuoteLoading] = useState(false)
  const [cancelReason, setCancelReason] = useState('')
  const [reassignRouteId, setReassignRouteId] = useState('')
  const [reassignDate, setReassignDate] = useState('')

  useEffect(() => {
    if (!user) return
    (async () => {
      const { data: mine } = await supabase.rpc('my_managed_fleet')
      const f = mine as { fleet_id: string } | null
      setFleetId(f?.fleet_id ?? null)
      if (f) {
        const [{ data: v }, { data: c }, { data: mc }, { data: ctx }] = await Promise.all([
          supabase.rpc('my_fleet_vehicles'),
          supabase.rpc('my_fleet_counters', { p_fleet_id: f.fleet_id }),
          supabase.rpc('my_counter'),
          supabase.rpc('my_fleet_staff_context', { p_fleet_id: f.fleet_id }),
        ])
        setStaffContext((ctx as StaffContext) ?? null)
        const loadedVehicles = (v ?? []) as FleetVehicle[]
        setVehicles(loadedVehicles)
        setCounters((c ?? []) as Counter[])
        // 2026-11-17: booking wizard Phase A — "booked at: {my own
        // terminal}" shown automatically, matching the reference's
        // session strip, instead of a counter dropdown defaulting
        // blank. Still overridable via the dropdown below.
        const own = mc as Counter | null
        if (own?.id) { setMyCounter(own); setCounterId(own.id); setMonthModeCounterId(own.id) }
        else if ((c ?? []).length) setMonthModeCounterId((c as Counter[])[0].id)
        // 2026-11-17: no more auto-selecting the first vehicle by
        // default — a search box doesn't need a starting value the
        // way the old cascading dropdowns did. Only a real deep-link
        // (from the Routes page's "Record walk-up") pre-selects.
        const presetOk = presetVehicleId && loadedVehicles.some((lv) => lv.id === presetVehicleId)
        if (presetOk) { setPendingRouteId(presetRouteId); setVehicleId(presetVehicleId) }
        // fetch every active route across the whole fleet
        // once, up front — this is what the search box filters client-
        // side, instead of only ever knowing one vehicle's routes at a
        // time. Same two queries loadRoutesFor already used per
        // vehicle, just across all of them in one shot.
        const vehicleIds = loadedVehicles.map((lv) => lv.id)
        if (vehicleIds.length > 0) {
          const [{ data: r }, { data: vDetails }] = await Promise.all([
            // B2, Dec 27 deep retest: raw fare_per_seat_pkr is a stale
            // column for terminal_zone/stop_pair routes (see 1169's own
            // comment) -- alias in the real end-to-end fare, same as
            // buses/page.tsx's rider-facing list, so this form's
            // pre-fill matches what the rider app shows before staff
            // ever picks a stop pair.
            supabase.from('vehicle_routes').select('id, vehicle_id, origin, destination, origin_ur, destination_ur, departure_time, fare_per_seat_pkr:route_headline_fare_per_seat, service_code, is_two_way, fare_mode, route_duration_min, luggage_allowance, reporting_minutes, cnic_required, days_of_week').in('vehicle_id', vehicleIds).eq('is_active', true),
            // A2, Dec 29 fix order: a raw .from('vehicles') select used
            // to sit here -- authenticated has no GRANT SELECT on
            // vehicles at all (see migration 1336's header for the
            // full trace), so this 403'd for every counter-staff
            // account, seatingById stayed empty, and the seat picker
            // never rendered for any route in this list.
            supabase.rpc('vehicle_seating_profile', { p_vehicle_ids: vehicleIds }),
          ])
          const seatingById = new Map<string, { total_seats: number; is_sleeper: boolean; is_van_kind: boolean }>((vDetails ?? []).map((d: unknown) => {
            const row = d as { id: string; total_seats: number; is_sleeper: boolean; is_van_kind: boolean }
            return [row.id, { total_seats: row.total_seats, is_sleeper: row.is_sleeper, is_van_kind: row.is_van_kind }]
          }))
          const vehicleById = new Map(loadedVehicles.map((lv) => [lv.id, lv]))
          let merged = ((r ?? []) as (Route & { vehicle_id: string; service_code: string | null })[]).map((route): SearchableRoute | null => {
            const vh = vehicleById.get(route.vehicle_id); const seating2 = seatingById.get(route.vehicle_id)
            if (!vh || !seating2) return null
            return { ...route, owner_name: vh.owner_name, vehicle_type: vh.vehicle_type, vehicle_number: vh.vehicle_number, ...seating2 }
          }).filter((x): x is SearchableRoute => x !== null)
          // 1160-item-0: terminal staff only booked walk-ups at their own
          // counter but saw and could sell every other terminal's trips
          // too. Owner/manager/accountant stay fleet-wide; a terminal_
          // staff account (real counter_id, confirmed via own) only sees
          // routes that actually stop at their counter -- same match the
          // departures board RPC already uses (origin/destination city,
          // or a route_stops row for this counter). route_stops is
          // public-readable, so this is a plain client-side read, not a
          // security boundary -- same fleet's own route data either way.
          if ((ctx as StaffContext | null)?.role === 'terminal_staff' && own?.id) {
            const routeIds = merged.map((rt) => rt.id)
            const { data: stops } = routeIds.length > 0
              ? await supabase.from('route_stops').select('route_id').eq('counter_id', own.id).in('route_id', routeIds)
              : { data: [] }
            const stopRouteIds = new Set(((stops ?? []) as { route_id: string }[]).map((s) => s.route_id))
            merged = merged.filter((rt) =>
              stopRouteIds.has(rt.id) ||
              (own.city && (rt.origin.toLowerCase() === own.city.toLowerCase() || rt.destination.toLowerCase() === own.city.toLowerCase())))
          }
          merged.sort((a, b) => minutesUntilNextDeparture(a.departure_time) - minutesUntilNextDeparture(b.departure_time))
          setAllRoutes(merged)
          if (merged.length) {
            supabase.rpc('routes_running_now', { p_route_ids: merged.map((rt) => rt.id) }).then(({ data }) => {
              const map: Record<string, { has_run_today: boolean }> = {}
              for (const row of (data ?? []) as { route_id: string; has_run_today: boolean }[]) map[row.route_id] = row
              setRunningByRouteId(map)
            })
            supabase.rpc('route_sale_blocked_by_company_profile', { p_route_id: merged[0].id }).then(({ data }) => setCompanyProfileBlocked(!!data))
          }
        }
      }
      setLoading(false)
    })()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const loadRoutesFor = async (vid: string) => {
    setSeating(null)
    if (!vid) { setRoutes([]); setRouteId(''); return }
    const [{ data: r }, { data: v }] = await Promise.all([
      // B2: same real-fare alias as the batched load above.
      supabase.from('vehicle_routes').select('id, origin, destination, origin_ur, destination_ur, departure_time, fare_per_seat_pkr:route_headline_fare_per_seat, is_two_way, fare_mode, route_duration_min, luggage_allowance, reporting_minutes, cnic_required').eq('vehicle_id', vid).eq('is_active', true),
      // A2, Dec 29 fix order: same raw .from('vehicles') 403 as the
      // batched preload above -- see migration 1337's header.
      supabase.rpc('vehicle_seating_profile', { p_vehicle_ids: [vid] }),
    ])
    const loadedRoutes = (r ?? []) as Route[]
    setRoutes(loadedRoutes)
    const wanted = pendingRouteId || presetRouteId
    setRouteId(wanted && loadedRoutes.some((lr) => lr.id === wanted) ? wanted : '')
    setPendingRouteId(null)
    const vv = ((v as { total_seats: number; is_sleeper: boolean; is_van_kind: boolean; ladies_seat_numbers: number[] | null }[] | null) ?? [])[0] ?? null
    setSeating(vv ? { totalSeats: vv.total_seats, isVanKind: vv.is_van_kind, isSleeper: vv.is_sleeper, ladiesSeatNumbers: vv.ladies_seat_numbers } : null)
  }

  useEffect(() => { if (vehicleId) loadRoutesFor(vehicleId) }, [vehicleId]) // eslint-disable-line react-hooks/exhaustive-deps

  const selectSearchResult = (r: SearchableRoute) => { setPendingRouteId(r.id); setVehicleId(r.vehicle_id) }
  const changeRoute = () => { setVehicleId(''); setRouteId(''); setRoutes([]); setBookingStep(1) }

  // Dec 29 third retest item 5: this never checked days_of_week at
  // all -- a route not running on bookTravelDate still showed up
  // here with a live seat count, and selling it failed server-side
  // with an error the counter never saw translated (fixed separately
  // in errors.ts). Same getDay() convention buses/page.tsx already
  // uses to match Postgres's own extract(dow).
  const bookDateDow = bookTravelDate ? new Date(`${bookTravelDate}T00:00:00`).getDay() : null
  const dayFilteredRoutes = bookDateDow == null ? allRoutes : allRoutes.filter((r) => r.days_of_week.includes(bookDateDow))
  const filteredRoutes = routeSearchQuery.trim()
    ? dayFilteredRoutes.filter((r) => `${r.origin} ${r.destination}`.toLowerCase().includes(routeSearchQuery.trim().toLowerCase()))
    : dayFilteredRoutes

  // 2026-11-17: only ever computed for whatever's currently filtered
  // (typically a handful of matches, never the whole fleet).
  // Dec 29 round-4-retest leftover 0.2: this used to derive availability
  // from route_departure_chalan's total_confirmed_count, which only
  // counts status='confirmed' rows -- an announced/reserved_unpaid
  // booking (which the rider search's routes_to_destination, via
  // route_seats_available, does subtract) was silently left out, so
  // the counter overcounted seats by exactly that many. Now calls the
  // same route_seats_available the rider side uses, so the two can't
  // disagree.
  useEffect(() => {
    if (!routeId && filteredRoutes.length > 0) {
      Promise.all(filteredRoutes.map((r) =>
        supabase.rpc('route_seats_available', { p_route_id: r.id, p_travel_date: bookTravelDate })
          .then(({ data }) => [r.id, (data as number | null) ?? 0] as const)
      )).then((pairs) => setSeatsAvailByRoute(Object.fromEntries(pairs)))
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeSearchQuery, bookTravelDate, allRoutes, routeId])

  const loadTakenSeats = async () => {
    if (!routeId || !seating?.isVanKind) { setTakenSeats([]); return }
    const { data } = await supabase.rpc('route_seat_status', { p_route_id: routeId, p_travel_date: bookTravelDate, p_direction: 'outbound' })
    setTakenSeats((data as number[]) ?? [])
  }

  useEffect(() => {
    setSelectedSeats([])
    if (routeId) loadTakenSeats()
  }, [routeId, bookTravelDate, seating?.isVanKind]) // eslint-disable-line react-hooks/exhaustive-deps

  const loadReturnTakenSeats = async () => {
    if (!routeId || !returnDate || !seating?.isVanKind) { setReturnTakenSeats([]); return }
    const { data } = await supabase.rpc('route_seat_status', { p_route_id: routeId, p_travel_date: returnDate, p_direction: 'return' })
    setReturnTakenSeats((data as number[]) ?? [])
  }
  useEffect(() => {
    setReturnSelectedSeats([])
    if (routeId && returnDate) loadReturnTakenSeats()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId, returnDate, seating?.isVanKind])

  useEffect(() => {
    setBoardStopId(null); setReturnBoardStopId(null); setAlightStopId(null)
    setFareOverrideReason(''); lastAutoFareRef.current = null
    // Dec 29 third retest item 6: this reset lastAutoFareRef to null
    // on every route switch but left the typed amount alone -- the
    // auto-fare effect below then saw amount ("3500", the old route's
    // fare) no longer match lastAutoFareRef (now null) and read that
    // mismatch as "staff typed their own number," so it never
    // refilled with the new route's real suggested fare (and the
    // stale amount then tripped the fare-override-reason prompt too).
    setAmount('')
    if (!routeId) { setRouteStops([]); return }
    // 2026-11-19: real terminal model (918) — a stop can be linked to
    // a real fleet_counters row (city + optional name), with its own
    // scheduled arrival/departure. Joined directly via PostgREST's
    // nested select since counter_id is a plain FK; no RPC needed.
    supabase.from('route_stops').select('id, label, label_ur, lat, lng, stop_order, counter_id, arrival_time, departure_time, fleet_counters(city,city_ur,name,name_ur)').eq('route_id', routeId).order('stop_order')
      .then(({ data }) => setRouteStops(((data ?? []) as unknown as Array<PickableStop & { fleet_counters: { city: string; city_ur: string | null; name: string | null; name_ur: string | null } | null }>).map((s) => ({
        ...s, terminal_city: s.fleet_counters?.city ?? null, terminal_city_ur: s.fleet_counters?.city_ur ?? null, terminal_name: s.fleet_counters?.name ?? null, terminal_name_ur: s.fleet_counters?.name_ur ?? null,
      }))))
  }, [routeId]) // eslint-disable-line react-hooks/exhaustive-deps

  // Keep the paid-passenger name rows in step with the seat count; a single
  // paid seat can only carry a free INFANT (age <= 2, enforced server-side
  // too), 2+ paid seats can carry any under-10 child free.
  useEffect(() => {
    setPaidPassengers((prev) => {
      const next = [...prev]
      while (next.length < seats) next.push({ full_name: '', gender: '', type: 'adult' })
      return next.slice(0, seats)
    })
    if (seats === 1) setFreeChildren((prev) => prev.slice(0, 1))
  }, [seats])

  // Real ask, 2026-11-27: "when we want to book 4 seats... now there
  // will be add passenger names should be open automatically" — booking
  // 2+ seats at once auto-opens the passenger-name rows instead of
  // staff having to remember the separate toggle button every time.
  // Still a real toggle below it either way, for a quick single-seat
  // sale where names genuinely aren't needed.
  useEffect(() => {
    if (seats > 1) setShowPassengers(true)
  }, [seats])

  // 2026-11-20: real gap confirmed directly — a manual/counter booking
  // was never recognized as a returning customer (plain retyped text
  // every time, no lookup). fleet_passenger_history (928) reuses the
  // existing booking history (it already persists forever) rather than
  // a new "customer" table. Debounced so it doesn't fire on every
  // keystroke while a mobile number is still being typed.
  useEffect(() => {
    if (!fleetId || passengerMobile.trim().length < 10) { setPassengerHistory(null); return }
    const timer = setTimeout(() => {
      supabase.rpc('fleet_passenger_history', { p_fleet_id: fleetId, p_mobile: passengerMobile.trim() }).then(({ data }) => {
        const h = data as PassengerHistory | null
        setPassengerHistory(h && h.trip_count > 0 ? h : null)
      })
    }, 500)
    return () => clearTimeout(timer)
  }, [passengerMobile, fleetId]) // eslint-disable-line react-hooks/exhaustive-deps

  const runSearch = async () => {
    if (!fleetId) return
    setSearching(true)
    const { data, error } = await supabase.rpc('fleet_search_bookings', {
      p_fleet_id: fleetId, p_query: searchQuery || null, p_travel_date: monthMode ? null : (searchDate || null), p_status: statusFilter,
      p_route_id: tripOnly && routeId ? routeId : null,
      p_counter_id: monthMode ? (monthModeCounterId || null) : null,
      p_this_month: monthMode && !monthModeAllTime,
    })
    setSearching(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    setFound((data ?? []) as FoundBooking[])
  }

  useEffect(() => { if (fleetId) runSearch() }, [fleetId, searchDate, statusFilter, tripOnly, routeId, monthMode, monthModeCounterId, monthModeAllTime]) // eslint-disable-line react-hooks/exhaustive-deps

  // 2026-12-27: real ask — the QR already printed on every ticket (874)
  // encoded the ticket number but nothing ever read it back; checking a
  // rider in meant typing the number out by hand. BarcodeScannerModal
  // (built for the shop portal's barcode lookups) already does exactly
  // this camera-decode loop, so this just feeds its result into the
  // existing search instead of a new lookup path. Clearing the other
  // filters (not just setting the query) is deliberate: a scanned
  // ticket number is an exact, unambiguous match, and the same stale-
  // date-filter trap that once hid a real JazzCash booking from a name
  // search would just as easily hide it from a scan.
  // D4.3: "Result sheet: big status: success 'سوار کریں'... warning
  // 'ادائیگی باقی'... danger 'یہ ٹکٹ اس بس کا نہیں' / 'منسوخ ٹکٹ' /
  // 'پہلے سے سوار'. Vibration + sound on result." -- a scanned code
  // now runs its own unscoped, date-independent lookup (same
  // fleet_search_bookings this page's own search already uses, same
  // reasoning the pre-existing handleScan comment gives for clearing
  // every other filter) and classifies the single match straight into
  // a result sheet instead of leaving the clerk to find and tap the
  // right row in a filtered list themselves.
  const handleScan = async (code: string) => {
    setShowScanner(false)
    if (navigator.vibrate) navigator.vibrate(80)
    setScanLoading(true)
    const { data, error } = await supabase.rpc('fleet_search_bookings', {
      p_fleet_id: fleetId, p_query: code, p_travel_date: null, p_status: 'all', p_route_id: null, p_counter_id: null, p_this_month: false,
    })
    setScanLoading(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    const rows = (data ?? []) as FoundBooking[]
    const exact = rows.find((r) => r.ticket_no === code) ?? rows[0]
    setScanResult(exact ?? 'not_found')
  }

  const scanResultBoard = async (b: FoundBooking) => {
    await boardFound(b)
    setScanResult(null)
  }

  // Real bug fixed, 2026-11-12: rescheduling used to carry the booking's
  // old seat numbers straight onto the new date with no visibility into
  // which seats are actually free that day and no way to pick different
  // ones — a clash just threw a flat error. Now loads real vacancy for
  // the chosen date and lets the seat picker drive the choice.
  useEffect(() => {
    if (!rescheduling || !rescheduling.is_van_kind || !rescheduleDate) { setRescheduleTakenSeats([]); return }
    supabase.rpc('route_seat_status', { p_route_id: rescheduling.route_id, p_travel_date: rescheduleDate, p_direction: 'outbound' }).then(({ data }) => {
      const taken = (data as number[]) ?? []
      const ownCurrentSeats = rescheduleDate === rescheduling.travel_date ? (rescheduling.seat_numbers ?? []) : []
      setRescheduleTakenSeats(taken.filter((n) => !ownCurrentSeats.includes(n)))
    })
  }, [rescheduling, rescheduleDate]) // eslint-disable-line react-hooks/exhaustive-deps

  const selectedRoute = routes.find((r) => r.id === routeId)
  const suggestedFare = selectedRoute
    ? (showPassengers
        ? Math.round(paidPassengers.reduce((sum, p) => sum + selectedRoute.fare_per_seat_pkr * (PASSENGER_TYPE_MULTIPLIER[p.type] ?? 1), 0))
        // Item 6, 2026-12-24: before this, the passenger-details panel
        // being closed (the common walk-up case) still only summed
        // paidPassengers' single default entry, never p_seats -- a
        // 3-seat sale priced itself as 1 seat whenever staff didn't
        // bother opening that panel.
        : Math.round(selectedRoute.fare_per_seat_pkr * seats))
    : 0
  // Item 6, 2026-12-24: fare_per_seat_pkr-based suggestedFare above is
  // only correct for fare_mode='fixed'. For 'terminal_zone'/'stop_pair'
  // routes, once both stops are picked, route_fare_quote (widened this
  // migration to cover every mode) is the real source of truth --
  // zoneQuoteFare overrides the flat math whenever it's available.
  const baseSuggestedFare = zoneQuoteFare ?? suggestedFare
  // 2026-11-27: discount is a pure client-side pricing aid same as the
  // suggested-fare math above — the actual amount charged is always
  // whatever the staff types/confirms into the Amount field, discount_
  // pct/discount_value just travel along for the receipt + audit trail.
  const discountPct = discountMode === 'pct' ? Math.min(100, Math.max(0, Number(discountAmount) || 0)) : 0
  const discountValue = discountMode === 'value' ? Math.max(0, Number(discountAmount) || 0) : 0
  const netSuggestedFare = Math.max(0, Math.round(baseSuggestedFare * (1 - discountPct / 100) - discountValue))
  // Item 6: a fare typed/left different from the real suggested fare by
  // more than rounding needs a reason staff can be held to later --
  // enforced again server-side in record_manual_booking.
  const fareIsOverridden = !!selectedRoute && amount.trim() !== '' && Math.abs((Number(amount) || 0) - netSuggestedFare) > 1

  // Return leg's own base fare mirrors record_manual_return_booking's
  // own full-journey fallback (fare_per_seat_pkr × seats × 1) — an
  // honest baseline, not a fabricated segment price (no stop-fraction
  // math available client-side without a new round trip).
  const baseReturnFare = selectedRoute ? Math.round(selectedRoute.fare_per_seat_pkr * seats) : 0
  const returnDiscountPct = returnDiscountMode === 'pct' ? Math.min(100, Math.max(0, Number(returnDiscountAmount) || 0)) : 0
  const returnDiscountValue = returnDiscountMode === 'value' ? Math.max(0, Number(returnDiscountAmount) || 0) : 0
  const netSuggestedReturnFare = Math.max(0, Math.round(baseReturnFare * (1 - returnDiscountPct / 100) - returnDiscountValue))
  const returnFareIsOverridden = isReturn && returnAmount.trim() !== '' && Math.abs((Number(returnAmount) || 0) - netSuggestedReturnFare) > 1

  // Item 6, 2026-12-24: real fare for terminal_zone/stop_pair routes
  // only exists once both stops are chosen — fetched from the same
  // route_fare_quote RPC RouteDetailPanel already calls for riders,
  // widened this migration to also cover terminal_zone (previously
  // stop_pair-only).
  useEffect(() => {
    if (!routeId || !selectedRoute || pickupMode !== 'stop' || !boardStopId || !alightStopId
        || (selectedRoute.fare_mode !== 'terminal_zone' && selectedRoute.fare_mode !== 'stop_pair')) {
      setZoneQuoteFare(null)
      return
    }
    let cancelled = false
    supabase.rpc('route_fare_quote', { p_route_id: routeId, p_board_stop_id: boardStopId, p_alight_stop_id: alightStopId, p_seats: seats, p_is_round_trip: false })
      .then(({ data, error }) => {
        if (cancelled) return
        setZoneQuoteFare(error ? null : ((data as { total_pkr?: number } | null)?.total_pkr ?? null))
      })
    return () => { cancelled = true }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId, pickupMode, boardStopId, alightStopId, seats])

  // Item 6: auto-prefill the fare field with the real suggested fare,
  // instead of only ever showing it as a placeholder that a staffer
  // could leave untouched (confirmed live: an empty Amount field used
  // to submit as a ₨0 fare). Keeps following the suggestion as route/
  // seats/stops/discount change, right up until the staffer types a
  // different number themselves -- then it stops overwriting until the
  // field is cleared again.
  useEffect(() => {
    if (!selectedRoute) return
    if (amount !== '' && amount !== lastAutoFareRef.current) return
    const suggested = String(netSuggestedFare)
    lastAutoFareRef.current = suggested
    setAmount(suggested)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [netSuggestedFare, selectedRoute])

  // 2026-11-20: real server-side rules (926) — accountants are blocked
  // from booking writes by default, and a counter-assigned staff member
  // can only manage (not create) another terminal's own bookings. This
  // is a UX convenience only, so a blocked action never even renders —
  // the RPC gate is the real authority either way.
  const isAccountantBlocked = staffContext?.role === 'accountant' && !staffContext?.bookings_unlocked
  const canManageCounter = (rowCounterId: string | null) =>
    !!staffContext?.is_owner || !staffContext?.counter_id || staffContext.counter_id === rowCounterId

  const recordBooking = async (skipNoCounterConfirm = false) => {
    // P6c, 2026-12-24: one generic "name and fare" message fired for all
    // three cases, including a missing route -- it never actually said
    // that out loud.
    if (!routeId) { toast.error(t('mv.fillManualBookingErrorRoute')); return }
    if (!passengerName.trim()) { toast.error(t('mv.fillManualBookingErrorName')); return }
    // C4, Dec 27 fix order: real gap -- mobile was optional at the
    // counter, so a rider who called in or walked up with a question
    // later could never be looked up by phone (fleet_passenger_history,
    // used just above, depends entirely on it). Counter sales always
    // have the passenger in front of staff, so asking for it is no
    // real burden.
    if (!passengerMobile.trim()) { toast.error(t('mv.fillManualBookingErrorMobile')); return }
    if (!amount) { toast.error(t('mv.fillManualBookingErrorFare')); return }
    if (seating?.isVanKind && selectedSeats.length !== seats) { toast.error(t('mv.pickASeatError')); return }
    if (pickupMode === 'map' && (pickupLat == null || pickupLng == null)) { toast.error(t('mv.pickPickupPinError')); return }
    if (isReturn) {
      if (!returnDate) { toast.error(t('mv.fillReturnJourneyError')); return }
      if (seating?.isVanKind && returnSelectedSeats.length !== seats) { toast.error(t('mv.pickReturnSeatError')); return }
    }
    // 2026-11-20: real gap reported live — a fleet owner has no own
    // fleet_staff row, so my_counter() never auto-fills "Booked at"
    // for them, and the dropdown silently sits on its "No counter"
    // default. That default is a real, intentional category (a
    // driver's on-road sale), so it can't just be disallowed — but
    // submitting it unnoticed mislabels a real terminal sale as a
    // walk-up on every terminal-wise report downstream (confirmed:
    // two real bookings had to be corrected). A confirm here is the
    // minimal fix — informs without blocking the genuine walk-up case.
    // Dec 29 second retest item 8: the browser's own confirm() box
    // replaced with the app's real Urdu confirm sheet (same
    // ActionConfirmSheet this file's cancel/handover flows already use)
    // -- skipNoCounterConfirm is true only on the re-run fired by the
    // sheet's own Confirm button, so this check never loops.
    if (!counterId && !skipNoCounterConfirm) { setNoCounterConfirmOpen(true); return }
    if (fareIsOverridden && !fareOverrideReason.trim()) { toast.error(t('mv.fareOverrideReasonRequiredError')); return }
    if (returnFareIsOverridden && !returnFareOverrideReason.trim()) { toast.error(t('mv.fareOverrideReasonRequiredError')); return }
    setRecording(true)
    const passengers = showPassengers
      ? [
          ...paidPassengers.filter((p) => p.full_name.trim()).map((p) => ({ full_name: p.full_name.trim(), gender: p.gender || null, is_free_child: false })),
          ...freeChildren.filter((c) => c.full_name.trim()).map((c) => ({ full_name: c.full_name.trim(), age: c.age ? Number(c.age) : null, is_free_child: true })),
        ]
      : null
    const { data, error } = await supabase.rpc('record_manual_booking', {
      p_route_id: routeId, p_travel_date: bookTravelDate, p_seats: seats,
      p_passenger_name: passengerName, p_total_amount_pkr: Number(amount),
      p_counter_id: counterId || null, p_passenger_mobile: passengerMobile || null, p_payment_method: method,
      p_seat_numbers: seating?.isVanKind ? selectedSeats : null,
      p_emergency_contact_phone: emergencyPhone || null, p_passengers: passengers,
      p_board_stop_id: pickupMode === 'stop' ? boardStopId : null,
      p_alight_stop_id: pickupMode === 'stop' ? alightStopId : null,
      p_pickup_lat: pickupMode === 'map' ? pickupLat : null, p_pickup_lng: pickupMode === 'map' ? pickupLng : null,
      p_pickup_point: pickupMode === 'map' ? (pickupPoint || null) : null,
      p_discount_pct: discountPct, p_discount_value: discountValue,
      p_override_reason: fareIsOverridden ? fareOverrideReason.trim() : null,
    })
    if (error) { setRecording(false); toast.error(friendlyError(error, undefined, isUrdu)); return }
    const outboundId = (data as { id?: string } | null)?.id
    const pendingApproval = (data as { pickup_approval_status?: string } | null)?.pickup_approval_status === 'pending'
    let anyLadiesWarning = ((data as { ladies_seat_warning_seats?: number[] } | null)?.ladies_seat_warning_seats?.length ?? 0) > 0

    // 2026-11-19: real fix — the return leg is the SAME route_id
    // (record_manual_return_booking, 918), not a second independent
    // route search. p_total_amount_pkr is left out when returnAmount
    // is blank so the server computes the real fare from the route's
    // own fraction-remaining math, same as the rider-app's own
    // standalone-return mechanism already does.
    let returnTicketNo: string | undefined
    let returnTotal: number | undefined
    if (isReturn && outboundId) {
      const { data: returnData, error: returnError } = await supabase.rpc('record_manual_return_booking', {
        p_route_id: routeId, p_travel_date: returnDate, p_seats: seats, p_passenger_name: passengerName,
        p_total_amount_pkr: returnAmount ? Number(returnAmount) : null,
        p_counter_id: counterId || null, p_passenger_mobile: passengerMobile || null, p_payment_method: method,
        p_board_stop_id: returnBoardStopId, p_seat_numbers: seating?.isVanKind ? returnSelectedSeats : null,
        p_emergency_contact_phone: emergencyPhone || null, p_passengers: passengers, p_outbound_leg_of: outboundId,
        p_discount_pct: returnDiscountPct, p_discount_value: returnDiscountValue,
        p_override_reason: returnFareIsOverridden ? returnFareOverrideReason.trim() : null,
      })
      if (returnError) {
        // Real bug hit live, 2026-12-26: outbound and return are two
        // separate RPC calls (two separate transactions) — when the
        // return leg's own validation rejects it (e.g. the route's
        // return leg doesn't run that day of week), the outbound leg
        // had already committed and silently sat there holding real
        // seats, with nothing in the UI telling the staff it was the
        // only half that went through. A retry of the same seats then
        // failed as "already booked" — confusing, and the seats stayed
        // stuck until someone manually found and cancelled it. Auto-
        // cancel the outbound leg we just created before surfacing the
        // error, so a failed round-trip attempt leaves nothing behind,
        // matching what the single error message already implies.
        await supabase.rpc('cancel_manual_booking', { p_id: outboundId, p_reason: 'Return leg could not be booked — outbound auto-cancelled.' })
        setRecording(false); toast.error(friendlyError(returnError, undefined, isUrdu)); return
      }
      returnTicketNo = (returnData as { ticket_no?: string } | null)?.ticket_no
      returnTotal = (returnData as { total_amount_pkr?: number } | null)?.total_amount_pkr
      if (((returnData as { ladies_seat_warning_seats?: number[] } | null)?.ladies_seat_warning_seats?.length ?? 0) > 0) anyLadiesWarning = true
    }
    setRecording(false)
    toast.success(pendingApproval ? t('mv.manualBookingPendingApprovalToast') : t('mv.manualBookingRecordedToast'))
    if (anyLadiesWarning) toast.warning(t('mv.ladiesSeatWarningNote'))
    const ticketNo = (data as { ticket_no?: string } | null)?.ticket_no
    const vehicle = vehicles.find((v) => v.id === vehicleId)
    const boardStop = boardStopId ? routeStops.find((s) => s.id === boardStopId) : null
    if (ticketNo && selectedRoute && vehicle) {
      setPrintedTicket({
        ticketNo, passengerName, passengerMobile: passengerMobile || null, emergencyContactPhone: emergencyPhone || null,
        origin: selectedRoute.origin, destination: selectedRoute.destination,
        originUr: selectedRoute.origin_ur, destinationUr: selectedRoute.destination_ur, travelDate: bookTravelDate,
        departureTime: selectedRoute.departure_time, seats, seatNumbers: seating?.isVanKind ? selectedSeats : null,
        amountPkr: Number(amount), ownerName: vehicle.owner_name, vehicleNumber: vehicle.vehicle_number, serviceCode: null,
        serviceName: companyInfo?.service_name ?? null, serviceNameUr: companyInfo?.service_name_ur ?? null, logoUrl: companyInfo?.logo_url ?? null,
        mainHelpNumber: companyInfo?.main_help_number ?? null, boardingTerminal: matchTerminal(companyInfo?.counters, selectedRoute.origin),
        boardStopLabel: pickupMode === 'map' ? (pickupPoint || t('mv.pickupPinLabel')) : (boardStop?.label ?? null),
        boardStopLabelUr: pickupMode === 'map' ? null : (boardStop?.label_ur ?? null), paymentMethod: method,
        bookedAtTerminal: myCounter ? `${myCounter.city}${myCounter.name ? ` · ${myCounter.name}` : ''}` : (counterId ? counters.find((c) => c.id === counterId)?.city ?? null : null),
        pickupApprovalPending: pendingApproval,
        pickupLat: pickupMode === 'map' ? pickupLat : null, pickupLng: pickupMode === 'map' ? pickupLng : null,
        discountPct: discountPct || undefined, discountValue: discountValue || undefined,
        estimatedDurationMinutes: selectedRoute.route_duration_min,
        luggageAllowance: selectedRoute.luggage_allowance, reportingMinutes: selectedRoute.reporting_minutes, cnicRequired: selectedRoute.cnic_required,
        returnLeg: returnTicketNo && selectedRoute ? {
          // Real two-way model: the return leg is the SAME route,
          // travelled in reverse — origin/destination swap for display.
          ticketNo: returnTicketNo, origin: selectedRoute.destination, destination: selectedRoute.origin,
          originUr: selectedRoute.destination_ur, destinationUr: selectedRoute.origin_ur, travelDate: returnDate,
          departureTime: null, seats, seatNumbers: seating?.isVanKind ? returnSelectedSeats : null, amountPkr: returnTotal,
          discountPct: returnDiscountPct || undefined, discountValue: returnDiscountValue || undefined,
          estimatedDurationMinutes: selectedRoute.route_duration_min,
          luggageAllowance: selectedRoute.luggage_allowance, reportingMinutes: selectedRoute.reporting_minutes, cnicRequired: selectedRoute.cnic_required,
        } : null,
      })
    }
    setPassengerName(''); setPassengerMobile(''); setSeats(1); setAmount(''); setSelectedSeats([])
    setEmergencyPhone(''); setPaidPassengers([{ full_name: '', gender: '', type: 'adult' }]); setFreeChildren([]); setShowPassengers(false)
    setBoardStopId(null); setAlightStopId(null); setZoneQuoteFare(null); setFareOverrideReason(''); setReturnFareOverrideReason(''); lastAutoFareRef.current = null
    setPickupMode('stop'); setPickupLat(null); setPickupLng(null); setPickupPoint('')
    setIsReturn(false); setReturnDate(''); setReturnBoardStopId(null); setReturnAmount(''); setReturnSelectedSeats([])
    setDiscountMode('pct'); setDiscountAmount(''); setReturnDiscountMode('pct'); setReturnDiscountAmount('')
    setBookingStep(1)
    loadTakenSeats()
    if (bookTravelDate === searchDate) runSearch()
  }

  const printTicket = () => {
    if (ticketRef.current) printNodeInPopup(ticketRef.current, 'Ticket')
  }

  const boardFound = async (b: FoundBooking) => {
    setBusyId(b.id)
    const note = luggageDrafts[b.id] || null
    const { error } = b.source === 'manual'
      ? await supabase.rpc('board_manual_ticket', { p_id: b.id, p_luggage_note: note })
      : await supabase.rpc('board_ride_bookings', { p_booking_ids: [b.id], p_luggage_note: note })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.boardedToast'))
    runSearch()
  }

  // Item 7, 2026-12-24: real gap — once the ticket popup from the
  // booking form was closed, there was no way to see it again. Rebuilds
  // the same ManualTicketData a fresh sale would, from fleet_search_
  // bookings' own row -- best-effort on the fields it doesn't carry
  // (pickup pin, return leg), since those aren't what "reprint this
  // ticket" is actually asking to recover.
  const reprintTicket = async (b: FoundBooking) => {
    const route = allRoutes.find((r) => r.id === b.route_id)
    const supabase = createClient()
    const { data } = await supabase.rpc('vehicle_payment_info', { p_vehicle_id: b.vehicle_id })
    const info = data as typeof companyInfo
    setPrintedTicket({
      ticketNo: b.ticket_no ?? '', passengerName: b.passenger_name, passengerMobile: b.passenger_mobile,
      emergencyContactPhone: b.emergency_contact_phone, origin: b.origin, destination: b.destination,
      originUr: b.origin_ur, destinationUr: b.destination_ur,
      travelDate: b.travel_date, departureTime: route?.departure_time ?? null, seats: b.seats, seatNumbers: b.seat_numbers,
      amountPkr: b.amount_pkr, ownerName: b.owner_name, vehicleNumber: b.vehicle_number, serviceCode: b.service_code,
      serviceName: info?.service_name ?? null, serviceNameUr: info?.service_name_ur ?? null, logoUrl: info?.logo_url ?? null,
      mainHelpNumber: info?.main_help_number ?? null, boardingTerminal: matchTerminal(info?.counters, b.origin),
      boardStopLabel: b.board_stop_label, boardStopLabelUr: b.board_stop_label_ur, paymentMethod: b.payment_method ?? 'cash',
      discountPct: b.discount_pct ?? undefined, discountValue: b.discount_value ?? undefined, returnLeg: null,
      estimatedDurationMinutes: route?.route_duration_min ?? null,
      luggageAllowance: route?.luggage_allowance ?? null, reportingMinutes: route?.reporting_minutes ?? null, cnicRequired: route?.cnic_required ?? false,
    })
  }

  // 2026-11-17: booking wizard Phase A — the reference's ticket has
  // Print + Email + WhatsApp as three real actions; Print and
  // WhatsApp already existed here, Email was the one genuinely
  // missing. Shared text builder so all three stay in sync.
  // 2026-11-17: booking wizard Phase B — wired the pickup GPS/map
  // link, pending-approval note, and Return leg into the shared
  // ticket text too, matching the SAFAR reference's ticketText(): a
  // map-pickup or Return booking should carry that onto the Email/
  // WhatsApp message, not just the on-screen/printed ticket.
  const ticketText = (data: ManualTicketData) => {
    const lines = [
      `Ticket #${data.ticketNo}${data.pickupApprovalPending ? ' (PENDING APPROVAL)' : ''}`,
      `${data.passengerName}`,
      routeArrowText(data.origin, data.destination),
      `${data.travelDate}${data.departureTime ? ` · ${data.departureTime}` : ''}`,
      `${data.seats} seat(s)${data.seatNumbers?.length ? ` (#${data.seatNumbers.join(', ')})` : ''}`,
      `${data.ownerName}${data.vehicleNumber ? ` · ${data.vehicleNumber}` : ''}`,
      ...(data.bookedAtTerminal ? [`Booked at: ${data.bookedAtTerminal}`] : []),
      ...(data.pickupLat != null && data.pickupLng != null
        ? [`Pickup GPS: ${data.pickupLat.toFixed(5)}, ${data.pickupLng.toFixed(5)}`, `Pickup map: https://www.google.com/maps?q=${data.pickupLat},${data.pickupLng}`]
        : []),
      ...(data.pickupApprovalPending ? [`This pickup pin is awaiting route / dispatcher approval.`] : []),
      `Payment: ${data.paymentMethod}`,
      `Fare: ₨${fmt(data.amountPkr)}`,
      ...(data.discountPct || data.discountValue ? [`Discount: ${[data.discountPct ? `${data.discountPct}%` : '', data.discountValue ? `₨${fmt(data.discountValue)}` : ''].filter(Boolean).join(' + ')} off`] : []),
    ]
    if (data.returnLeg) {
      lines.push(
        '',
        `Return journey · Ticket #${data.returnLeg.ticketNo}`,
        routeArrowText(data.returnLeg.origin, data.returnLeg.destination),
        `${data.returnLeg.travelDate}${data.returnLeg.departureTime ? ` · ${data.returnLeg.departureTime}` : ''}`,
        `${data.returnLeg.seats} seat(s)${data.returnLeg.seatNumbers?.length ? ` (#${data.returnLeg.seatNumbers.join(', ')})` : ''}`,
        ...(data.returnLeg.amountPkr != null ? [`Fare: ₨${fmt(data.returnLeg.amountPkr)}`] : []),
        ...(data.returnLeg.discountPct || data.returnLeg.discountValue ? [`Discount: ${[data.returnLeg.discountPct ? `${data.returnLeg.discountPct}%` : '', data.returnLeg.discountValue ? `₨${fmt(data.returnLeg.discountValue)}` : ''].filter(Boolean).join(' + ')} off`] : []),
      )
      // 2026-11-19: real gap — the outbound "Fare" line above and the
      // return leg's own "Fare" line never added up to a combined
      // total anywhere in the message, same bug as the printed ticket.
      if (data.returnLeg.amountPkr != null) {
        lines.push('', `Total Paid: ₨${fmt(data.amountPkr + data.returnLeg.amountPkr)}`)
      }
    }
    lines.push('', `Present this ticket number at boarding.`)
    return lines.join('\n')
  }

  const sendTicketWhatsapp = (data: ManualTicketData) => {
    if (!data.passengerMobile) return
    const url = `https://wa.me/${normalizePakPhone(data.passengerMobile)}?text=${encodeURIComponent(ticketText(data))}`
    window.open(url, '_blank', 'noopener,noreferrer')
  }

  const emailTicket = (data: ManualTicketData) => { setEmailInput(''); setEmailingTicket(data) }
  const submitEmailTicket = () => {
    if (!emailingTicket) return
    const to = emailInput.trim()
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(to)) { toast.error(t('mv.invalidEmailError')); return }
    const subject = encodeURIComponent(`Ticket ${emailingTicket.ticketNo}`)
    const body = encodeURIComponent(ticketText(emailingTicket))
    window.location.href = `mailto:${encodeURIComponent(to)}?subject=${subject}&body=${body}`
    setEmailingTicket(null)
  }

  const openCancelDialog = async (b: FoundBooking) => {
    setCancelling(b)
    setCancelReason('')
    setCancelQuote(null)
    setCancelQuoteLoading(true)
    const rpc = b.source === 'manual' ? 'manual_booking_cancellation_quote' : 'ride_booking_cancellation_quote'
    const params = b.source === 'manual' ? { p_id: b.id } : { p_booking_id: b.id }
    const { data, error } = await supabase.rpc(rpc, params)
    setCancelQuoteLoading(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); setCancelling(null); return }
    setCancelQuote(data as { refund_pct: number; refund_amount_pkr: number; total_amount_pkr: number })
  }

  const confirmCancelDialog = async () => {
    if (!cancelling || !cancelReason.trim()) return
    const b = cancelling
    setBusyId(b.id)
    const rpc = b.source === 'manual' ? 'cancel_manual_booking' : 'cancel_ride_booking'
    const params = b.source === 'manual' ? { p_id: b.id, p_reason: cancelReason.trim() } : { p_booking_id: b.id, p_reason: cancelReason.trim() }
    const { error } = await supabase.rpc(rpc, params)
    setBusyId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.bookingCancelledToast'))
    setCancelling(null)
    runSearch()
    // Item 10, 2026-12-24: cancelling frees a seat on this route/date,
    // but the seat picker's own "taken" set only ever refreshed on
    // routeId change or a successful new booking -- a clerk cancelling
    // then immediately selling the same seat to someone else saw it
    // still marked taken until a full reload.
    loadTakenSeats()
    loadReturnTakenSeats()
  }

  // Retest 2.9, Dec 28: H3 converted the instant-fire actions it was
  // scoped to, but this one was still a bare browser confirm().
  const [pendingNoShow, setPendingNoShow] = useState<FoundBooking | null>(null)
  const markNoShow = async (b: FoundBooking) => {
    setBusyId(b.id)
    // Same RPC RouteGroupPanel.tsx's own no-show action already calls
    // (828/898, widened+fixed in 962) — not a second mechanism.
    const { error } = await supabase.rpc('mark_rider_no_show', { p_booking_id: b.id })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.noShowMarkedToast'))
    runSearch()
  }
  const confirmMarkNoShow = async () => {
    if (!pendingNoShow) return
    await markNoShow(pendingNoShow)
    setPendingNoShow(null)
  }

  const confirmReassign = async () => {
    if (!reassigning || !reassignRouteId) return
    setBusyId(reassigning.id)
    const { error } = await supabase.rpc('reassign_ride_booking_to_route', {
      p_booking_id: reassigning.id, p_new_route_id: reassignRouteId, p_new_travel_date: reassignDate || null,
    })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.seatReassignedToast'))
    setReassigning(null); setReassignRouteId(''); setReassignDate('')
    runSearch()
    loadTakenSeats()
    loadReturnTakenSeats()
  }

  const confirmReschedule = async () => {
    if (!rescheduling || !rescheduleDate) return
    if (rescheduling.is_van_kind && rescheduleSeats.length !== rescheduling.seats) { toast.error(t('mv.pickASeatError')); return }
    setBusyId(rescheduling.id)
    const seatNumbers = rescheduling.is_van_kind ? rescheduleSeats : null
    const rpc = rescheduling.source === 'manual' ? 'reschedule_manual_booking' : 'reschedule_ride_booking'
    const params = rescheduling.source === 'manual'
      ? { p_id: rescheduling.id, p_new_travel_date: rescheduleDate, p_seat_numbers: seatNumbers }
      : { p_booking_id: rescheduling.id, p_new_travel_date: rescheduleDate, p_seat_numbers: seatNumbers }
    const { error } = await supabase.rpc(rpc, params)
    setBusyId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    // 1161-item-3: this toast used to always say "date changed", even
    // when the date input was left untouched and only the seat moved.
    toast.success(rescheduleDate === rescheduling.travel_date ? t('mv.seatChangedToast') : t('mv.bookingRescheduledToast'))
    setRescheduling(null); setRescheduleDate(''); setRescheduleSeats([])
    runSearch()
    loadTakenSeats()
    loadReturnTakenSeats()
  }

  const openCorrection = async (b: FoundBooking) => {
    setCorrecting(b)
    setCorrectName(b.passenger_name)
    setCorrectMobile(b.passenger_mobile ?? '')
    setCorrectBoardStopId(b.board_stop_id)
    setCorrectAlightStopId(b.alight_stop_id)
    setCorrectAmount(String(b.amount_pkr))
    const { data } = await supabase.from('route_stops').select('id, label, label_ur, lat, lng, stop_order, counter_id, arrival_time, departure_time, fleet_counters(city,city_ur,name,name_ur)').eq('route_id', b.route_id).order('stop_order')
    setCorrectionStops(((data ?? []) as unknown as Array<PickableStop & { fleet_counters: { city: string; city_ur: string | null; name: string | null; name_ur: string | null } | null }>).map((s) => ({
      ...s, terminal_city: s.fleet_counters?.city ?? null, terminal_city_ur: s.fleet_counters?.city_ur ?? null, terminal_name: s.fleet_counters?.name ?? null, terminal_name_ur: s.fleet_counters?.name_ur ?? null,
    })))
  }

  const confirmCorrection = async () => {
    if (!correcting) return
    const amt = Number(correctAmount)
    if (!correctName.trim() || !correctAmount || Number.isNaN(amt) || amt < 0) { toast.error(t('mv.fillManualBookingError')); return }
    setBusyId(correcting.id)
    const { error } = await supabase.rpc('correct_manual_booking', {
      p_id: correcting.id, p_passenger_name: correctName.trim(), p_passenger_mobile: correctMobile.trim() || null,
      p_board_stop_id: correctBoardStopId, p_alight_stop_id: correctAlightStopId, p_total_amount_pkr: amt,
    })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.bookingCorrectedToast'))
    setCorrecting(null)
    runSearch()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>

  return (
    // P8, 2026-12-24: the fixed phone-only "new booking" FAB below had no
    // reserved space of its own -- whatever content scrolled to the
    // bottom of the page (in practice, the "Find a booking" search row)
    // sat right underneath it, covered.
    <div className={`flex flex-col gap-3 ${!routeId ? 'pb-16 md:pb-0' : ''}`}>
      <div className="flex items-center justify-between gap-2">
        <h1 className="t-title text-dp-primary flex items-center gap-2"><Ticket size={19} /> {t('mv.fleetBookingsHeading')}</h1>
        {/* Item 14, 2026-12-24: same pattern departures/page.tsx already
            uses — once this page carries its own bell, the shared
            MobilityHeader above it can drop out at lg+ instead of
            showing an otherwise-empty green bar. */}
        <Link href="/portal/marketplace/notifications" aria-label={t('g.notifications')} className="hidden lg:flex shrink-0 w-9 h-9 rounded-full bg-[#166534] text-white items-center justify-center">
          <Bell size={15} />
        </Link>
      </div>
      <p className="font-sans text-[11px] text-[#64748b] -mt-1">{t('mv.panelDesc.bookings')}</p>

      {/* 2026-11-18: kpi-row from the button-by-button audit — the
          mockup's "All/Online/Terminal/Driver on-road" split, computed
          from whatever's currently loaded below (today + current
          filters by default), not a separate fabricated query. Channel
          split uses real data: source='app' is a rider's own booking,
          source='manual' with a counter_id is a real terminal sale,
          source='manual' with none is a counter-less (driver/roadside)
          sale — the only two real channels manual bookings can be. */}
      {/* B11, Dec 29 fix order: "4 count tiles on top of the counter
          form" -- this channel-split KPI row is genuinely useful to an
          owner/manager, but terminal_staff's whole reason to be on this
          page is the booking form below it, pushed a full scroll down
          by 4 tiles reporting on channels (online, driver-on-road) that
          aren't even this role's own job. Same role gate the counter
          override dropdown just below already uses. */}
      {staffContext?.role !== 'terminal_staff' && (
        <div className="grid grid-cols-2 gap-2">
          <div className="bg-white border border-[#e5e2d0] rounded-xl p-2.5">
            <p className="font-sans text-[10px] font-bold text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.allBookingsTodayLabel')}</p>
            <p className="font-sans text-[17px] font-extrabold text-[#1e293b] ltr-num mt-0.5">{found.length}</p>
          </div>
          <div className="bg-white border border-[#e5e2d0] rounded-xl p-2.5">
            <p className="font-sans text-[10px] font-bold text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.onlineBookingsLabel')}</p>
            <p className="font-sans text-[17px] font-extrabold text-[#1e293b] ltr-num mt-0.5">{found.filter((b) => b.source === 'app').length}</p>
          </div>
          <div className="bg-white border border-[#e5e2d0] rounded-xl p-2.5">
            <p className="font-sans text-[10px] font-bold text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.terminalBookingsLabel')}</p>
            <p className="font-sans text-[17px] font-extrabold text-[#1e293b] ltr-num mt-0.5">{found.filter((b) => b.source === 'manual' && b.counter_id).length}</p>
          </div>
          <div className="bg-white border border-[#e5e2d0] rounded-xl p-2.5">
            <p className="font-sans text-[10px] font-bold text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.driverOnRoadBookingsLabel')}</p>
            <p className="font-sans text-[17px] font-extrabold text-[#1e293b] ltr-num mt-0.5">{found.filter((b) => b.source === 'manual' && !b.counter_id).length}</p>
          </div>
        </div>
      )}

      {/* 1160-item-0: a fixed phone-only "new booking" button so finding
          the walk-up form doesn't depend on noticing the (non-button)
          "+" panel head and scrolling to it unprompted. */}
      {!routeId && (
        <button type="button" onClick={openTripPicker}
          className="md:hidden fixed inset-x-3.5 bottom-0 z-40 flex items-center justify-center gap-1.5 px-4 py-3 rounded-xl bg-[#166534] text-white font-sans text-[13px] font-bold shadow-[0_10px_25px_-5px_rgba(0,0,0,.35)] cursor-pointer"
          style={{ marginBottom: 'max(0.875rem, env(safe-area-inset-bottom, 0px))' }}>
          <Plus size={16} /> {t('mv.newBookingFab')}
        </button>
      )}

      {/* Record a new booking */}
      <FleetPanel>
        {routeId ? (
          <FleetPanelHead icon={<Plus size={14} />} title={t('mv.recordBookingBtn')} description={selectedRoute ? <RouteLabel from={isUrdu && selectedRoute.origin_ur ? selectedRoute.origin_ur : selectedRoute.origin} to={isUrdu && selectedRoute.destination_ur ? selectedRoute.destination_ur : selectedRoute.destination} /> : undefined} />
        ) : (
          <button type="button" onClick={openTripPicker} className="w-full text-start cursor-pointer">
            <FleetPanelHead icon={<Plus size={14} />} title={t('mv.recordBookingBtn')} />
          </button>
        )}
        <FleetPanelBody>
        {/* D4.2: three-step progress indicator -- سفر / مسافر / ادائیگی.
            Only shown once a route is actually picked; before that the
            route search below is the only thing on screen either way. */}
        {routeId && (
          <div className="flex items-center gap-1.5 mb-3">
            {([1, 2, 3] as const).map((n) => (
              <div key={n} className="flex-1 flex items-center gap-1.5">
                <span className={`w-6 h-6 rounded-full flex items-center justify-center font-sans text-[11px] font-bold shrink-0 ltr-num ${bookingStep === n ? 'bg-[#166534] text-white' : bookingStep > n ? 'bg-[#F0FDF4] text-[#166534]' : 'bg-[#F9F9F6] text-[#94a3b8]'}`}>{n}</span>
                <span className={`font-sans text-[10.5px] font-bold ${bookingStep === n ? 'text-[#166534]' : 'text-[#94a3b8]'}`}>
                  {t(n === 1 ? 'mv.bookingStepTripLabel' : n === 2 ? 'mv.bookingStepPassengerLabel' : 'mv.bookingStepPaymentLabel')}
                </span>
                {n < 3 && <div className={`flex-1 h-px ${bookingStep > n ? 'bg-[#166534]' : 'bg-[#e5e2d0]'}`} />}
              </div>
            ))}
          </div>
        )}
        {/* 2026-11-17: real complaint — "what if there's 100+ buses and
            hundreds of routes, how would we book a manual ride as per
            the demand and search of the rider?" A flat vehicle→route
            dropdown pair doesn't scale. Destination search instead,
            against every active route across the whole fleet
            (allRoutes, fetched once), with real seat availability per
            matching result — not a fabricated number. */}
        {routeId ? (
          <div className="flex items-center justify-between gap-2 px-3 py-2.5 border border-[#166534] bg-[#F0FDF4] rounded-lg mb-2.5">
            <div className="min-w-0">
              <p className="font-sans text-[13px] font-bold text-[#1e293b] truncate"><RouteLabel from={(isUrdu && selectedRoute?.origin_ur ? selectedRoute.origin_ur : selectedRoute?.origin) ?? ''} to={(isUrdu && selectedRoute?.destination_ur ? selectedRoute.destination_ur : selectedRoute?.destination) ?? ''} /></p>
              <p className="font-sans text-[11px] text-[#64748b] truncate ltr-num">
                {vehicles.find((v) => v.id === vehicleId)?.vehicle_number || vehicles.find((v) => v.id === vehicleId)?.vehicle_type}
                {selectedRoute?.departure_time ? ` · ${fmtTime12(selectedRoute.departure_time, isUrdu)}` : ''}
              </p>
            </div>
            <button type="button" onClick={changeRoute} className="shrink-0 font-sans text-[11.5px] font-bold text-[#166534] cursor-pointer">{t('mv.changeRouteLink')}</button>
          </div>
        ) : (
          <>
            <label className="block font-sans text-[11.5px] font-bold text-[#64748b] mb-1">{t('mv.travelDateLabel')}</label>
            {/* 1160-item-0: a plain native date input inside this
                section's dir="rtl" ancestor (fleet/layout.tsx) rendered
                as an empty grey box at phone width -- forcing ltr-num's
                direction/unicode-bidi/display overrides directly onto a
                native date control breaks its internal field layout on
                Chrome/Android. The native input still does the actual
                picking, now invisible and layered under a styled button
                that shows the real Urdu date text instead of its own
                (broken) rendering. */}
            <div className="relative mb-2">
              <div className="w-full flex items-center gap-1.5 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] font-semibold text-[#1e293b] pointer-events-none">
                <CalendarDays size={14} className="text-[#64748b]" />
                {(() => { const [y, mo, d] = bookTravelDate.split('-').map(Number); return formatUrduDateShort(new Date(y, mo - 1, d), true, true) })()}
              </div>
              <input type="date" value={bookTravelDate} min={today()} onChange={(e) => setBookTravelDate(e.target.value)}
                dir="ltr" aria-label={t('mv.travelDateLabel')} className="absolute inset-0 w-full h-full opacity-0 cursor-pointer" />
            </div>
            <div className="relative mb-2">
              <Search size={14} className="absolute top-1/2 -translate-y-1/2 start-3 text-[#94a3b8]" />
              <input ref={routeSearchRef} value={routeSearchQuery} onChange={(e) => setRouteSearchQuery(e.target.value)} placeholder={t('mv.searchDestinationPlaceholder')}
                className="w-full ps-9 pe-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </div>
            {filteredRoutes.length === 0 ? (
              <p className="font-sans text-[12px] text-[#94a3b8] text-center py-4">{t('mv.noMatchingRoutesHint')}</p>
            ) : (
              <div className="flex flex-col gap-1.5 mb-2.5 max-h-80 overflow-y-auto">
                {filteredRoutes.map((r) => {
                  const avail = seatsAvailByRoute[r.id]
                  const departed = hasDepartedToday(bookTravelDate, r.departure_time)
                  return (
                    <button key={r.id} type="button" onClick={() => { if (departed) return; selectSearchResult(r) }}
                      className={`flex items-center justify-between gap-2 px-3 py-2 border rounded-lg text-start ${departed ? 'border-[#e2e8f0] bg-[#f8fafc] opacity-60 cursor-not-allowed' : 'border-[#e5e2d0] cursor-pointer'}`}>
                      <div className="min-w-0">
                        <p className="font-sans text-[12.5px] font-bold text-[#1e293b] truncate"><RouteLabel from={isUrdu && r.origin_ur ? r.origin_ur : r.origin} to={isUrdu && r.destination_ur ? r.destination_ur : r.destination} /></p>
                        <p className="font-sans text-[10.5px] text-[#64748b] truncate ltr-num">
                          {r.vehicle_number || r.vehicle_type}{r.departure_time ? ` · ${fmtTime12(r.departure_time, isUrdu)}` : ''} · ₨{fmt(r.fare_per_seat_pkr)}
                        </p>
                      </div>
                      {departed ? (
                        <span className="shrink-0 font-sans text-[10.5px] font-bold text-[#b91c1c]">{runningByRouteId[r.id]?.has_run_today ? t('bus.departedBadge') : t('mv.scheduleGhostDelayed')}</span>
                      ) : (
                        <span className={`shrink-0 font-sans text-[10.5px] font-bold ${avail != null && avail <= 0 ? 'text-[#b91c1c]' : 'text-[#166534]'}`}>
                          {avail != null ? (avail > 0 ? t(avail === 1 ? 'mv.seatsAvailLabelSingular' : 'mv.seatsAvailLabel').replace('{n}', String(avail)) : t('mp.fullyBookedError')) : ''}
                        </span>
                      )}
                    </button>
                  )
                })}
              </div>
            )}
          </>
        )}

        {routeId && (
          <>
          {bookingStep === 1 && (
          <>
            <label className="block font-sans text-[11.5px] font-bold text-[#64748b] mb-1">{t('mv.travelDateLabel')}</label>
            {/* 2026-11-27: real ask — "the calendar dates should be
                marked according to the available seats and routes...
                just like the air ticket is use to do." A plain native
                date input can't color individual days, so this opens a
                real month-grid calendar (AvailabilityCalendarPicker)
                fed by route_seats_available_range (976) — full/low/open
                shown per day for this specific route, one round trip
                per visible month. */}
            <button type="button" onClick={() => setShowDatePicker(true)}
              className="w-full flex items-center justify-between gap-2 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2.5 cursor-pointer">
              <span className="flex items-center gap-1.5 font-semibold text-[#1e293b] ltr-num"><CalendarDays size={14} className="text-[#64748b]" /> {bookTravelDate}</span>
              <span className="font-sans text-[11px] font-bold text-[#166534]">{t('mv.changeDateLink')}</span>
            </button>
            {myCounter && (
              <p className="flex items-center gap-1.5 font-sans text-[11px] text-[#64748b] mb-1.5">
                <span className="w-1.5 h-1.5 rounded-full bg-[#166534] shrink-0" />
                {t('mv.bookedAtLabel')}: <span className="font-bold text-[#1e293b]">{myCounter.city}{myCounter.name ? ` · ${myCounter.name}` : ''}</span>
              </p>
            )}
            {/* 1.2, 2026-12-24: terminal staff saw this dropdown too, with
                every fleet counter and "no counter" listed -- the "Booked
                at" line above already shows their own, fixed; they just
                weren't stopped from picking a different one. Owner/
                manager/accountant keep the override. */}
            {counters.length > 0 && staffContext?.role !== 'terminal_staff' && (
              <>
                <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.counterLabel')}</label>
                <select value={counterId} onChange={(e) => setCounterId(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2">
                  <option value="">{t('mv.noCounterOption')}</option>
                  {counters.map((c) => {
                    const city = isUrdu && c.city_ur ? c.city_ur : c.city
                    const name = isUrdu && c.name_ur ? c.name_ur : c.name
                    return <option key={c.id} value={c.id}>{city}{name ? ` · ${name}` : ''}</option>
                  })}
                </select>
              </>
            )}
            {routeStops.length > 0 && selectedRoute && (
              <>
                <div className="flex gap-1.5 mb-2">
                  <button type="button" onClick={() => setPickupMode('stop')}
                    className={`flex-1 px-2.5 py-1.5 rounded-lg font-sans text-[11.5px] font-semibold cursor-pointer ${pickupMode === 'stop' ? 'bg-[#166534] text-white' : 'border border-[#e5e2d0] text-[#64748b]'}`}>
                    {t('mv.pickupModeStopOption')}
                  </button>
                  <button type="button" onClick={() => setPickupMode('map')}
                    className={`flex-1 px-2.5 py-1.5 rounded-lg font-sans text-[11.5px] font-semibold cursor-pointer ${pickupMode === 'map' ? 'bg-[#166534] text-white' : 'border border-[#e5e2d0] text-[#64748b]'}`}>
                    {t('mv.pickupModeMapOption')}
                  </button>
                </div>
                {/* 2026-11-19: real fix — "Listed stop" opens a plain
                    list of this route's real terminals/stops now
                    (TerminalStopPicker), never a map. The map stays
                    exactly where the reference puts it: "Map pickup"
                    only. */}
                {pickupMode === 'stop' ? (
                  <>
                    <button type="button" onClick={() => setShowStopPicker(true)}
                      className="w-full flex items-center justify-between px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2 cursor-pointer">
                      <span className="text-[#64748b]">{t('mv.boardingStopLabel')}</span>
                      <span className="font-semibold text-[#166534]">
                        {(() => {
                          const bs = boardStopId ? routeStops.find((s) => s.id === boardStopId) : null
                          return stopLabel(bs) ?? (isUrdu && selectedRoute.origin_ur ? selectedRoute.origin_ur : selectedRoute.origin)
                        })()}
                      </span>
                    </button>
                    {/* Item 6, 2026-12-24: new -- the form had no
                        drop-off stop at all, only a board stop. */}
                    <button type="button" onClick={() => setShowAlightStopPicker(true)}
                      className="w-full flex items-center justify-between px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2 cursor-pointer">
                      <span className="text-[#64748b]">{t('mv.alightStopLabel')}</span>
                      <span className="font-semibold text-[#166534]">
                        {(() => {
                          const as = alightStopId ? routeStops.find((s) => s.id === alightStopId) : null
                          return stopLabel(as) ?? (isUrdu && selectedRoute.destination_ur ? selectedRoute.destination_ur : selectedRoute.destination)
                        })()}
                      </span>
                    </button>
                  </>
                ) : (
                  <>
                    <button type="button" onClick={() => setShowPickupPicker(true)}
                      className="w-full flex items-center justify-between px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2 cursor-pointer">
                      <span className="text-[#64748b]">{t('mv.choosePickupPinLabel')}</span>
                      <span className="font-semibold text-[#166534] ltr-num">{pickupLat != null ? `${pickupLat.toFixed(4)}, ${pickupLng!.toFixed(4)}` : '—'}</span>
                    </button>
                    {pickupLat != null && (
                      <>
                        <label className="t-label block mb-1">{t('mv.pickupPointNotePlaceholder')}</label>
                        <input value={pickupPoint} onChange={(e) => setPickupPoint(e.target.value)} placeholder=""
                          className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2" />
                        <p className="font-sans text-[10.5px] text-amber-700 bg-amber-50 rounded-lg px-2.5 py-1.5 mb-2">{t('mv.pickupApprovalNeededHint')}</p>
                      </>
                    )}
                  </>
                )}
              </>
            )}
            <button type="button" onClick={() => {
                if (pickupMode === 'map' && (pickupLat == null || pickupLng == null)) { toast.error(t('mv.pickPickupPinError')); return }
                setBookingStep(2)
              }} className="w-full px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer">
              {t('mv.bookingStepNextBtn')}
            </button>
          </>
          )}
          {bookingStep === 2 && (
          <>
            <div className="flex gap-2 mb-2">
              <input value={passengerName} onChange={(e) => setPassengerName(e.target.value)} placeholder={t('mv.passengerNamePlaceholder')}
                className="flex-1 min-w-0 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
              <input value={passengerMobile} onChange={(e) => setPassengerMobile(e.target.value)} placeholder={t('mv.passengerMobilePlaceholder')}
                className="flex-1 min-w-0 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </div>
            {passengerHistory && (
              <div className="flex items-center justify-between gap-2 px-3 py-2 bg-[#F0FDF4] border border-[#166534] rounded-lg mb-2">
                <p className="font-sans text-[11px] text-[#166534] flex-1">
                  {t('mv.returningPassengerLabel').replace('{n}', String(passengerHistory.trip_count))}
                  {passengerHistory.last_origin && passengerHistory.last_destination ? <> · <RouteLabel from={passengerHistory.last_origin} to={passengerHistory.last_destination} /></> : ''}
                  {passengerHistory.last_travel_date ? ` · ${passengerHistory.last_travel_date}` : ''}
                </p>
                {passengerHistory.last_full_name && !passengerName.trim() && (
                  <button type="button" onClick={() => setPassengerName(passengerHistory.last_full_name!)}
                    className="shrink-0 font-sans text-[11px] font-bold text-[#166534] cursor-pointer underline underline-offset-2">
                    {t('mv.useThisNameBtn')}
                  </button>
                )}
              </div>
            )}
            <label className="t-label block mb-1">{t('mv.emergencyContactPlaceholder')}</label>
            <input value={emergencyPhone} onChange={(e) => setEmergencyPhone(e.target.value)} placeholder=""
              className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2 ltr-num" />
            <div className="flex gap-2">
              <button type="button" onClick={() => setBookingStep(1)} className="flex-1 px-4 py-2.5 rounded-xl border border-[#e5e2d0] font-sans text-[13.5px] font-bold text-[#64748b] cursor-pointer">
                {t('mv.bookingStepBackBtn')}
              </button>
              <button type="button" onClick={() => {
                  if (!passengerName.trim()) { toast.error(t('mv.fillManualBookingErrorName')); return }
                  if (!passengerMobile.trim()) { toast.error(t('mv.fillManualBookingErrorMobile')); return }
                  setBookingStep(3)
                }} className="flex-1 px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer">
                {t('mv.bookingStepNextBtn')}
              </button>
            </div>
          </>
          )}
          {bookingStep === 3 && (
          <>
            {/* 2026-11-27: real reorder — Seats / Amount / Discount /
                Payment now come before passenger-name entry, with the
                seat picker right alongside them, so "Add passenger
                details" (moved below, auto-opening for 2+ seats) is the
                natural next step once seats are actually chosen. */}
            {/* P6a/P6d, 2026-12-24: the seat count and payment-method
                boxes had no label at all, and the payment dropdown's
                JazzCash option was hardcoded English even in Urdu mode. */}
            <div className="flex gap-2 mb-2">
              <div className="w-20">
                <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.seatsLabel')}</label>
                <input type="number" min={1} max={seating?.totalSeats} value={seats} onChange={(e) => setSeats(Math.max(1, Number(e.target.value)))}
                  className="w-20 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
              </div>
              <div className="flex-1">
                <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.paymentMethodLabel')}</label>
                <select value={method} onChange={(e) => setMethod(e.target.value)} className="w-full px-2 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px]">
                  <option value="cash">{t('mv.paymentCash')}</option>
                  <option value="jazzcash">{t('pp.method.jazzcash')}</option>
                </select>
              </div>
            </div>
            {/* Item 6, 2026-12-24: this used to be placeholder-only --
                an untouched field submitted as a ₨0 fare. Now prefilled
                for real (see the netSuggestedFare effect above); a
                staffer can still change it, but a real difference now
                needs a reason, shown just below.
                P6b, 2026-12-24: that same change had swapped this field's
                placeholder to a generic "amount" key -- restored to the
                fare-specific label, with a real <label> on top of it too. */}
            <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.fareCollectedLabel')}</label>
            <input type="number" value={amount} onChange={(e) => setAmount(e.target.value)}
              placeholder=""
              className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2 ltr-num" />
            {fareIsOverridden && (
              <input value={fareOverrideReason} onChange={(e) => setFareOverrideReason(e.target.value)} placeholder={t('mv.fareOverrideReasonPlaceholder')}
                className="w-full px-3 py-2 border border-amber-400 bg-amber-50 rounded-lg font-sans text-[13px] mb-2" />
            )}

            {/* Real ask, 2026-11-27: "make the discount section for
                ticket booking too" — nothing like this existed before.
                Both % and flat Rs, staff picks per sale.
                D2, Dec 27 fix order: this row had no label at all. */}
            <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.discountLabel')}</label>
            <div className="flex items-center gap-2 mb-2">
              <Percent size={13} className="text-[#64748b] shrink-0" />
              <div className="flex gap-1 shrink-0">
                <button type="button" onClick={() => setDiscountMode('pct')}
                  className={`px-2 py-1.5 rounded-lg font-sans text-[11px] font-bold cursor-pointer ${discountMode === 'pct' ? 'bg-[#166534] text-white' : 'border border-[#e5e2d0] text-[#64748b]'}`}>
                  {t('mv.discountModePctOption')}
                </button>
                <button type="button" onClick={() => setDiscountMode('value')}
                  className={`px-2 py-1.5 rounded-lg font-sans text-[11px] font-bold cursor-pointer ${discountMode === 'value' ? 'bg-[#166534] text-white' : 'border border-[#e5e2d0] text-[#64748b]'}`}>
                  {t('mv.discountModeValueOption')}
                </button>
              </div>
              <input type="number" min={0} value={discountAmount} onChange={(e) => setDiscountAmount(e.target.value)} placeholder={t('mv.discountAmountPlaceholder')}
                className="flex-1 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </div>
            {selectedRoute && (discountPct > 0 || discountValue > 0) && (
              <div className="flex items-center justify-between gap-2 px-2.5 py-1.5 bg-[#f8f6ee] rounded-lg mb-2">
                <span className="font-sans text-[11px] text-[#64748b]">
                  {t('mv.netFareLabel')}: <span className="font-bold text-[#166534] ltr-num">₨{fmt(netSuggestedFare)}</span>
                </span>
                <button type="button" onClick={() => setAmount(String(netSuggestedFare))} className="font-sans text-[11px] font-bold text-[#166534] cursor-pointer">{t('mv.useThisFareBtn')}</button>
              </div>
            )}

            {seating?.isVanKind && (
              <div className="mb-2.5">
                {isReturn && <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-[#64748b] mb-1">{t('mv.outboundSeatsHeading')}</p>}
                <SeatPickerField totalSeats={seating.totalSeats} takenSeatNumbers={takenSeats} seatsNeeded={seats} selected={selectedSeats} onChange={setSelectedSeats} isSleeper={seating.isSleeper} ladiesSeatNumbers={seating.ladiesSeatNumbers ?? undefined} />
              </div>
            )}

            <button type="button" onClick={() => setShowPassengers((s) => !s)} className="font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer mb-2">
              {showPassengers ? t('mv.hidePassengerDetailsBtn') : t('mv.addPassengerDetailsBtn')}
            </button>
            {showPassengers && (
              <div className="bg-[#f8f6ee] rounded-lg p-2.5 mb-2.5 flex flex-col gap-2">
                <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-[#64748b]">{t('mv.paidPassengersLabel')}</p>
                <p className="font-sans text-[10.5px] text-[#94a3b8] -mt-1">{t('mv.addPassengerNamesHint')}</p>
                {paidPassengers.map((p, i) => (
                  <div key={i} className="flex gap-2">
                    <input value={p.full_name} onChange={(e) => setPaidPassengers((arr) => arr.map((x, j) => j === i ? { ...x, full_name: e.target.value } : x))}
                      placeholder={t('mv.passengerNamePlaceholder')} className="flex-1 min-w-0 px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px]" />
                    {/* Real bug caught live, 2026-12-26: a native
                        <select> with no explicit width auto-sizes to
                        its CURRENTLY SELECTED option's text — so an
                        unfilled gender ("Gender" placeholder) renders
                        a different width than a filled one ("Male"),
                        shifting every box after it in the row. Fixed
                        widths keep every row's columns in the same
                        screen position regardless of which option is
                        selected. */}
                    <select value={p.gender} onChange={(e) => setPaidPassengers((arr) => arr.map((x, j) => j === i ? { ...x, gender: e.target.value } : x))}
                      className="shrink-0 w-[72px] px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]">
                      <option value="">{t('mv.genderPlaceholder')}</option>
                      <option value="male">{t('mv.genderMale')}</option>
                      <option value="female">{t('mv.genderFemale')}</option>
                    </select>
                    {/* 2026-11-17: booking wizard Phase A — passenger
                        type drives the fare suggestion below; never
                        sent to record_manual_booking (no column for
                        it), purely a client-side pricing aid. */}
                    <select value={p.type} onChange={(e) => setPaidPassengers((arr) => arr.map((x, j) => j === i ? { ...x, type: e.target.value } : x))}
                      className="shrink-0 w-[88px] px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]">
                      <option value="adult">{t('mv.passengerTypeAdult')}</option>
                      <option value="child">{t('mv.passengerTypeChild')}</option>
                      <option value="infant_seat">{t('mv.passengerTypeInfantSeat')}</option>
                    </select>
                  </div>
                ))}
                {selectedRoute && (
                  <div className="flex items-center justify-between gap-2 px-2.5 py-1.5 bg-white rounded-lg">
                    <span className="font-sans text-[11px] text-[#64748b]">
                      {t('mv.suggestedFareLabel')}: <span className="font-bold text-[#166534] ltr-num">₨{fmt(suggestedFare)}</span>
                    </span>
                    <button type="button" onClick={() => setAmount(String(suggestedFare))} className="font-sans text-[11px] font-bold text-[#166534] cursor-pointer">{t('mv.useThisFareBtn')}</button>
                  </div>
                )}
                <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-[#64748b] mt-1">{t('mv.freeChildrenLabel')}</p>
                <p className="font-sans text-[10.5px] text-[#94a3b8]">{seats >= 2 ? t('mv.freeChildPolicyMulti') : t('mv.freeChildPolicySingle')}</p>
                {freeChildren.map((c, i) => (
                  <div key={i} className="flex gap-2">
                    <input value={c.full_name} onChange={(e) => setFreeChildren((arr) => arr.map((x, j) => j === i ? { ...x, full_name: e.target.value } : x))}
                      placeholder={t('mv.childNamePlaceholder')} className="flex-1 min-w-0 px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px]" />
                    <input type="number" min={0} value={c.age} onChange={(e) => setFreeChildren((arr) => arr.map((x, j) => j === i ? { ...x, age: e.target.value } : x))}
                      placeholder={t('mv.childAgePlaceholder')} className="w-20 px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
                    <button type="button" onClick={() => setFreeChildren((arr) => arr.filter((_, j) => j !== i))} className="p-1.5 text-[#b91c1c] cursor-pointer"><X size={14} /></button>
                  </div>
                ))}
                <button type="button" onClick={() => setFreeChildren((arr) => [...arr, { full_name: '', age: '' }])}
                  className="flex items-center gap-1 font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer">
                  <Baby size={13} /> {t('mv.addFreeChildBtn')}
                </button>
              </div>
            )}

            {/* 2026-11-19: real fix — Return only ever makes sense on
                a route the vehicle actually runs back on (is_two_way).
                The outbound leg above is now fully specified (date,
                stop, passenger, seats) before Return is even offered —
                the old layout asked for a return seat before the
                outbound date was chosen, which is what broke it. */}
            {selectedRoute?.is_two_way && (
              <>
                <div className="flex gap-1.5 mb-2">
                  <button type="button" onClick={() => setIsReturn(false)}
                    className={`flex-1 px-2.5 py-1.5 rounded-lg font-sans text-[11.5px] font-semibold cursor-pointer ${!isReturn ? 'bg-[#166534] text-white' : 'border border-[#e5e2d0] text-[#64748b]'}`}>
                    {t('mv.oneWayOption')}
                  </button>
                  <button type="button" onClick={() => { setIsReturn(true); if (!returnDate) setReturnDate(bookTravelDate) }}
                    className={`flex-1 px-2.5 py-1.5 rounded-lg font-sans text-[11.5px] font-semibold cursor-pointer ${isReturn ? 'bg-[#166534] text-white' : 'border border-[#e5e2d0] text-[#64748b]'}`}>
                    {t('mv.returnOption')}
                  </button>
                </div>
                {isReturn && (
                  <div className="bg-[#f8f6ee] rounded-lg p-2.5 mb-2.5 flex flex-col gap-2">
                    <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-[#64748b]">{t('mv.returnJourneyHeading')}</p>
                    <p className="font-sans text-[11px] font-bold text-[#166534]"><RouteLabel from={isUrdu && selectedRoute.destination_ur ? selectedRoute.destination_ur : selectedRoute.destination} to={isUrdu && selectedRoute.origin_ur ? selectedRoute.origin_ur : selectedRoute.origin} /></p>
                    <label className="block font-sans text-[11px] font-bold text-[#64748b] -mb-1">{t('mv.returnDateLabel')}</label>
                    <button type="button" onClick={() => setShowReturnDatePicker(true)}
                      className="w-full flex items-center justify-between gap-2 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] cursor-pointer bg-white">
                      <span className="flex items-center gap-1.5 font-semibold text-[#1e293b] ltr-num"><CalendarDays size={14} className="text-[#64748b]" /> {returnDate}</span>
                      <span className="font-sans text-[11px] font-bold text-[#166534]">{t('mv.changeDateLink')}</span>
                    </button>
                    <button type="button" onClick={() => setShowReturnStopPicker(true)}
                      className="w-full flex items-center justify-between px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] cursor-pointer bg-white">
                      <span className="text-[#64748b]">{t('mv.returnBoardingStopLabel')}</span>
                      <span className="font-semibold text-[#166534]">
                        {(() => {
                          const bs = returnBoardStopId ? routeStops.find((s) => s.id === returnBoardStopId) : null
                          return stopLabel(bs) ?? (isUrdu && selectedRoute.destination_ur ? selectedRoute.destination_ur : selectedRoute.destination)
                        })()}
                      </span>
                    </button>
                    {/* Real fix, 2026-11-27: "why are we not adding the
                        ticket amount in the return booking, why the
                        system is telling me it'll be calculated
                        automatically?" — the field was always editable
                        (record_manual_return_booking already respects
                        any typed amount, only falls back to its own
                        fraction-of-fare math when left blank), the
                        complaint was that staff could never SEE that
                        computed number before submitting. Now shown
                        live, same "suggested fare · use this" pattern
                        the outbound passenger section already has, with
                        its own discount control applied on top. */}
                    <div className="flex items-center justify-between gap-2 px-2.5 py-1.5 bg-white rounded-lg border border-[#e5e2d0]">
                      <span className="font-sans text-[11px] text-[#64748b]">
                        {t('mv.suggestedReturnFareLabel')}: <span className="font-bold text-[#166534] ltr-num">₨{fmt(netSuggestedReturnFare)}</span>
                      </span>
                      <button type="button" onClick={() => setReturnAmount(String(netSuggestedReturnFare))} className="font-sans text-[11px] font-bold text-[#166534] cursor-pointer">{t('mv.useThisFareBtn')}</button>
                    </div>
                    <input type="number" value={returnAmount} onChange={(e) => setReturnAmount(e.target.value)} placeholder={t('mv.returnFareAutoPlaceholder')}
                      className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-2 ltr-num" />
                    {returnFareIsOverridden && (
                      <input value={returnFareOverrideReason} onChange={(e) => setReturnFareOverrideReason(e.target.value)} placeholder={t('mv.fareOverrideReasonPlaceholder')}
                        className="w-full px-3 py-2 border border-amber-400 bg-amber-50 rounded-lg font-sans text-[13px] mb-2" />
                    )}
                    <label className="block font-sans text-[10.5px] font-bold text-[#64748b] mb-1">{t('mv.discountLabel')}</label>
                    <div className="flex items-center gap-2">
                      <Percent size={13} className="text-[#64748b] shrink-0" />
                      <div className="flex gap-1 shrink-0">
                        <button type="button" onClick={() => setReturnDiscountMode('pct')}
                          className={`px-2 py-1.5 rounded-lg font-sans text-[11px] font-bold cursor-pointer ${returnDiscountMode === 'pct' ? 'bg-[#166534] text-white' : 'border border-[#e5e2d0] text-[#64748b]'}`}>
                          {t('mv.discountModePctOption')}
                        </button>
                        <button type="button" onClick={() => setReturnDiscountMode('value')}
                          className={`px-2 py-1.5 rounded-lg font-sans text-[11px] font-bold cursor-pointer ${returnDiscountMode === 'value' ? 'bg-[#166534] text-white' : 'border border-[#e5e2d0] text-[#64748b]'}`}>
                          {t('mv.discountModeValueOption')}
                        </button>
                      </div>
                      <input type="number" min={0} value={returnDiscountAmount} onChange={(e) => setReturnDiscountAmount(e.target.value)} placeholder={t('mv.discountAmountPlaceholder')}
                        className="flex-1 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                    </div>
                    {seating?.isVanKind && (
                      <>
                        <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-[#64748b]">{t('mv.returnSeatsHeading')}</p>
                        <SeatPickerField totalSeats={seating.totalSeats} takenSeatNumbers={returnTakenSeats} seatsNeeded={seats} selected={returnSelectedSeats} onChange={setReturnSelectedSeats} isSleeper={seating.isSleeper} ladiesSeatNumbers={seating.ladiesSeatNumbers ?? undefined} />
                      </>
                    )}
                  </div>
                )}
              </>
            )}

            {isAccountantBlocked ? (
              <p className="font-sans text-[12px] text-[#b91c1c] text-center py-2">{t('mv.accountantBookingsBlockedHint')}</p>
            ) : companyProfileBlocked ? (
              <p className="font-sans text-[12px] text-dp-error bg-red-50 border border-red-200 rounded-lg px-3 py-2.5 text-center">{t('mv.companyProfileBlockedHint')}</p>
            ) : (
              <div className="flex gap-2">
                <button type="button" onClick={() => setBookingStep(2)} disabled={recording} className="flex-1 px-4 py-2.5 rounded-xl border border-[#e5e2d0] font-sans text-[13.5px] font-bold text-[#64748b] cursor-pointer disabled:opacity-50">
                  {t('mv.bookingStepBackBtn')}
                </button>
                <button onClick={() => recordBooking()} disabled={recording} className="flex-1 px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
                  {recording ? t('action.loading') : t('mv.recordBookingBtn')}
                </button>
              </div>
            )}
          </>
          )}
          </>
        )}
        </FleetPanelBody>
      </FleetPanel>

      <ActionConfirmSheet
        open={noCounterConfirmOpen}
        title={t('mv.confirmNoCounterWalkupTitle')}
        fields={[
          { label: t('mv.passengerNameLabel'), value: passengerName || '—' },
          { label: t('mv.confirmFieldAmount'), value: amount ? `₨${amount}` : '—' },
        ]}
        resultText={t('mv.confirmNoCounterWalkupHint')}
        confirmLabel={t('mv.confirmNoCounterWalkupBtn')}
        confirmTone="neutral"
        busy={recording}
        onConfirm={() => { setNoCounterConfirmOpen(false); recordBooking(true) }}
        onCancel={() => setNoCounterConfirmOpen(false)}
      />

      {/* Find a booking — defaults to today (= "today's bookings"),
          change the date to check a future run's position, type a
          name/mobile to find one specific booking either source. */}
      <FleetPanel>
        <FleetPanelHead icon={<Search size={14} />} title={t('mv.findBookingHeading')} description={t('mv.panelDesc.findBooking')}
          action={found.length > 0 ? <span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10px] font-bold ltr-num">{found.length}</span> : undefined} />
        <div className="flex flex-wrap gap-2 px-3.5 py-2.5 border-b border-[#f1f5f9] bg-[#F9F9F6]">
          {/* Real ask, 2026-12-26: "a list of all the seats this month
              booked by the terminal staff on this whole terminal" --
              first cut was a separate read-only ledger panel, which the
              user caught duplicating this very search (one list could
              act on a row, the other couldn't). This toggle is that
              same ask, folded in as just another filter: swaps the
              exact-date field for "every booking at one terminal, this
              month or ever," through the same actionable list below. */}
          <button type="button" onClick={() => setMonthMode((s) => !s)}
            className={`px-3 py-2 rounded-lg font-sans text-[12.5px] font-bold cursor-pointer ${monthMode ? 'bg-[#166534] text-white' : 'border border-[#e5e2d0] text-[#166534]'}`}>
            {t('mv.terminalLedgerToggleBtn')}
          </button>
          {monthMode ? (
            <>
              {!myCounter && counters.length > 1 && (
                <select value={monthModeCounterId} onChange={(e) => setMonthModeCounterId(e.target.value)}
                  className="px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px]">
                  {counters.map((c) => <option key={c.id} value={c.id}>{c.city}{c.name ? ` · ${c.name}` : ''}</option>)}
                </select>
              )}
              <button type="button" onClick={() => setMonthModeAllTime((s) => !s)}
                className={`px-2.5 py-2 rounded-lg font-sans text-[11.5px] font-bold cursor-pointer border ${monthModeAllTime ? 'bg-[#166534] text-white border-[#166534]' : 'border-[#e5e2d0] text-[#166534]'}`}>
                {monthModeAllTime ? t('mv.ledgerShowingAllTimeBtn') : t('mv.ledgerShowAllTimeBtn')}
              </button>
            </>
          ) : (
            <input type="date" value={searchDate} onChange={(e) => setSearchDate(e.target.value)}
              className="px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
          )}
          <select value={statusFilter} onChange={(e) => setStatusFilter(e.target.value)}
            className="px-2 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px]">
            <option value="all">{t('mv.statusFilterAllOption')}</option>
            <option value="confirmed">{t('mv.statusFilterConfirmedOption')}</option>
            <option value="pending">{t('mv.statusFilterPendingOption')}</option>
            <option value="cancelled">{t('mv.statusFilterCancelledOption')}</option>
          </select>
          {routeId && (
            <select value={tripOnly ? 'trip' : 'all'} onChange={(e) => setTripOnly(e.target.value === 'trip')}
              className="px-2 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px]">
              <option value="trip">{t('mv.tripFilterThisTripOption')}</option>
              <option value="all">{t('mv.tripFilterAllRoutesOption')}</option>
            </select>
          )}
          <div className="relative flex-1 min-w-[140px]">
            <Search size={14} className="absolute start-3 top-1/2 -translate-y-1/2 text-[#94a3b8]" />
            <input value={searchQuery} onChange={(e) => setSearchQuery(e.target.value)} onKeyDown={(e) => e.key === 'Enter' && runSearch()}
              placeholder={t('mv.searchByNameMobilePlaceholder')} className="w-full ps-9 pe-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
          </div>
          <button onClick={runSearch} disabled={searching} className="px-3 py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
            {searching ? t('action.loading') : t('mv.searchBtn')}
          </button>
          <button type="button" onClick={() => setShowScanner(true)} title={t('mv.scanTicketQrBtn')}
            className="px-3 py-2 rounded-lg border border-[#e5e2d0] text-[#166534] cursor-pointer">
            <ScanLine size={16} />
          </button>
        </div>
        {showScanner && <BarcodeScannerModal onDetected={handleScan} onClose={() => setShowScanner(false)} />}
        {scanLoading && (
          <div className="fixed inset-0 z-[90] bg-black/40 flex items-center justify-center"><LoadingDots /></div>
        )}
        {scanResult && (() => {
          // D4.3: "Result sheet: big status: success... warning...
          // danger... Vibration + sound on result." Reuses this page's
          // own boardFound() for the actual board call either way --
          // the warning case's button only differs in label, not in
          // what it calls, since there's no separate "mark paid"
          // action distinct from boarding in the current backend.
          const b = scanResult === 'not_found' ? null : scanResult
          const isCancelled = b && (b.status === 'cancelled' || b.status === 'rejected')
          const isBoarded = b && !!b.boarded_at
          const isPaymentDue = b && !isCancelled && !isBoarded && b.status === 'announced'
          const tone = !b || isCancelled || isBoarded ? 'danger' : isPaymentDue ? 'warning' : 'success'
          const toneStyle = tone === 'danger' ? { bg: '#FEF2F2', fg: '#b91c1c' } : tone === 'warning' ? { bg: '#FFFBEB', fg: '#b45309' } : { bg: '#F0FDF4', fg: '#166534' }
          const heading = !b ? t('mv.scanResultNotFoundHeading')
            : isCancelled ? t('mv.scanResultCancelledHeading')
            : isBoarded ? t('mv.scanResultAlreadyBoardedHeading')
            : isPaymentDue ? t('mv.scanResultPaymentDueHeading')
            : t('mv.scanResultBoardedHeading')
          return (
            <MobilityBottomSheet title={heading} onClose={() => setScanResult(null)}>
              <div className="flex flex-col gap-3">
                <div className="rounded-xl p-3.5 text-center" style={{ background: toneStyle.bg, color: toneStyle.fg }}>
                  <p className="font-sans text-[15px] font-extrabold">{heading}</p>
                </div>
                {b && (
                  <>
                    <p className="font-sans text-[14px] font-bold text-[#0f172a]"><RouteLabel from={isUrdu && b.origin_ur ? b.origin_ur : b.origin} to={isUrdu && b.destination_ur ? b.destination_ur : b.destination} /></p>
                    <p className="font-sans text-[12.5px] text-[#64748b]">{b.passenger_name}{b.seats > 1 ? ` · ${b.seats}` : ''}{b.ticket_no ? ` · #${b.ticket_no}` : ''}</p>
                    {isPaymentDue && <p className="font-sans text-[13px] font-bold text-[#b45309] ltr-num">₨{fmt(b.amount_pkr)}</p>}
                    {isBoarded && <p className="font-sans text-[11.5px] text-[#64748b] ltr-num">{fmtTime12(new Date(b.boarded_at!).toTimeString().slice(0, 5), isUrdu)}</p>}
                  </>
                )}
                <div className="flex items-center gap-2">
                  {b && !isCancelled && !isBoarded && (
                    <button onClick={() => scanResultBoard(b)} disabled={busyId === b.id}
                      className="flex-1 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13px] font-bold cursor-pointer disabled:opacity-50">
                      {isPaymentDue ? t('mv.collectCashAndBoardBtn') : t('mv.boardBtn')}
                    </button>
                  )}
                  <button onClick={() => setScanResult(null)} className="flex-1 py-2.5 rounded-xl border border-[#e5e2d0] font-sans text-[13px] font-bold cursor-pointer">
                    {t('action.back')}
                  </button>
                </div>
              </div>
            </MobilityBottomSheet>
          )
        })()}

        {found.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noBookingsFoundHint')}</p>
        ) : (
          <>
          <FleetColumnLabels labels={[t('mv.passengerNamePlaceholder'), t('w.amount')]} />
          <div className="flex flex-col divide-y divide-[#f1f5f9]">
            {found.map((b) => {
              // 2026-11-18: real bug the audit's status-filter fix would
              // otherwise have exposed — cancelled/rejected bookings
              // were never visible here before, so nothing gated the
              // Board/Reschedule/Cancel actions against them; both
              // checked only boarded_at. Now that status.filter='all'
              // can surface a cancelled row, it must render as inert.
              const isCancelled = b.status === 'cancelled' || b.status === 'rejected'
              const isPending = b.status === 'announced'
              // 960: a rider who was confirmed but never boarded — the
              // "could not reach or catch the bus" case the user asked
              // about directly. Renders inert, same as cancelled.
              const isNoShow = b.status === 'no_show'
              const isDroppedOff = !!b.dropped_off_at
              // App-sourced bookings (b.counter_id always null) are unaffected by
              // 926 — only manual/counter-sold rows get terminal-scoped.
              const isLocked = isAccountantBlocked || (b.source === 'manual' && !canManageCounter(b.counter_id))
              // Eligible for no-show / move-to-another-bus: a confirmed
              // app seat that hasn't boarded or completed yet. Mirrors
              // mark_ride_booking_no_show / reassign_ride_booking_to_
              // route's own server-side checks exactly.
              const canNoShow = b.source === 'app' && b.status === 'announced' && !!b.seat_accepted_at && !b.boarded_at && !b.dropped_off_at
              const canReassign = b.source === 'app' && b.status === 'announced' && !b.boarded_at && !b.dropped_off_at
              return (
              <div key={`${b.source}-${b.id}`} className="px-3.5 py-2.5">
                <div className="flex items-center justify-between gap-2">
                  <div className="min-w-0">
                    <p className="font-sans text-[12.5px] font-semibold text-[#1e293b] truncate">{b.passenger_name}{b.passenger_mobile ? ` · ${b.passenger_mobile}` : ''}</p>
                    {/* Item 7, 2026-12-24: seat numbers and the boarding
                        stop were already in this row's own data (the
                        RPC already selected them) but never rendered. */}
                    <p className="font-sans text-[10.5px] text-[#94a3b8]">
                      <RouteLabel from={isUrdu && b.origin_ur ? b.origin_ur : b.origin} to={isUrdu && b.destination_ur ? b.destination_ur : b.destination} /> · {b.owner_name} · {b.seats} {t('mv.seatsSuffix')}{b.seat_numbers?.length ? ` (#${b.seat_numbers.join(', ')})` : ''} · <span className="ltr-num">{b.travel_date}</span>
                      {b.return_leg_of && ` · ${t('mv.returnLegTag')}`}
                    </p>
                    {b.board_stop_label && <p className="font-sans text-[10.5px] text-[#94a3b8]">{t('mv.boardingStopLabel')}: {isUrdu && b.board_stop_label_ur ? b.board_stop_label_ur : b.board_stop_label}</p>}
                    <p className="font-sans text-[10.5px] text-[#94a3b8] ltr-num flex items-center gap-1.5 flex-wrap">
                      {b.ticket_no ? `#${b.ticket_no}` : ''}
                      {/* Dec 29 retest 2.4: same word statusFor() gives
                          every other screen for these 3 codes -- this
                          pill's own tone/shape stays FleetStatusPill's,
                          consistent with the rest of this dashboard. */}
                      {isDroppedOff ? <FleetStatusPill tone="blue">{isUrdu ? statusFor('completed').wordUr : statusFor('completed').wordEn}</FleetStatusPill> : b.boarded_at && <FleetStatusPill tone="green">{isUrdu ? statusFor('boarded').wordUr : statusFor('boarded').wordEn}</FleetStatusPill>}
                      {isCancelled && <FleetStatusPill tone="red">{isUrdu ? statusFor('cancelled').wordUr : statusFor('cancelled').wordEn}</FleetStatusPill>}
                      {isNoShow && <FleetStatusPill tone="red">{isUrdu ? statusFor('no_show').wordUr : statusFor('no_show').wordEn}</FleetStatusPill>}
                      {isPending && <FleetStatusPill tone="amber">{t('mv.statusFilterPendingOption')}</FleetStatusPill>}
                    </p>
                    {/* 2026-12-26: "where did the money go" -- the whole
                        reason the Terminal Ledger panel existed before
                        being folded in here. Payment method wasn't
                        shown anywhere in this card at all; who recorded
                        a counter sale is new from the same merge. */}
                    <p className="font-sans text-[10.5px] text-[#94a3b8] flex items-center gap-1 flex-wrap">
                      {b.payment_method && <span>{t(`pp.method.${b.payment_method}`, b.payment_method)}</span>}
                      {b.booked_by_name && <span>· {t('mv.bookedByLabel')}: {b.booked_by_name}</span>}
                    </p>
                    {b.luggage_note && <p className="font-sans text-[10.5px] text-[#94a3b8]">🧳 {b.luggage_note}</p>}
                  </div>
                  <div className="shrink-0 flex items-center gap-2">
                    {b.passenger_mobile && (
                      <>
                        <a href={`tel:${b.passenger_mobile}`} className="p-1 text-[#64748b]"><Phone size={13} /></a>
                        <a href={`https://wa.me/${normalizePakPhone(b.passenger_mobile)}`} target="_blank" rel="noopener noreferrer" className="p-1 text-[#166534]"><MessageCircle size={13} /></a>
                      </>
                    )}
                    <span className="font-sans text-[13px] font-bold text-[#166534] ltr-num">₨{fmt(b.amount_pkr)}</span>
                  </div>
                </div>
                {/* Item 7, 2026-12-24: there was no way at all to see a
                    ticket again once its original popup was closed —
                    kept outside the state ternary below since reprint
                    doesn't change anything, so it should stay available
                    even once a booking is boarded or cancelled. */}
                {b.source === 'manual' && b.ticket_no && (
                  <button onClick={() => reprintTicket(b)} className="mt-2 flex items-center justify-center gap-1 w-full px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#64748b] cursor-pointer">
                    <Printer size={13} /> {t('mv.reprintTicketBtn')}
                  </button>
                )}
                {/* 1.4, 2026-12-24: "appears in the booking's history" --
                    a cancelled booking found again here used to show
                    nothing about why, or what refund it got. */}
                {isCancelled && b.cancellation_reason && (
                  <p className="font-sans text-[10.5px] text-[#94a3b8] mt-1.5">
                    {b.cancellation_reason}
                    {b.refund_pct !== null && <> · {t('mv.refundGivenLabel')}: <span className="ltr-num">{Math.round(b.refund_pct)}%</span> (₨<span className="ltr-num">{fmt(b.refund_amount_pkr ?? 0)}</span>)</>}
                  </p>
                )}
                {isCancelled || isNoShow || isDroppedOff ? null : isLocked ? (
                  <p className="font-sans text-[11px] text-[#94a3b8] mt-2">{t('mv.cannotManageThisBookingHint')}</p>
                ) : rescheduling?.id === b.id ? (
                  <div className="flex flex-col gap-2 mt-2">
                    <div className="flex gap-2">
                      <input type="date" value={rescheduleDate} min={today()} onChange={(e) => { setRescheduleDate(e.target.value); setRescheduleSeats([]) }}
                        className="flex-1 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
                      <button onClick={confirmReschedule} disabled={busyId === b.id} className="px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">{t('action.save')}</button>
                      <button onClick={() => setRescheduling(null)} className="p-1.5 text-[#64748b] cursor-pointer"><X size={15} /></button>
                    </div>
                    {b.is_van_kind && (
                      <SeatPickerField totalSeats={b.total_seats} takenSeatNumbers={rescheduleTakenSeats} seatsNeeded={b.seats} selected={rescheduleSeats} onChange={setRescheduleSeats} isSleeper={b.is_sleeper} />
                    )}
                  </div>
                ) : reassigning?.id === b.id ? (
                  <div className="flex flex-col gap-2 mt-2">
                    <select value={reassignRouteId} onChange={(e) => setReassignRouteId(e.target.value)}
                      className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]">
                      <option value="">{t('mv.pickAnotherBusPlaceholder')}</option>
                      {allRoutes.filter((r) => r.id !== b.route_id).map((r) => (
                        <option key={r.id} value={r.id}>{r.vehicle_number || r.vehicle_type} · {routeArrowText(isUrdu && r.origin_ur ? r.origin_ur : r.origin, isUrdu && r.destination_ur ? r.destination_ur : r.destination)}{r.departure_time ? ` · ${fmtTime12(r.departure_time, isUrdu)}` : ''}</option>
                      ))}
                    </select>
                    <div className="flex gap-2">
                      <input type="date" value={reassignDate} min={today()} onChange={(e) => setReassignDate(e.target.value)}
                        placeholder={b.travel_date} className="flex-1 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
                      <button onClick={confirmReassign} disabled={busyId === b.id || !reassignRouteId} className="px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">{t('action.save')}</button>
                      <button onClick={() => { setReassigning(null); setReassignRouteId(''); setReassignDate('') }} className="p-1.5 text-[#64748b] cursor-pointer"><X size={15} /></button>
                    </div>
                    <p className="font-sans text-[10.5px] text-[#94a3b8]">{t('mv.reassignKeepsFareHint')}</p>
                  </div>
                ) : correcting?.id === b.id ? (
                  <div className="flex flex-col gap-2 mt-2">
                    <input value={correctName} onChange={(e) => setCorrectName(e.target.value)} placeholder={t('mv.passengerNamePlaceholder')}
                      className="w-full px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]" />
                    <label className="t-help block mb-0.5">{t('mv.passengerMobileOptionalPlaceholder')}</label>
                    <input value={correctMobile} onChange={(e) => setCorrectMobile(e.target.value)} placeholder=""
                      className="w-full px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
                    <div className="flex gap-2">
                      <button type="button" onClick={() => setShowCorrectBoardPicker(true)}
                        className="flex-1 flex items-center justify-between gap-1.5 px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] cursor-pointer text-start">
                        <span className="text-[#64748b]">{t('mv.boardingStopLabel')}</span>
                        <span className="font-semibold text-[#1e293b] truncate">
                          {(() => { const s = correctionStops.find((cs) => cs.id === correctBoardStopId); return stopLabel(s) ?? (correctBoardStopId ? b.board_stop_label : (isUrdu && b.origin_ur ? b.origin_ur : b.origin)) }) ()}
                        </span>
                      </button>
                      <button type="button" onClick={() => setShowCorrectAlightPicker(true)}
                        className="flex-1 flex items-center justify-between gap-1.5 px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] cursor-pointer text-start">
                        <span className="text-[#64748b]">{t('mv.alightStopLabel')}</span>
                        <span className="font-semibold text-[#1e293b] truncate">
                          {(() => { const s = correctionStops.find((cs) => cs.id === correctAlightStopId); return stopLabel(s) ?? (correctAlightStopId ? b.alight_stop_label : t('mv.noStopPickedLabel')) }) ()}
                        </span>
                      </button>
                    </div>
                    <div className="flex gap-2 items-end">
                      <div className="flex-1">
                        <label className="t-help block mb-0.5">{t('mv.fareCollectedLabel')}</label>
                        <input type="number" value={correctAmount} onChange={(e) => setCorrectAmount(e.target.value)} placeholder=""
                          className="w-full px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
                      </div>
                      <button onClick={confirmCorrection} disabled={busyId === b.id} className="px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">{t('action.save')}</button>
                      <button onClick={() => setCorrecting(null)} className="p-1.5 text-[#64748b] cursor-pointer"><X size={15} /></button>
                    </div>
                  </div>
                ) : (
                  <div className="flex flex-col gap-1.5 mt-2">
                    {!b.boarded_at && (
                      <input value={luggageDrafts[b.id] ?? ''} onChange={(e) => setLuggageDrafts((d) => ({ ...d, [b.id]: e.target.value }))}
                        placeholder={t('mv.luggageNotePlaceholder')} className="w-full px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]" />
                    )}
                    <div className="flex gap-2">
                      {!b.boarded_at && (
                        <button onClick={() => boardFound(b)} disabled={busyId === b.id} className="flex items-center justify-center gap-1 flex-1 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer disabled:opacity-50">
                          <UserCheck size={13} /> {t('mv.boardBtn')}
                        </button>
                      )}
                      <button onClick={() => { setRescheduling(b); setRescheduleDate(b.travel_date); setRescheduleSeats(b.seat_numbers ?? []) }} className="flex-1 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer">{t('mv.rescheduleBtn')}</button>
                      {/* L5, Dec 27 signed-in test run: an app booking is
                          the rider's own self-service seat, same reason
                          as the correction button below -- terminal
                          staff only ever cancels a counter sale they
                          themselves sold, never a rider's own app
                          booking (the server refuses it too, see
                          cancel_ride_booking). */}
                      {(staffContext?.role !== 'terminal_staff' || b.source === 'manual') && (
                        <button onClick={() => openCancelDialog(b)} disabled={busyId === b.id} className="flex-1 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#b91c1c] cursor-pointer disabled:opacity-50">{t('action.cancel')}</button>
                      )}
                    </div>
                    {/* 1161-item-3: "available until boarding" -- same
                        !b.boarded_at guard the Board button above uses.
                        Manual/counter sales only: app bookings are the
                        rider's own self-service booking, not something
                        terminal staff correct on their behalf. */}
                    {b.source === 'manual' && !b.boarded_at && (
                      <button onClick={() => openCorrection(b)} className="w-full px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer">{t('mv.correctBookingBtn')}</button>
                    )}
                    {/* "What is the status of the fleet incharge in case
                        any rider failed to get the bus on time" — these
                        two real asks, previously unbuildable: a direct
                        no-show mark, and moving the seat to another bus
                        entirely rather than just another date. */}
                    {(canNoShow || canReassign) && (
                      <div className="flex gap-2">
                        {canReassign && (
                          <button onClick={() => { setReassigning(b); setReassignRouteId(''); setReassignDate(b.travel_date) }} className="flex-1 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#1d4ed8] cursor-pointer">{t('mv.moveToAnotherBusBtn')}</button>
                        )}
                        {canNoShow && (
                          <button onClick={() => setPendingNoShow(b)} disabled={busyId === b.id} className="flex-1 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#b91c1c] cursor-pointer disabled:opacity-50">{t('mv.markNoShowBtn')}</button>
                        )}
                      </div>
                    )}
                  </div>
                )}
              </div>
              )
            })}
          </div>
          </>
        )}
      </FleetPanel>

      {showStopPicker && selectedRoute && (
        <TerminalStopPicker stops={routeStops} value={boardStopId} onChange={setBoardStopId} originLabel={isUrdu && selectedRoute.origin_ur ? selectedRoute.origin_ur : selectedRoute.origin} onClose={() => setShowStopPicker(false)} />
      )}

      {showAlightStopPicker && selectedRoute && (
        <TerminalStopPicker stops={routeStops} value={alightStopId} onChange={setAlightStopId} originLabel={isUrdu && selectedRoute.destination_ur ? selectedRoute.destination_ur : selectedRoute.destination} onClose={() => setShowAlightStopPicker(false)} />
      )}

      {showReturnStopPicker && selectedRoute && (
        <TerminalStopPicker stops={routeStops} value={returnBoardStopId} onChange={setReturnBoardStopId} originLabel={isUrdu && selectedRoute.destination_ur ? selectedRoute.destination_ur : selectedRoute.destination} onClose={() => setShowReturnStopPicker(false)} />
      )}

      {showCorrectBoardPicker && correcting && (
        <TerminalStopPicker stops={correctionStops} value={correctBoardStopId} onChange={setCorrectBoardStopId} originLabel={isUrdu && correcting.origin_ur ? correcting.origin_ur : correcting.origin} onClose={() => setShowCorrectBoardPicker(false)} />
      )}

      {showCorrectAlightPicker && correcting && (
        <TerminalStopPicker stops={correctionStops} value={correctAlightStopId} onChange={setCorrectAlightStopId} originLabel={isUrdu && correcting.destination_ur ? correcting.destination_ur : correcting.destination} onClose={() => setShowCorrectAlightPicker(false)} />
      )}

      {showPickupPicker && (
        <PickupPinMapPicker stops={routeStops} lat={pickupLat} lng={pickupLng} onChange={(la, ln) => { setPickupLat(la); setPickupLng(ln) }} onClose={() => setShowPickupPicker(false)} />
      )}

      {showDatePicker && routeId && (
        <AvailabilityCalendarPicker routeId={routeId} value={bookTravelDate} onChange={setBookTravelDate} onClose={() => setShowDatePicker(false)} title={t('mv.travelDateLabel')} />
      )}
      {showReturnDatePicker && routeId && (
        <AvailabilityCalendarPicker routeId={routeId} value={returnDate} onChange={setReturnDate} minDate={bookTravelDate} onClose={() => setShowReturnDatePicker(false)} title={t('mv.returnDateLabel')} direction="return" />
      )}

      {printedTicket && (
        <div className="fixed inset-0 bg-black/50 z-50 flex items-center justify-center p-4" onClick={() => setPrintedTicket(null)}>
          <div className="bg-white rounded-2xl max-w-[460px] w-full max-h-[85vh] overflow-y-auto shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div ref={ticketRef}><ManualTicketDocument data={printedTicket} /></div>
            <div className="flex flex-col gap-2 p-4 pt-0">
              {/* Real bug caught live, 2026-12-26: three flex-1 buttons
                  shared one row -- "Send via WhatsApp" and "Print
                  Ticket" are both long enough in Urdu that neither fit
                  on one line at this modal's width, wrapping to two
                  rows and making every button a different height.
                  Print is the one actually needed every single time
                  (a ticket is reprinted far more than it's emailed or
                  WhatsApp'd), so it gets its own full-width row; Email
                  and WhatsApp -- now just two items instead of three --
                  get enough room each to stay on one line. */}
              <button onClick={printTicket} className="w-full flex items-center justify-center gap-1.5 px-3 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer">
                <Printer size={14} /> {t('mv.printTicketBtn')}
              </button>
              <div className="flex gap-2">
                {printedTicket.passengerMobile && (
                  <button onClick={() => sendTicketWhatsapp(printedTicket)} className="flex-1 flex items-center justify-center gap-1.5 px-3 py-2.5 rounded-xl border border-[#166534] text-[#166534] font-sans text-[12.5px] font-bold cursor-pointer">
                    <MessageCircle size={14} /> {t('mv.sendWhatsappBtn')}
                  </button>
                )}
                <button onClick={() => emailTicket(printedTicket)} className="flex-1 flex items-center justify-center gap-1.5 px-3 py-2.5 rounded-xl border border-[#e5e2d0] text-[#334155] font-sans text-[12.5px] font-bold cursor-pointer">
                  <Mail size={14} /> {t('mv.emailTicketBtn')}
                </button>
              </div>
              <button onClick={() => setPrintedTicket(null)} className="w-full px-4 py-2.5 rounded-xl border border-[#e5e2d0] font-sans text-[13px] font-semibold text-[#64748b] cursor-pointer">{t('action.close')}</button>
            </div>
          </div>
        </div>
      )}

      {emailingTicket && (
        <MobilityBottomSheet title={t('mv.enterEmailPrompt')} onClose={() => setEmailingTicket(null)}>
          <input type="email" value={emailInput} onChange={(e) => setEmailInput(e.target.value)} placeholder="rider@example.com"
            className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num mb-3" dir="ltr" />
          <button onClick={submitEmailTicket} className="w-full py-2.5 rounded-lg bg-[#166534] text-white font-sans text-[13px] font-bold cursor-pointer">{t('action.next')}</button>
        </MobilityBottomSheet>
      )}

      {cancelling && (
        <MobilityBottomSheet title={t('mv.confirmCancelBookingTitle')} onClose={() => setCancelling(null)}>
          <p className="font-sans text-[12.5px] text-[#64748b] mb-3">{cancelling.passenger_name} · <RouteLabel from={isUrdu && cancelling.origin_ur ? cancelling.origin_ur : cancelling.origin} to={isUrdu && cancelling.destination_ur ? cancelling.destination_ur : cancelling.destination} /> · <span className="ltr-num">{cancelling.travel_date}</span></p>
          {cancelQuoteLoading ? (
            <div className="py-4"><LoadingDots /></div>
          ) : cancelQuote && (
            <p className="font-sans text-[12.5px] text-[#1e293b] mb-3 p-2.5 rounded-lg bg-[#f8fafc] border border-[#e5e2d0]">
              {cancelQuote.refund_pct >= 100 ? t('mv.fullRefundHint') : cancelQuote.refund_pct <= 0 ? t('mv.noRefundHint') : t('mv.partialRefundHint').replace('{pct}', String(Math.round(cancelQuote.refund_pct)))}
              {' '}<span className="font-bold ltr-num">₨{fmt(cancelQuote.refund_amount_pkr)}</span>
            </p>
          )}
          <label className="block font-sans text-[11.5px] font-semibold text-[#64748b] mb-1">{t('mv.cancellationReasonLabel')}</label>
          <textarea value={cancelReason} onChange={(e) => setCancelReason(e.target.value)} rows={2} placeholder={t('mv.cancellationReasonPlaceholder')}
            className="w-full px-2.5 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px] mb-3" />
          <div className="flex gap-2">
            <button onClick={() => setCancelling(null)} disabled={busyId === cancelling.id}
              className="flex-1 py-2 rounded-lg border border-[#e5e2d0] font-sans text-[12.5px] font-semibold text-[#64748b] cursor-pointer disabled:opacity-50">{t('action.cancel')}</button>
            <button onClick={confirmCancelDialog} disabled={busyId === cancelling.id || !cancelReason.trim() || cancelQuoteLoading}
              className="flex-1 py-2 rounded-lg bg-[#b91c1c] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">{busyId === cancelling.id ? t('action.loading') : t('mv.confirmCancelBookingBtn')}</button>
          </div>
        </MobilityBottomSheet>
      )}
      <ConfirmDialog open={!!pendingNoShow} title={pendingNoShow?.passenger_name ?? t('action.confirm')} message={t('mv.confirmNoShowHint')}
        confirmLabel={t('action.confirm')} onConfirm={confirmMarkNoShow} onCancel={() => setPendingNoShow(null)} />
    </div>
  )
}
