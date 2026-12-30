'use client'

// The real content of the route detail/booking experience, extracted
// from route/[routeId]/page.tsx so the exact same logic can render
// either as that standalone page (kept alive — dozens of server-side
// notifications across this app deep-link to it directly) or inside a
// popup opened from a card tap or the floating button, which is now
// the primary in-app flow. Real ask, 2026-11-06: "why not we use a
// popup module for this procedure... book, cancel, reschedule... this
// will be saved in the floating button rather than a page."
//
// Cancel reuses cancel_ride_booking (436) exactly as-is — it already
// supported a rider cancelling their own booking (with its existing
// late-cancellation cutoff), it just never had a rider-facing button
// anywhere. Reschedule is genuinely new (confirmed nothing like it
// existed for any booking type) — scoped to fixed-fare bookings only,
// since a flex-split fare depends on who else books that specific
// date and isn't safe to silently recompute here.

import { useCallback, useEffect, useRef, useState } from 'react'
import dynamic from 'next/dynamic'
import { createClient } from '@/lib/supabase/client'
import { Minus, Plus, MapPin, Bus, Users, CalendarClock } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { formatUrduDateShort, formatUrduTime12, formatTime12 } from '@/lib/urduFormat'
import { FarePolicyCard } from '@/components/mobility/FarePolicyCard'
import { DonationReceiptUpload } from '@/components/public/DonationReceiptUpload'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { RouteGroupPanel } from '@/components/mobility/RouteGroupPanel'
import { RideTicketSheet, type RideTicketInfo } from '@/components/mobility/RideTicketSheet'
import { SeatPickerField } from '@/components/mobility/SeatPickerField'
import { vehicleDisplayName } from '@/lib/vehicleDisplayName'
import { estimateArrivalTime, estimateReturnArrivalTime, haversineKm, type EtaEstimate } from '@/lib/roadRoute'
import { useLiveLocation, getCurrentPositionOnce } from '@/hooks/useLiveLocation'
import type { LeafletMapHandle, MapPin as LeafletMapPin } from '@/components/shared/LeafletMap'
import { today as pktToday } from '@/lib/dateRangePresets'
import { TripStatusPill } from '@/components/ui/TripStatusPill'
import { statusFor } from '@/lib/status'
import type { StatusCode } from '@/lib/status'
import { ActionConfirmSheet } from '@/components/transport/ActionConfirmSheet'
import { SegmentedControl } from '@/components/ui/SegmentedControl'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

interface Route {
  id: string; vehicle_id: string; origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  classification: string; fare_mode: string; total_fare_pkr: number | null; fare_per_seat_pkr: number; departure_time: string | null; return_departure_time: string | null; days_of_week: number[]
  origin_lat: number | null; origin_lng: number | null; destination_lat: number | null; destination_lng: number | null
  route_path: { lat: number; lng: number }[] | null; route_duration_min: number | null
  is_monthly_fixed: boolean; monthly_reference_fee_pkr: number | null
  is_two_way: boolean; return_wait_minutes: number | null
  seat_override: number | null
  service_class: string | null
  // F7, Dec 27 fix order: boarding rules shown on the ticket. Null
  // luggage_allowance/reporting_minutes just hides that row.
  luggage_allowance: string | null
  reporting_minutes: number | null
  cnic_required: boolean
}
interface Vehicle {
  id: string; owner_name: string; vehicle_type: string; total_seats: number; commission_mode: string; category_id: string | null; is_sleeper?: boolean; vehicle_number: string | null; ladies_seat_numbers?: number[] | null
  has_ac?: boolean; has_wifi?: boolean; has_charging?: boolean; has_toilet?: boolean; category_name_ur?: string | null
  logo_url?: string | null; fleet_logo_url?: string | null; photo_urls?: string[] | null
}
interface Stop { id: string; label: string; label_ur: string | null; lat: number; lng: number; stop_order: number }
interface MonthlySubscription { id: string; status: string; monthly_fee_pkr: number; queue_position: number | null; scheduled_cancellation_at: string | null }
interface MonthlyDetail { is_monthly_fixed: boolean; monthly_reference_fee_pkr: number | null; seats_total: number; active_count: number; my_subscription: MonthlySubscription | null; my_leave_days: string[] }
interface DepositPreview { monthly_fee_pkr: number; deposit_pkr: number; days_remaining: number; days_total: number }
interface AttendanceRow { run_date: string; present: boolean; marked_at: string }
interface MyBooking { id: string; travel_date: string; seats: number; total_amount_pkr: number; status: string; board_stop_id: string | null; alight_stop_id: string | null; seat_accepted_at: string | null; boarded_at: string | null; ticket_no: string | null; direction: string; announced_proof_url: string | null; created_at: string; seatNumbers: number[] | null }

// Approximate only — interpolated proportionally along the driver's
// own chosen road path using its real OSRM duration, not a live ETA.
// Always labeled "approx." in the UI for exactly that reason.
function computeStopEtas(path: { lat: number; lng: number }[], durationMin: number | null, departureTime: string | null, stops: Stop[]): Record<string, EtaEstimate> {
  const result: Record<string, EtaEstimate> = {}
  for (const s of stops) {
    const t = estimateArrivalTime(path, durationMin, departureTime, { lat: s.lat, lng: s.lng })
    if (t) result[s.id] = t
  }
  return result
}
function computeReturnStopEtas(path: { lat: number; lng: number }[], durationMin: number | null, returnDepartureTime: string | null, stops: Stop[]): Record<string, EtaEstimate> {
  const result: Record<string, EtaEstimate> = {}
  for (const s of stops) {
    const t = estimateReturnArrivalTime(path, durationMin, returnDepartureTime, { lat: s.lat, lng: s.lng })
    if (t) result[s.id] = t
  }
  return result
}
// 2.3, Dec 24 review: a stop whose estimate crosses midnight needs to
// say so — "arrives next day".
// Dec 29 second retest item 7: this stayed "(+1d)" in Urdu mode
// regardless -- the "dates stay English" rule is about calendar dates
// (e.g. "Dec 29"), not a relative day-offset count; buses/page.tsx's
// own equivalent (dayOffset, line ~373) already treats it as ordinary
// translatable text ("+1 دن"), so this now matches that precedent.
function fmtEta(eta: EtaEstimate, isUrdu: boolean): string {
  return fmtHHMM(eta.hhmm, isUrdu) + (eta.dayOffset > 0 ? (isUrdu ? ` +${eta.dayOffset} دن` : ` (+${eta.dayOffset}d)`) : '')
}

const DAY_KEYS = ['af.daySun', 'af.dayMon', 'af.dayTue', 'af.dayWed', 'af.dayThu', 'af.dayFri', 'af.daySat']

function fmt(n: number) {
  return Number(n).toLocaleString(undefined, { maximumFractionDigits: 0 })
}
function todayStr() {
  return pktToday()
}
// P27, 2026-12-24: a raw "14:00:00" (departure_time's own DB format, or
// an estimateArrivalTime "HH:MM") with a clock emoji in front of it,
// regardless of locale -- "دوپہر 2:00" / "2:00 PM" via the same
// isUrdu-branched helpers every other time display in this app uses.
// Dates stay in English everywhere (standing rule) -- only the time
// part is touched here.
function fmtHHMM(hhmm: string, isUrdu: boolean): string {
  return isUrdu ? formatUrduTime12(hhmm) : formatTime12(new Date(`2000-01-01T${hhmm}`))
}

// F8, Dec 27 fix order: the origin/destination header was plain text
// with no way to reach either terminal's own page -- best-effort city
// match against the fleet's own counters (same imprecise match
// RideTicketSheet/matchTerminal already use elsewhere; a route's
// stops aren't necessarily one-to-one with a counter by id).
function terminalLink(counters: { id: string; city: string }[], city: string, label: string) {
  const counter = counters.find((c) => c.city === city)
  return counter ? (
    <a href={`/transport/terminal/${counter.id}`} target="_blank" rel="noopener noreferrer" className="underline decoration-dotted">{label}</a>
  ) : label
}

// D3.3, Part E Stage E1: a 16:9 swipe strip with dots, sourced from
// the bus's own uploaded photos (vehicles.photo_urls, 1206) --
// deliberately separate from the fleet/vehicle logo banner above it,
// which is a brand mark, not a photo of this specific bus. No photos
// means no strip, not a placeholder image.
function TripPhotoStrip({ photos }: { photos: string[] }) {
  const [active, setActive] = useState(0)
  const scrollerRef = useRef<HTMLDivElement>(null)
  return (
    <div className="mt-2">
      <div
        ref={scrollerRef}
        onScroll={(e) => {
          const el = e.currentTarget
          setActive(Math.round(el.scrollLeft / Math.max(1, el.clientWidth)))
        }}
        className="flex overflow-x-auto snap-x snap-mandatory hide-scrollbar rounded-lg"
      >
        {photos.map((url, i) => (
          // eslint-disable-next-line @next/next/no-img-element
          <img key={url + i} src={url} alt="" className="w-full shrink-0 snap-center aspect-video object-cover" />
        ))}
      </div>
      {photos.length > 1 && (
        <div className="flex items-center justify-center gap-1.5 mt-1.5">
          {photos.map((_, i) => (
            <span key={i} className={`w-1.5 h-1.5 rounded-full ${i === active ? 'bg-dp-secondary' : 'bg-dp-outline-variant'}`} />
          ))}
        </div>
      )}
    </div>
  )
}

// D3.4-D3.6: "1 · نشستیں  2 · مسافر  3 · ادائیگی" progress header, shared
// by all three single-trip booking steps. A completed step is tappable
// (goes back); the current and upcoming steps aren't, same as the
// design order's other step flows elsewhere in the app.
function BookingStepHeader({ step, onBack, t }: { step: 'seats' | 'passengers' | 'payment'; onBack: () => void; t: (k: string) => string }) {
  const order: Array<'seats' | 'passengers' | 'payment'> = ['seats', 'passengers', 'payment']
  const idx = order.indexOf(step)
  const labels = [t('mv.stepSeats'), t('mv.stepPassengers'), t('mv.stepPayment')]
  return (
    <div className="flex items-center gap-2 mb-3">
      {idx > 0 && (
        <button onClick={onBack} className="font-sans text-[12.5px] font-bold text-dp-secondary cursor-pointer shrink-0">{t('action.back')}</button>
      )}
      <div className="flex items-center gap-1.5 flex-wrap">
        {labels.map((label, i) => (
          <span key={label} className={`font-sans text-[11.5px] font-bold flex items-center gap-1.5 ${i === idx ? 'text-dp-secondary' : 'text-dp-on-surface-variant'}`}>
            {i > 0 && <span className="opacity-50">·</span>}
            {i + 1} · {label}
          </span>
        ))}
      </div>
    </div>
  )
}

export function RouteDetailPanel({ routeId, initialDate, initialSeats, onBooked, compact, tripGroupId }: { routeId: string; initialDate?: string; initialSeats?: number; onBooked?: () => void; compact?: boolean; tripGroupId?: string | null }) {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [route, setRoute] = useState<Route | null>(null)
  const [vehicle, setVehicle] = useState<Vehicle | null>(null)
  // L10, Dec 27 fix order: this used to show the owner's own personal
  // name on the header ("QA Driver Bus Two") -- a rider wants the
  // company/service name and the actual bus number, not who owns it.
  const [companyName, setCompanyName] = useState<{ name: string | null; name_ur: string | null } | null>(null)
  // F8, Dec 27 fix order: vehicle_payment_info's counters[] (now
  // carrying an id, 1278) is already fetched for the company-name
  // strip above -- reused here to link the origin/destination header
  // to each terminal's own page, matched by city same as
  // RideTicketSheet's own counter lookup.
  const [terminalCounters, setTerminalCounters] = useState<{ id: string; city: string }[]>([])
  // H6, overnight order Dec 28: the deposit-apply and mid-route-catch
  // payment dropdowns below always offered bank/Easypaisa/JazzCash
  // regardless of whether the fleet had actually configured that
  // channel -- same gap RideTicketSheet had. Real channels, from the
  // same vehicle_payment_info call this panel already makes.
  const [payChannels, setPayChannels] = useState<{ bank_account_number: string | null; easypaisa_number: string | null; jazzcash_number: string | null }>({ bank_account_number: null, easypaisa_number: null, jazzcash_number: null })
  const [loading, setLoading] = useState(true)
  const [travelDate, setTravelDate] = useState(initialDate ?? '')
  const [available, setAvailable] = useState<number | null>(null)
  const [checkingAvailability, setCheckingAvailability] = useState(false)
  const [seats, setSeats] = useState(initialSeats ?? 1)
  // D3.4-D3.6, Part E Stage E1: the booking form was one long page
  // (seats, passengers, payment all inline) -- the design order's own
  // single most-repeated rider complaint. Split into three real steps,
  // for the plain scheduled-seat booking flow only; the monthly-
  // subscription apply flow and the mid-route catch flow just below it
  // in this same file keep their own existing, already-shipped UI
  // untouched -- different rules, different risk, out of scope here.
  const [bookingStep, setBookingStep] = useState<'seats' | 'passengers' | 'payment'>('seats')
  const [ladiesSeatWarnOpen, setLadiesSeatWarnOpen] = useState(false)
  const [forSomeoneElse, setForSomeoneElse] = useState(false)
  // R-5: "اپنے لیے" is the default and prefills from the signed-in
  // rider's own profile; toggling to "کسی اور کے لیے" clears the
  // fields for a fresh entry. Blank still means "use my account's own
  // details" server-side (place_ride_booking's existing fallback) --
  // this only changes what's shown, not the booking rule itself.
  useEffect(() => {
    if (!forSomeoneElse && user) { setPassengerName(user.full_name ?? ''); setPassengerMobile(user.mobile ?? '') }
  }, [forSomeoneElse, user])
  // Changing the route or date mid-flow (e.g. reopening this panel for
  // a different search) should land back on step 1, not strand the
  // rider on step 2/3 with stale seat picks for a different trip.
  useEffect(() => { setBookingStep('seats') }, [route?.id, travelDate])
  // Real gap found live, 2026-12-22: no way to put a different rider's
  // name/number on a self-service seat booking -- the ticket, stop
  // desk and roster all just showed the booking account's own name
  // (pu.full_name/pu.mobile), even when booking for a spouse/parent.
  // Optional override, blank by default (falls back to the account's
  // own details server-side when empty, via place_ride_booking's
  // nullif(trim(...), '') and route_departure_chalan's COALESCE).
  const [passengerName, setPassengerName] = useState('')
  const [passengerMobile, setPassengerMobile] = useState('')
  // 4.6, Dec 24 review: a real preference the rider states up front,
  // not tied to the physical seat-number grid above (which not every
  // route even has) -- stored on the booking and shown to the fleet
  // on their bookings list so whoever seats the rider knows what to
  // aim for. No preference (blank) is a fully valid choice.
  const [seatType, setSeatType] = useState('')
  // 845/846: seat-number picking is van-kind-only (van/bus/coaster/
  // hiace, per 833's vehicle_kind grouping) — every other kind keeps
  // the plain seat-count stepper, no change for them at all.
  const [vehicleKind, setVehicleKind] = useState<string | null>(null)
  const [takenSeats, setTakenSeats] = useState<number[]>([])
  const [selectedSeats, setSelectedSeats] = useState<number[]>([])
  const [takenSeatGenders, setTakenSeatGenders] = useState<Record<number, string>>({})
  const [selectedSeatGenders, setSelectedSeatGenders] = useState<Record<number, string>>({})
  const isSeatNumbered = vehicleKind === 'van'
  const [submitting, setSubmitting] = useState(false)
  const [ticketView, setTicketView] = useState<RideTicketInfo | null>(null)
  const [bookable, setBookable] = useState(true)
  // Dec 29 retest, item 2.1: shown/disabled before a tap, not just a
  // nicer error after one -- same check enforce_fleet_company_profile_
  // before_booking already runs server-side on the insert (1351/1355).
  const [companyProfileBlocked, setCompanyProfileBlocked] = useState(false)
  const [stops, setStops] = useState<Stop[]>([])
  const [showGroup, setShowGroup] = useState(false)
  const [monthlyDetail, setMonthlyDetail] = useState<MonthlyDetail | null>(null)
  const [selectedBoardStopId, setSelectedBoardStopId] = useState<string | null>(null)
  const [applying, setApplying] = useState(false)
  const [leavingSeat, setLeavingSeat] = useState(false)
  const [leaveDate, setLeaveDate] = useState('')
  const [markingLeave, setMarkingLeave] = useState(false)
  const [myAttendance, setMyAttendance] = useState<AttendanceRow[]>([])
  const [decliningAttendance, setDecliningAttendance] = useState(false)
  const [takenSeatsMonthly, setTakenSeatsMonthly] = useState<number[]>([])
  const [selectedMonthlySeat, setSelectedMonthlySeat] = useState<number | null>(null)
  const [myBookings, setMyBookings] = useState<MyBooking[]>([])
  const [actionId, setActionId] = useState<string | null>(null)
  // B7, Dec 27 fix order: same in-app replacement for window.confirm +
  // window.prompt as RideTicketSheet's own cancelMySeat -- a raw
  // browser dialog can silently no-op inside the Capacitor WebView.
  const [confirmCancelId, setConfirmCancelId] = useState<string | null>(null)
  const [cancelReasonInput, setCancelReasonInput] = useState('')
  const [reschedulingId, setReschedulingId] = useState<string | null>(null)
  const mapRef = useRef<LeafletMapHandle>(null)
  const [rescheduleDate, setRescheduleDate] = useState('')
  const [rescheduleBoardStopId, setRescheduleBoardStopId] = useState<string | null>(null)
  const [rescheduleAlightStopId, setRescheduleAlightStopId] = useState<string | null>(null)
  // Real ask, 2026-11-07: a villager boarding mid-route shouldn't pay
  // the full origin→destination fare — pick where you get on and off,
  // same distance-proportional math monthly seats already use
  // (route_fraction_remaining), now extended to ordinary per-day
  // bookings (fixed-fare routes only — see migration 822).
  const [boardStopId, setBoardStopId] = useState<string | null>(null)
  const [alightStopId, setAlightStopId] = useState<string | null>(null)
  const [segmentFraction, setSegmentFraction] = useState(1)
  // stop_pair routes (job 2, migration 1153) price per stop-to-stop
  // pair, set by the owner — not a distance fraction of the whole
  // route — so the real price comes from route_fare_quote instead of
  // segmentFraction below. Display-only here either way: the actual
  // charge locks in server-side at place_ride_booking.
  const [stopPairQuote, setStopPairQuote] = useState<{ fare_per_seat_pkr: number; discount_pct: number; total_pkr: number } | null>(null)
  const [depositPreview, setDepositPreview] = useState<DepositPreview | null>(null)
  const [applyProofPath, setApplyProofPath] = useState('')
  const [applyMethod, setApplyMethod] = useState('cash')
  const [leaveDateEnd, setLeaveDateEnd] = useState('')
  // Real ask, 2026-11-07: "how far is that stop from where he is now" —
  // a rider's own upcoming booking card gets a one-tap distance check
  // to its board stop, using the phone's own position. Lazy (tap to
  // check), not an auto geolocation prompt on every open.
  const [distanceByBooking, setDistanceByBooking] = useState<Record<string, string>>({})
  // 850: "catch a departed ride" — a rider whose live GPS is still
  // ahead of the vehicle on its own road can book after it's already
  // left, instead of simply missing it.
  const [runStatus, setRunStatus] = useState<{ has_active_run: boolean; started_at: string | null; minutes_since_departure: number | null; seats_available: number | null; departure_time_passed: boolean; already_passed: boolean | null } | null>(null)
  const [catchChecking, setCatchChecking] = useState(false)
  const [catchFeasibility, setCatchFeasibility] = useState<{ eligible: boolean; reason: string | null; distance_km?: number } | null>(null)
  const [catchPoint, setCatchPoint] = useState<{ lat: number; lng: number } | null>(null)
  const [catchAlightStopId, setCatchAlightStopId] = useState<string | null>(null)
  const [catchSeats, setCatchSeats] = useState(1)
  const [catchMethod, setCatchMethod] = useState('cash')
  const [catchProofPath, setCatchProofPath] = useState('')
  const [catchSelectedSeats, setCatchSelectedSeats] = useState<number[]>([])
  const [catchSubmitting, setCatchSubmitting] = useState(false)
  const [catchBookingId, setCatchBookingId] = useState<string | null>(null)

  // 938: the symmetric ask to "catch" — a rider already on board can
  // request to get off at a free GPS point on the actual road ahead,
  // not just their originally booked stop, instead of waiting until a
  // formal stop. request_mid_route_alight re-validates feasibility
  // server-side; this one-shot check just gives the rider feedback
  // before they commit.
  const [alightCheckingId, setAlightCheckingId] = useState<string | null>(null)
  const [alightFeasibility, setAlightFeasibility] = useState<{ eligible: boolean; reason: string | null } | null>(null)
  const [alightRequestedIds, setAlightRequestedIds] = useState<Set<string>>(new Set())

  const checkDistanceToStop = (bookingId: string, lat: number, lng: number) => {
    if (!navigator.geolocation) return
    setDistanceByBooking((d) => ({ ...d, [bookingId]: t('action.loading') }))
    navigator.geolocation.getCurrentPosition(
      (pos) => {
        const km = haversineKm({ lat: pos.coords.latitude, lng: pos.coords.longitude }, { lat, lng })
        setDistanceByBooking((d) => ({ ...d, [bookingId]: `${km.toFixed(1)} km` }))
      },
      () => setDistanceByBooking((d) => ({ ...d, [bookingId]: t('mv.locationUnavailableHint') })),
      { enableHighAccuracy: true, timeout: 10000 },
    )
  }

  const loadMyBookings = async () => {
    if (!user) return
    // Real bug reported live: a seat the driver had already boarded AND
    // dropped off (end_route_run) kept showing here as an active,
    // reschedule/cancel-able "upcoming seat" forever — status never
    // moves off 'announced'/'confirmed' for a route booking (that
    // dimension only tracks payment, not the physical trip), so
    // dropped_off_at is the real "this trip is over" signal.
    const { data } = await supabase.from('ride_bookings').select('id, travel_date, seats, total_amount_pkr, status, board_stop_id, alight_stop_id, seat_accepted_at, boarded_at, ticket_no, direction, announced_proof_url, created_at')
      .eq('route_id', routeId).eq('portal_user_id', user.id).in('status', ['announced', 'confirmed', 'reserved_unpaid']).is('dropped_off_at', null).gte('travel_date', todayStr()).order('travel_date')
    const bookings = (data ?? []) as Omit<MyBooking, 'seatNumbers'>[]
    // B4, Dec 27 deep retest: re-opening a past ticket from this list
    // used to show no seat numbers at all (unlike the popup right after
    // booking, which still had them in local state) -- fetch the real
    // assigned seats the same way a numbered bus assigns them.
    const ids = bookings.map((b) => b.id)
    const seatRows = ids.length
      ? (await supabase.from('ride_booking_seat_numbers').select('ride_booking_id, seat_number').in('ride_booking_id', ids)).data as { ride_booking_id: string; seat_number: number }[] | null
      : []
    const seatsByBooking = new Map<string, number[]>()
    for (const row of seatRows ?? []) {
      const arr = seatsByBooking.get(row.ride_booking_id) ?? []
      arr.push(row.seat_number)
      seatsByBooking.set(row.ride_booking_id, arr)
    }
    setMyBookings(bookings.map((b) => ({ ...b, seatNumbers: seatsByBooking.get(b.id) ?? null })))
  }

  useEffect(() => {
    supabase.from('vehicle_routes').select('*').eq('id', routeId).single().then(async ({ data: r }) => {
      setRoute(r)
      if (r) {
        const [{ data: v }, { data: bk }, { data: st }, { data: pay }, { data: identity }] = await Promise.all([
          // B6, Dec 27 deep retest: is_sleeper was never selected here,
          // so SeatPickerField's isSleeper prop was always undefined --
          // the already-built berth layout (seatGrid.ts's sleeper_2x1)
          // never actually rendered for any sleeper bus.
          // A1, Dec 29 fix order: this used to be a raw
          // supabase.from('vehicles').select(...) -- `authenticated`
          // never had GRANT SELECT on vehicles at all (1332's own
          // header comment found the same gap), so this 403'd on
          // every load, vehicle stayed null, and SeatPickerField never
          // got anything to size itself against. Same curated,
          // non-financial-field RPC convention as vehicle_kind_for_booking.
          supabase.rpc('vehicle_booking_profile', { p_vehicle_id: r.vehicle_id }).single(),
          supabase.rpc('vehicle_bookable', { p_vehicle_id: r.vehicle_id }),
          supabase.from('route_stops').select('id, label, label_ur, lat, lng, stop_order').eq('route_id', r.id).order('stop_order'),
          // Round 5 retest, item H: vehicle_payment_info (1278) gates on
          // can_manage_vehicle/is_admin_of_tenant/has_active_vehicle_
          // booking -- right for the bank/Easypaisa/JazzCash numbers it
          // also carries, wrong for a browsing rider who hasn't booked
          // yet, who got NULL back and fell through to
          // vehicle.owner_name (the driver's own name) for the header.
          // Still the source for payChannels below, used only once a
          // booking is real (the payment step).
          supabase.rpc('vehicle_payment_info', { p_vehicle_id: r.vehicle_id }),
          // mig 1377: the same company name + counters, with no booking
          // gate, for this panel's own pre-booking header/terminal links.
          supabase.rpc('vehicle_public_identity', { p_vehicle_id: r.vehicle_id }),
        ])
        setVehicle(v as Vehicle | null)
        setBookable(bk !== false)
        supabase.rpc('route_sale_blocked_by_company_profile', { p_route_id: r.id }).then(({ data }) => setCompanyProfileBlocked(!!data))
        setStops(st ?? [])
        const payInfo = pay as { bank_account_number: string | null; easypaisa_number: string | null; jazzcash_number: string | null } | null
        const idInfo = identity as { service_name: string | null; service_name_ur: string | null; counters?: { id: string; city: string }[] } | null
        setCompanyName(idInfo?.service_name || idInfo?.service_name_ur ? { name: idInfo?.service_name ?? null, name_ur: idInfo?.service_name_ur ?? null } : null)
        setTerminalCounters(idInfo?.counters ?? [])
        setPayChannels({ bank_account_number: payInfo?.bank_account_number ?? null, easypaisa_number: payInfo?.easypaisa_number ?? null, jazzcash_number: payInfo?.jazzcash_number ?? null })
        // Retest fix order, item 1.1 (launch blocker): the direct
        // vehicle_categories select this used to do is tenant-RLS
        // scoped and silently returns nothing for an anonymous rider
        // whose browser never carries the x-tenant-id header proxy.ts
        // sets server-side -- isSeatNumbered then stayed false while
        // place_ride_booking (SECURITY DEFINER, no RLS) still demanded
        // seat numbers, so Book always failed. vehicle_kind_for_booking
        // reads the exact same vehicle_categories join the booking RPC
        // itself uses, with no RLS gate, so it resolves for everyone.
        if ((v as Vehicle | null)?.id) {
          supabase.rpc('vehicle_kind_for_booking', { p_vehicle_id: (v as Vehicle).id })
            .then(({ data: kind }) => setVehicleKind((kind as string | null) ?? null))
        }
        if (r.is_monthly_fixed) {
          const { data: md } = await supabase.rpc('route_monthly_detail', { p_route_id: r.id })
          setMonthlyDetail(md as MonthlyDetail | null)
          const { data: att } = await supabase.rpc('my_route_attendance', { p_route_id: r.id })
          setMyAttendance((att ?? []) as AttendanceRow[])
        }
      }
      setLoading(false)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId])

  useEffect(() => {
    loadMyBookings()
    // 2.1, Dec 24 review: a rider who booked and left this sheet open
    // (e.g. waiting on bank-transfer approval from the owner, or a
    // driver's cash confirmation) never saw seat_accepted_at flip here
    // until they closed and reopened it -- My Bookings (a fresh fetch
    // each time it's opened) showed the real, current status in the
    // meantime, so the two disagreed on the exact same booking.
    const iv = setInterval(loadMyBookings, 20000)
    return () => clearInterval(iv)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user, routeId])

  // 850/868: polled while the panel is open so "departed Xm ago" and the
  // seat count stay live without the rider having to reopen the page.
  // The chosen board stop (or the route's own origin, for a full-route
  // booking) is sent along so already_passed reflects THIS rider's
  // actual boarding point, not a blanket "run started" flag — a rider
  // wanting to board hours further down a long route must never be
  // blocked just because the driver has moved at all.
  useEffect(() => {
    if (!route) return
    const boardStop = boardStopId ? stops.find((s) => s.id === boardStopId) : null
    const load = () => supabase.rpc('route_today_run_status', { p_route_id: route.id, p_lat: boardStop?.lat ?? null, p_lng: boardStop?.lng ?? null }).then(({ data }) => setRunStatus(data as typeof runStatus))
    load()
    const interval = setInterval(load, 20000)
    return () => clearInterval(interval)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [route?.id, boardStopId, stops])

  const wrongDay = route && travelDate ? !route.days_of_week.includes(new Date(travelDate + 'T00:00:00').getDay()) : false

  useEffect(() => {
    if (!travelDate || !route || wrongDay) { setAvailable(null); return }
    setCheckingAvailability(true)
    supabase.rpc('route_seats_available', { p_route_id: route.id, p_travel_date: travelDate }).then(({ data }) => {
      setAvailable(data as number)
      setSeats((s) => Math.min(s, Math.max(1, data as number)))
      setCheckingAvailability(false)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [travelDate, route?.id, wrongDay])

  // 845: which seat numbers are already held for this date, so the
  // picker greys them out before the rider even tries to tap one.
  useEffect(() => {
    setSelectedSeats([]); setSelectedSeatGenders({})
    if (!isSeatNumbered || !travelDate || !route || wrongDay) { setTakenSeats([]); setTakenSeatGenders({}); return }
    supabase.rpc('route_seat_status', { p_route_id: route.id, p_travel_date: travelDate, p_direction: 'outbound' }).then(({ data }) => {
      setTakenSeats((data as number[]) ?? [])
    })
    supabase.rpc('route_seat_genders', { p_route_id: route.id, p_travel_date: travelDate, p_direction: 'outbound' }).then(({ data }) => {
      setTakenSeatGenders((data as Record<number, string>) ?? {})
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [travelDate, route?.id, wrongDay, isSeatNumbered])


  // Monthly seats are a persistent hold (845), not per-date — one fetch
  // covers every future day this route runs.
  useEffect(() => {
    if (!isSeatNumbered || !route?.is_monthly_fixed) { setTakenSeatsMonthly([]); return }
    supabase.rpc('route_seat_status', { p_route_id: route.id, p_travel_date: todayStr(), p_direction: 'outbound' }).then(({ data }) => {
      setTakenSeatsMonthly((data as number[]) ?? [])
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [route?.id, route?.is_monthly_fixed, isSeatNumbered])

  useEffect(() => {
    // 2.2, 2026-12-24: terminal_zone needs this same real quote --
    // see usesFareQuote's own comment further down for why.
    if (!route || (route.fare_mode !== 'stop_pair' && route.fare_mode !== 'terminal_zone') || !boardStopId || !alightStopId || !seats) { setStopPairQuote(null); return }
    supabase.rpc('route_fare_quote', {
      p_route_id: route.id, p_board_stop_id: boardStopId, p_alight_stop_id: alightStopId, p_seats: seats, p_is_round_trip: !!tripGroupId,
    }).then(({ data }) => setStopPairQuote(data as { fare_per_seat_pkr: number; discount_pct: number; total_pkr: number } | null))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [route?.id, route?.fare_mode, boardStopId, alightStopId, seats, tripGroupId])

  useEffect(() => {
    if (!route || route.fare_mode === 'flex' || route.fare_mode === 'stop_pair' || route.fare_mode === 'terminal_zone' || !boardStopId || !alightStopId) { setSegmentFraction(1); return }
    const boardStop = stops.find((s) => s.id === boardStopId)
    const alightStop = stops.find((s) => s.id === alightStopId)
    if (!boardStop || !alightStop) { setSegmentFraction(1); return }
    Promise.all([
      supabase.rpc('route_fraction_remaining', { p_route_id: route.id, p_lat: boardStop.lat, p_lng: boardStop.lng }),
      supabase.rpc('route_fraction_remaining', { p_route_id: route.id, p_lat: alightStop.lat, p_lng: alightStop.lng }),
    ]).then(([a, b]) => {
      // Real bug found live, 2026-11-22: "select start point Peshawar,
      // end point Peshawar — ticket calculates as full fare." An
      // invalid pair (same stop twice, or alight not actually further
      // along) silently fell back to segmentFraction=1 here — which
      // reads as "book the whole route," not as the error it actually
      // is. Surfaced as the real 0-or-negative value instead, so the
      // UI above can show mv.invalidStopPairError and disable Book.
      const f = (a.data as number) - (b.data as number)
      setSegmentFraction(f)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [route?.id, boardStopId, alightStopId, stops])

  useEffect(() => {
    if (!route?.is_monthly_fixed || monthlyDetail?.my_subscription || !selectedBoardStopId) { setDepositPreview(null); return }
    supabase.rpc('preview_monthly_deposit', { p_route_id: route.id, p_board_stop_id: selectedBoardStopId }).then(({ data }) => {
      setDepositPreview(data as DepositPreview | null)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [route?.id, route?.is_monthly_fixed, selectedBoardStopId, monthlyDetail?.my_subscription])

  // 2026-11-22: real feedback — "what is this jana and ana jana used
  // for? at the bottom there is another button of book ana jana, its
  // really confusing by the design." The combined round-trip toggle
  // built earlier conflated two different things: booking THIS one
  // operator's own trip, and comparing/booking a round trip across the
  // dozens of different bus services dhab-pari now actually has. That
  // comparison now lives one level up, on the search page
  // (/portal/marketplace/buses) — search going, book it, then search
  // the reverse direction separately and book whichever operator (same
  // or different) is cheapest for the return, as two genuinely
  // independent tickets. This page goes back to being what one single
  // operator's route page should be: one direction, one simple ticket.
  // book_standalone_return_seat itself is untouched and still used
  // elsewhere (the "Go Home" page's find-a-ride-back feature, and
  // fleet-side bookings) — only this page's own UI for it is gone.

  const isFlex = route?.fare_mode === 'flex'
  // 2.2, 2026-12-24: this used to be "stop_pair only" -- terminal_zone
  // routes' real fare comes from route_zone_fare_by_city too, not the
  // raw fare_per_seat_pkr column (that's just a stale leftover for
  // these two modes), so this panel was showing a wrong "base fare"
  // for every terminal_zone route until a board/alight pair was picked.
  const usesFareQuote = route?.fare_mode === 'stop_pair' || route?.fare_mode === 'terminal_zone'
  // Live estimate only — the actual charge locks in server-side
  // (place_ride_booking, migration 437) at whatever the split is the
  // moment this booking is placed. seatsBookedSoFar comes from
  // route_seats_available (already fetched, already public) rather
  // than a second query.
  const effectiveSeats = route?.seat_override ?? vehicle?.total_seats ?? 0
  const seatsBookedSoFar = isFlex && effectiveSeats && available !== null ? effectiveSeats - available : 0
  const estimatedPerSeatNow = isFlex && route?.total_fare_pkr ? route.total_fare_pkr / Math.max(1, seatsBookedSoFar + seats) : 0
  const minPerSeatIfFull = isFlex && route?.total_fare_pkr && effectiveSeats ? route.total_fare_pkr / effectiveSeats : 0
  const total = !route ? 0 : usesFareQuote ? (stopPairQuote?.total_pkr ?? 0) : isFlex ? Math.round(seats * estimatedPerSeatNow) : Math.round(seats * route.fare_per_seat_pkr * segmentFraction)
  const isPerOrder = vehicle?.commission_mode === 'per_order'
  // D3.4: same conditions the final Book button already validated --
  // reused here as the step 1 "Continue" gate so a rider can never
  // reach step 2/3 with an incomplete or invalid pick, matching the
  // one validation rule 2026-12-28's review already asked to keep.
  const stepOneBlocked = companyProfileBlocked || total <= 0 || (isSeatNumbered && selectedSeats.length !== seats)
    || (!usesFareQuote && !!alightStopId && segmentFraction <= 0) || (usesFareQuote && !!alightStopId && !stopPairQuote)
    || (travelDate === todayStr() && !!runStatus?.has_active_run && !!runStatus?.already_passed)
  // R-5: "picking a seat marked ladies-only as a male passenger later
  // shows a warning sheet in step 2" -- warn, don't block, same as the
  // inline note SeatPicker.tsx already shows while picking; this is
  // the extra, deliberate confirm step the design order asks for
  // before leaving the seat step at all.
  const maleOnLadiesSeatNumbers = isSeatNumbered ? selectedSeats.filter((sn) => vehicle?.ladies_seat_numbers?.includes(sn) && selectedSeatGenders[sn] === 'male') : []
  const goToPassengersStep = () => {
    if (stepOneBlocked) return
    if (maleOnLadiesSeatNumbers.length > 0) { setLadiesSeatWarnOpen(true); return }
    setBookingStep('passengers')
  }

  const submit = async () => {
    if (!route) return
    if (!travelDate) { toast.error(t('mp.pickDateFirst')); return }
    if ((boardStopId && !alightStopId) || (!boardStopId && alightStopId)) { toast.error(t('mv.pickBothStopsError')); return }
    if (isSeatNumbered && selectedSeats.length !== seats) { toast.error(t('mv.pickASeatError')); return }
    setSubmitting(true)
    // Real fix, 2026-11-12: "first let the rider book the bus... then a
    // message will appear that you have booked the seat but it will
    // remain unconfirmed... if you want to confirm this seat then go
    // ahead and pay the amount" — the clear unconfirmed-seat message
    // already existed on the waiting sheet below, but the form here
    // still forced the rider to upload a payment screenshot BEFORE the
    // booking could even be placed, defeating the whole point: by the
    // time they saw "pay to confirm," they'd already paid — too late to
    // back out if the bus had already departed. Booking and paying are
    // now two separate, deliberate steps; paying happens afterward, from
    // the same waiting sheet, once the rider has actually decided to.
    // Fix-list, 2026-12-23, item 6: an ordinary advance ticket is
    // always a pay-at-boarding fare (no platform escrow, regardless of
    // commission_mode) — 'pay_at_boarding' confirms the seat right
    // away instead of sitting as 'announced' waiting on a tap nobody
    // had a real reason to withhold, and lets the driver/terminal mark
    // the fare collected once it's actually in hand.
    const { data: placed, error } = await supabase.rpc('place_ride_booking', {
      p_route_id: route.id, p_travel_date: travelDate, p_seats: seats, p_method: 'pay_at_boarding', p_proof_url: null,
      p_board_stop_id: boardStopId, p_alight_stop_id: alightStopId,
      p_seat_numbers: isSeatNumbered ? selectedSeats : null,
      p_passenger_name: passengerName.trim() || null, p_passenger_mobile: passengerMobile.trim() || null,
      p_trip_group_id: tripGroupId ?? null,
      p_seat_type: seatType || null,
      p_passenger_genders: isSeatNumbered ? selectedSeats.map((sn) => selectedSeatGenders[sn] || null) : null,
    })
    setSubmitting(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    // Real bug reported live, 2026-11-22: "I booked a bus right now,
    // status is unconfirmed, but the popup appeared waiting for the
    // driver approval — the popup should only appear for a bus that's
    // already left the terminal (catching up), the rest should go
    // straight through and get the ticket." That full-screen "waiting
    // for the driver" sheet (RequestWaitingSheet) was built for — and
    // still correctly belongs to — a real one-off dispatch to one
    // driver who has to decide right now (hourly/rental/equipment, and
    // the mid-route catch request just below, which keeps its own
    // inline pending state). An ordinary advance seat on a scheduled
    // route isn't that: it's buying a ticket off a timetable, already
    // capacity-locked server-side, with nothing for a human to decide
    // in real time. It no longer opens that modal — the rider gets
    // their ticket immediately; whether the driver has confirmed the
    // direct payment yet is still shown, non-blocking, right on the
    // "My Bookings" card below (seatPendingDriverNote / seatConfirmed-
    // InGroupNote), exactly as before.
    const boardStop = boardStopId ? stops.find((s) => s.id === boardStopId) : null
    const alightStop = alightStopId ? stops.find((s) => s.id === alightStopId) : null
    const bookedData = placed as { booking_id: string; ticket_no: string; status: string; seat_type: string | null; payment_hold_expires_at: string | null; ladies_seat_warning_seats?: number[] }
    // L6, Dec 27 fix order: this toast used to always say "the driver
    // will confirm once your payment is checked" even though this call
    // always books pay_at_boarding, which place_ride_booking confirms
    // immediately -- the ticket and notification both said "confirmed"
    // while the toast claimed it was still pending. Match the toast to
    // the real outcome.
    toast.success(bookedData.status === 'confirmed' ? t('mp.seatConfirmedToast') : bookedData.status === 'reserved_unpaid' ? t('mp.seatHeldUnpaidToast') : t('mp.bookingPlacedToast'))
    // B6, Dec 27 deep retest (warn, don't block): the RPC still books the
    // seat -- this is the immediate rider-facing warning the relayed
    // instructions asked for, no round trip needed.
    if (bookedData.ladies_seat_warning_seats && bookedData.ladies_seat_warning_seats.length > 0) {
      toast.warning(t('mv.ladiesSeatWarningNote'))
    }
    setTicketView({
      // B4, Dec 27 deep retest: this popup never passed routeId, so the
      // Track button (gated on it in RideTicketSheet) never showed here
      // even though the exact same ticket, reopened later from the
      // floating hub, has one.
      bookingId: bookedData.booking_id, vehicleId: route.vehicle_id, routeId: route.id, ticketNo: bookedData.ticket_no,
      origin: isUrdu && route.origin_ur ? route.origin_ur : route.origin,
      destination: isUrdu && route.destination_ur ? route.destination_ur : route.destination,
      travelDate, departureTime: route.departure_time, seats, seatNumbers: isSeatNumbered ? selectedSeats : null, amountPkr: total,
      boardLabel: boardStop ? (isUrdu && boardStop.label_ur ? boardStop.label_ur : boardStop.label) : null,
      alightLabel: alightStop ? (isUrdu && alightStop.label_ur ? alightStop.label_ur : alightStop.label) : null,
      vehicleNumber: vehicle?.vehicle_number ?? null,
      // 2.1, Dec 24 review: this used to be hardcoded false regardless
      // of the booking's real outcome -- submit() always books
      // pay_at_boarding, which place_ride_booking confirms immediately
      // (seat_accepted_at set server-side), so this sheet showed
      // "awaiting driver confirmation" with a locked QR for a seat
      // "My Bookings" correctly showed as already confirmed, for the
      // exact same booking.
      paymentConfirmed: bookedData.status === 'confirmed', isPerOrder, passengerName: passengerName.trim() || null,
      isReservedUnpaid: bookedData.status === 'reserved_unpaid',
      seatType: bookedData.seat_type, paymentHoldExpiresAt: bookedData.payment_hold_expires_at,
      durationMin: route.route_duration_min,
      luggageAllowance: route.luggage_allowance, reportingMinutes: route.reporting_minutes, cnicRequired: route.cnic_required,
    })
    setBoardStopId(null); setAlightStopId(null); setSelectedSeats([]); setSeats(1); setPassengerName(''); setPassengerMobile(''); setSeatType(''); setBookingStep('seats'); setForSomeoneElse(false)
    loadMyBookings()
    onBooked?.()
  }

  const startCancelMyBooking = (bookingId: string) => {
    setConfirmCancelId(bookingId)
    setCancelReasonInput('')
  }

  const confirmCancelMyBooking = async (bookingId: string) => {
    setActionId(bookingId)
    const { error } = await supabase.rpc('cancel_ride_booking', { p_booking_id: bookingId, p_reason: cancelReasonInput.trim() || t('mp.riderCancelledReason') })
    setActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mp.bookingCancelledToast'))
    setConfirmCancelId(null)
    loadMyBookings()
  }

  const rescheduleBooking = async (bookingId: string, original: MyBooking) => {
    if (!rescheduleDate) return
    // Real bug fixed, 2026-11-07: this only ever sent a new date — a
    // rider wanting to change their stop had nowhere to do that except
    // the "book a new seat" form below, which created a SECOND, separate
    // booking instead of editing this one. Only send stop params when
    // they actually changed, so an ordinary date-only reschedule on an
    // already-confirmed booking still works exactly as before.
    const boardChanged = rescheduleBoardStopId !== original.board_stop_id
    const alightChanged = rescheduleAlightStopId !== original.alight_stop_id
    const clearStops = boardChanged && !rescheduleBoardStopId && !!original.board_stop_id
    setActionId(bookingId)
    const { error } = await supabase.rpc('reschedule_ride_booking', {
      p_booking_id: bookingId, p_new_travel_date: rescheduleDate,
      p_board_stop_id: clearStops ? null : (boardChanged || alightChanged) ? rescheduleBoardStopId : null,
      p_alight_stop_id: clearStops ? null : (boardChanged || alightChanged) ? rescheduleAlightStopId : null,
      p_clear_stops: clearStops,
    })
    setActionId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.bookingRescheduledToast'))
    setReschedulingId(null); setRescheduleDate(''); setRescheduleBoardStopId(null); setRescheduleAlightStopId(null)
    loadMyBookings()
  }

  const reloadMonthlyDetail = async () => {
    if (!route) return
    const { data: md } = await supabase.rpc('route_monthly_detail', { p_route_id: route.id })
    setMonthlyDetail(md as MonthlyDetail | null)
    const { data: att } = await supabase.rpc('my_route_attendance', { p_route_id: route.id })
    setMyAttendance((att ?? []) as AttendanceRow[])
  }

  const declineTodaysAttendance = async () => {
    if (!monthlyDetail?.my_subscription) return
    setDecliningAttendance(true)
    const { error } = await supabase.rpc('decline_todays_attendance', { p_subscription_id: monthlyDetail.my_subscription.id })
    setDecliningAttendance(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.attendanceDeclinedToast'))
    reloadMonthlyDetail()
  }

  const applyForSeat = async () => {
    if (!route || !selectedBoardStopId) { toast.error(t('mv.pickBoardStopLabel')); return }
    if (isSeatNumbered && !selectedMonthlySeat) { toast.error(t('mv.pickASeatError')); return }
    if (!isPerOrder && (depositPreview?.deposit_pkr ?? 0) > 0 && !applyProofPath) { toast.error(t('g.uploadPaymentScreenshot')); return }
    if (!isPerOrder && (
      (applyMethod === 'bank' && !payChannels.bank_account_number)
      || (applyMethod === 'easypaisa' && !payChannels.easypaisa_number)
      || (applyMethod === 'jazzcash' && !payChannels.jazzcash_number)
    )) { toast.error(t('mv.noPaymentInfoYetHint')); return }
    setApplying(true)
    const { error } = await supabase.rpc('apply_for_monthly_seat', {
      p_route_id: route.id, p_board_stop_id: selectedBoardStopId,
      p_method: isPerOrder ? 'direct' : applyMethod, p_proof_url: isPerOrder ? null : (applyProofPath || null),
      p_seat_number: isSeatNumbered ? selectedMonthlySeat : null,
    })
    setApplying(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.monthlyAppliedToast'))
    reloadMonthlyDetail()
  }

  // 850: one-shot location check against the route's actual road path
  // and the driver's current live position — never shows the driver's
  // raw coordinates back, just whether THIS rider is close enough and
  // not yet passed.
  const checkCatchEligibility = async () => {
    if (!route) return
    setCatchChecking(true)
    setCatchFeasibility(null)
    try {
      const pos = await getCurrentPositionOnce()
      setCatchPoint(pos)
      const { data, error } = await supabase.rpc('check_catch_feasibility', { p_route_id: route.id, p_lat: pos.lat, p_lng: pos.lng })
      if (error) { toast.error(friendlyError(error, undefined, isUrdu)); setCatchChecking(false); return }
      setCatchFeasibility(data as typeof catchFeasibility)
    } catch {
      toast.error(t('mv.locationUnavailableHint'))
    }
    setCatchChecking(false)
  }

  const requestMidRouteAlight = async (bookingId: string) => {
    setAlightCheckingId(bookingId)
    setAlightFeasibility(null)
    try {
      const pos = await getCurrentPositionOnce()
      const { data, error: feasError } = await supabase.rpc('check_mid_route_alight_feasibility', { p_booking_id: bookingId, p_lat: pos.lat, p_lng: pos.lng })
      if (feasError) { toast.error(friendlyError(feasError, undefined, isUrdu)); setAlightCheckingId(null); return }
      const feas = data as { eligible: boolean; reason: string | null }
      setAlightFeasibility(feas)
      if (!feas.eligible) { setAlightCheckingId(null); return }
      const { error } = await supabase.rpc('request_mid_route_alight', { p_booking_id: bookingId, p_lat: pos.lat, p_lng: pos.lng })
      if (error) { toast.error(friendlyError(error, undefined, isUrdu)); setAlightCheckingId(null); return }
      setAlightRequestedIds((prev) => new Set(prev).add(bookingId))
      toast.success(t('mv.alightRequestSentToast'))
    } catch {
      toast.error(t('mv.locationUnavailableHint'))
    }
    setAlightCheckingId(null)
  }

  const submitCatchBooking = async () => {
    if (!route || !catchPoint || !catchAlightStopId) { toast.error(t('mv.pickBoardStopLabel')); return }
    if (isSeatNumbered && catchSelectedSeats.length !== catchSeats) { toast.error(t('mv.pickASeatError')); return }
    if (!isPerOrder && !catchProofPath) { toast.error(t('g.uploadPaymentScreenshot')); return }
    if (!isPerOrder && (
      (catchMethod === 'bank' && !payChannels.bank_account_number)
      || (catchMethod === 'easypaisa' && !payChannels.easypaisa_number)
      || (catchMethod === 'jazzcash' && !payChannels.jazzcash_number)
    )) { toast.error(t('mv.noPaymentInfoYetHint')); return }
    setCatchSubmitting(true)
    const { data, error } = await supabase.rpc('place_ride_booking', {
      p_route_id: route.id, p_travel_date: todayStr(), p_seats: catchSeats, p_method: isPerOrder ? 'direct' : catchMethod, p_proof_url: isPerOrder ? null : catchProofPath,
      p_alight_stop_id: catchAlightStopId,
      p_seat_numbers: isSeatNumbered ? catchSelectedSeats : null,
      p_board_lat: catchPoint.lat, p_board_lng: catchPoint.lng,
    })
    setCatchSubmitting(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    const catchData = data as { booking_id: string; ladies_seat_warning_seats?: number[] }
    setCatchBookingId(catchData.booking_id)
    toast.success(t('mv.catchRequestSentToast'))
    if (catchData.ladies_seat_warning_seats && catchData.ladies_seat_warning_seats.length > 0) {
      toast.warning(t('mv.ladiesSeatWarningNote'))
    }
    loadMyBookings()
  }

  const [catchTakenSeats, setCatchTakenSeats] = useState<number[]>([])
  // 851: a substitute vehicle running today could have a different
  // (usually smaller) real seat count than the route's own permanent
  // vehicle — the picker must never offer a seat that doesn't exist on
  // whichever vehicle is actually running today.
  const [catchEffectiveSeats, setCatchEffectiveSeats] = useState<number | null>(null)
  useEffect(() => {
    setCatchSelectedSeats([])
    if (!isSeatNumbered || !route || !catchFeasibility?.eligible) { setCatchTakenSeats([]); setCatchEffectiveSeats(null); return }
    supabase.rpc('route_seat_status', { p_route_id: route.id, p_travel_date: todayStr(), p_direction: 'outbound' }).then(({ data }) => {
      setCatchTakenSeats((data as number[]) ?? [])
    })
    supabase.rpc('route_effective_seats_for_date', { p_route_id: route.id, p_travel_date: todayStr() }).then(({ data }) => {
      setCatchEffectiveSeats((data as number) ?? null)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [route?.id, isSeatNumbered, catchFeasibility?.eligible])

  const [effectiveSeatsForDate, setEffectiveSeatsForDate] = useState<number | null>(null)
  useEffect(() => {
    if (!route || !travelDate || wrongDay) { setEffectiveSeatsForDate(null); return }
    supabase.rpc('route_effective_seats_for_date', { p_route_id: route.id, p_travel_date: travelDate }).then(({ data }) => {
      setEffectiveSeatsForDate((data as number) ?? null)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [route?.id, travelDate, wrongDay])

  // Keeps sharing until the driver boards, declines, or cancels this
  // booking — ping_catch_location (850) raises the moment that's no
  // longer true, which is this client's own signal to stop, same
  // "learns to stop" pattern TripLiveShareToggle already uses for the
  // trip-offer live-sharing system.
  const handleCatchFix = useCallback((pos: { lat: number; lng: number }) => {
    if (!catchBookingId) return
    supabase.rpc('ping_catch_location', { p_booking_id: catchBookingId, p_lat: pos.lat, p_lng: pos.lng }).then(({ error }) => {
      if (error) setCatchBookingId(null)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [catchBookingId])
  useLiveLocation({ enabled: !!catchBookingId, onFix: handleCatchFix, minIntervalMs: 12000 })

  const leaveSeat = async () => {
    if (!monthlyDetail?.my_subscription) return
    setLeavingSeat(true)
    const { error } = await supabase.rpc('leave_monthly_seat', { p_subscription_id: monthlyDetail.my_subscription.id })
    setLeavingSeat(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.leftMonthlySeatToast'))
    reloadMonthlyDetail()
  }

  const markLeave = async () => {
    if (!monthlyDetail?.my_subscription || !leaveDate) return
    setMarkingLeave(true)
    const { error } = await supabase.rpc('mark_subscription_leave_day', {
      p_subscription_id: monthlyDetail.my_subscription.id, p_leave_date: leaveDate, p_leave_date_end: leaveDateEnd || null,
    })
    setMarkingLeave(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.leaveDayMarkedToast'))
    setLeaveDate(''); setLeaveDateEnd('')
    reloadMonthlyDetail()
  }

  const cancelLeave = async (date: string) => {
    if (!monthlyDetail?.my_subscription) return
    const { error } = await supabase.rpc('cancel_subscription_leave_day', { p_subscription_id: monthlyDetail.my_subscription.id, p_leave_date: date })
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    reloadMonthlyDetail()
  }

  if (userLoading || loading) return <div className="text-center py-12 text-dp-on-surface-variant font-sans"><LoadingDots /></div>
  if (!user) return <div className="text-center py-12 text-dp-on-surface-variant font-sans">{t('p.couldNotLoad')}</div>
  if (!route) return <div className="text-center py-12 text-dp-on-surface-variant font-sans">{t('mp.routeNotFound')}</div>

  return (
    // Real bug found live, 2026-11-24: this sheet opens directly out of
    // the bus page's own just-redesigned green/rounded search results,
    // but carried `.shop-ink-theme` — a leftover from when this was
    // built alongside the old shop/marketplace detail pages — which
    // forces every corner to a hard square and swaps dp-secondary to the
    // shop's coral accent (#ec3013), so "Book Seats" rendered as a red
    // square button a tap after a green rounded card. Dropped so this
    // sheet uses the same default green/rounded tokens as the page that
    // opens it; every class below is already token-driven (dp-secondary,
    // dp-error, rounded-lg/-full, .input-field), so nothing else here
    // needed to change.
    // Round 5 live retest, item A: the "Board at" dropdown (and this
    // panel's other text) never opted into the Transport design
    // system's own Urdu/English size table (.tr-shell) -- it's a pure
    // marker class, no styles of its own, so adding it here changes
    // nothing by itself except making the table below apply wherever
    // a raw text-[Npx] class is also present.
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="tr-shell">
      <h1 className="font-heading text-[22px] font-bold text-dp-primary flex items-center gap-2 flex-wrap">
        <MapPin size={19} className="text-dp-secondary shrink-0" />
        <bdi>{terminalLink(terminalCounters, route.origin, isUrdu && route.origin_ur ? route.origin_ur : route.origin)}</bdi>
        {' → '}
        <bdi>{terminalLink(terminalCounters, route.destination, isUrdu && route.destination_ur ? route.destination_ur : route.destination)}</bdi>
      </h1>
      {/* B6, Dec 29 fix order: "no photos" -- this panel never showed
          any image at all, despite the search results list two screens
          back already showing one (same fleet-logo-then-vehicle-logo
          fallback as that list). */}
      {vehicle?.photo_urls && vehicle.photo_urls.length > 0 ? (
        <TripPhotoStrip photos={vehicle.photo_urls} />
      ) : (vehicle?.fleet_logo_url || vehicle?.logo_url) && (
        // eslint-disable-next-line @next/next/no-img-element
        <img src={vehicle.fleet_logo_url || vehicle.logo_url || ''} alt="" className="w-full h-32 object-cover rounded-lg mt-2" />
      )}
      {vehicle && (
        <p className="font-sans text-[13px] text-dp-on-surface-variant mt-1 flex items-center gap-1">
          <Bus size={13} />
          {companyName ? (isUrdu && companyName.name_ur ? companyName.name_ur : companyName.name ?? companyName.name_ur) : vehicle.owner_name}
          {vehicle.vehicle_number ? <span className="ltr-num"> · {vehicle.vehicle_number}</span> : ` · ${vehicleDisplayName(vehicle.vehicle_type, null, isUrdu ? vehicle.category_name_ur : null)}`}
        </p>
      )}
      <p className="font-sans text-[13px] text-dp-on-surface-variant mt-1">
        {route.departure_time ? <bdi dir="ltr" className="ltr-num">{fmtHHMM(route.departure_time.slice(0, 5), isUrdu)}</bdi> : t('mk.noFixedTime')}
        {route.return_departure_time && <> · {t('mv.returnShortLabel')} <bdi dir="ltr" className="ltr-num">{fmtHHMM(route.return_departure_time.slice(0, 5), isUrdu)}</bdi></>}
        {' · '}
        {/* Round 5 retest, item E: this join separator was hardcoded to
            the Urdu comma regardless of isUrdu -- "Sun، Tue" on the
            English interface. */}
        {route.days_of_week.length === 7 ? t('mk.everyDay') : route.days_of_week.map((d) => t(DAY_KEYS[d])).join(isUrdu ? '، ' : ', ')}
      </p>
      {/* 886/883, moved onto the bus record per Part I of the overnight
          order Dec 28: these were a route-level amenities array
          (vehicle_routes.amenities), now the vehicle's own has_ac/
          has_wifi/has_charging/has_toilet fields -- amenities are a
          fact about the physical bus, not any one route it runs. */}
      {(route.service_class || vehicle?.has_ac || vehicle?.has_wifi || vehicle?.has_charging || vehicle?.has_toilet) && (
        <div className="flex flex-wrap items-center gap-1.5 mt-2">
          {route.service_class && (
            <span className="px-2 py-0.5 rounded-full bg-dp-primary/10 text-dp-primary font-sans text-[11px] font-bold">{t(`mv.serviceClass.${route.service_class}`)}</span>
          )}
          {vehicle?.has_ac && <span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[11px] font-semibold">{t('bd.acLabel')}</span>}
          {vehicle?.has_wifi && <span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[11px] font-semibold">{t('bd.wifiLabel')}</span>}
          {vehicle?.has_charging && <span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[11px] font-semibold">{t('bd.chargingLabel')}</span>}
          {vehicle?.has_toilet && <span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[11px] font-semibold">{t('bd.toiletLabel')}</span>}
        </div>
      )}
      {route.is_monthly_fixed ? (
        <p className="font-heading text-[18px] font-bold text-amber-700 mt-2 flex items-center gap-1.5">
          {t('mv.monthlyFixedBadge')} · ₨{fmt(route.monthly_reference_fee_pkr ?? 0)} <span className="font-sans font-normal text-dp-on-surface-variant text-[13px]">{t('mv.monthlyReferenceFeeLabel')}</span>
        </p>
      ) : isFlex ? (
        <div className="mt-2">
          <p className="font-heading text-[20px] font-bold text-dp-secondary">₨{fmt(minPerSeatIfFull)}–₨{fmt(route.total_fare_pkr ?? 0)} <span className="font-sans font-normal text-dp-on-surface-variant text-[13px]">{t('mp.flexPerSeatRangeSuffix')}</span></p>
          <p className="font-sans text-[12px] text-dp-on-surface-variant bg-dp-secondary-container/30 rounded-lg px-3 py-2 mt-1.5">{t('mp.flexModeExplain')}</p>
        </div>
      ) : usesFareQuote ? (
        stopPairQuote ? (
          <p className="font-heading text-[22px] font-bold text-dp-secondary mt-2">
            ₨{fmt(stopPairQuote.fare_per_seat_pkr)} <span className="font-sans font-normal text-dp-on-surface-variant text-[13px]">{t('mk.perSeat')}</span>
            {stopPairQuote.discount_pct > 0 && <span className="font-sans font-normal text-[12px] text-dp-secondary"> · {stopPairQuote.discount_pct}% {t('mv.roundTripDiscountAppliedSuffix')}</span>}
          </p>
        ) : (
          <p className="font-sans text-[12px] text-dp-on-surface-variant bg-dp-secondary-container/30 rounded-lg px-3 py-2 mt-1.5">{t('mv.pickStopsForFareHint')}</p>
        )
      ) : (
        <p className="font-heading text-[22px] font-bold text-dp-secondary mt-2">₨{fmt(route.fare_per_seat_pkr)} <span className="font-sans font-normal text-dp-on-surface-variant text-[13px]">{t('mk.perSeat')}</span></p>
      )}

      {/* 2026-11-23: real ask — when this panel opens from the new
          search flow (departure/return tab), cities and date are
          already fixed; the full map + stop carousel, route-group
          chat link and the "my upcoming seats" history are browsing
          affordances that don't belong in a quick confirm-and-book
          step — the board/alight selects below already cover picking
          a terminal within the chosen city. `compact` hides exactly
          those three blocks; every booking option itself (stops,
          seats, fare, payment, submit, ticket) stays identical. */}
      {!compact && route.origin_lat != null && route.origin_lng != null && route.destination_lat != null && route.destination_lng != null && (() => {
        const etas = computeStopEtas(route.route_path ?? [], route.route_duration_min, route.departure_time, stops)
        const returnEtas = computeReturnStopEtas(route.route_path ?? [], route.route_duration_min, route.return_departure_time, stops)
        // Real ask, 2026-11-06: "the map is not showing all the stops"
        // — stops are now real pins on the same map as origin/
        // destination, not a separate plain-text list, with a banner
        // popup (name + scheduled ETA) just like the live view.
        const stopPins: LeafletMapPin[] = stops.map((s, i) => {
          const name = isUrdu && s.label_ur ? s.label_ur : s.label
          const etaLine = [etas[s.id] ? fmtEta(etas[s.id], isUrdu) : null, returnEtas[s.id] ? `${t('mv.returnShortLabel')} ${fmtEta(returnEtas[s.id], isUrdu)}` : null].filter(Boolean).join(' · ')
          return { lat: s.lat, lng: s.lng, emoji: '📍', color: '#f59e0b', popupHtml: `<div style="font-family:sans-serif;min-width:140px"><b>${i + 1}. ${name}</b>${etaLine ? `<br/><span style="color:#166534;font-weight:600">${etaLine}</span>` : ''}</div>` }
        })
        const pins: LeafletMapPin[] = [
          { lat: route.origin_lat!, lng: route.origin_lng!, label: isUrdu && route.origin_ur ? route.origin_ur : route.origin, color: '#16a34a' },
          ...stopPins,
          { lat: route.destination_lat!, lng: route.destination_lng!, label: isUrdu && route.destination_ur ? route.destination_ur : route.destination, color: '#dc2626' },
        ]
        return (
          <>
            <div className="mt-4">
              <LeafletMap ref={mapRef} className="rounded-lg" pins={pins} route={route.route_path ?? undefined} />
            </div>
            {stops.length > 0 && (
              <div className="flex gap-2 overflow-x-auto hide-scrollbar mt-3 pb-1">
                {stops.map((s, i) => (
                  <button key={s.id} type="button" onClick={() => mapRef.current?.focusPin(i + 1)}
                    className="shrink-0 bg-white border border-dp-outline-variant rounded-xl px-2.5 py-1.5 min-w-[130px] text-start cursor-pointer">
                    <p className="font-sans text-[12px] font-semibold text-dp-on-surface truncate">{i + 1}. {isUrdu && s.label_ur ? s.label_ur : s.label}</p>
                    <p className="font-sans text-[10.5px] text-dp-on-surface-variant">
                      {[etas[s.id] ? fmtEta(etas[s.id], isUrdu) : null, returnEtas[s.id] ? `${t('mv.returnShortLabel')} ${fmtEta(returnEtas[s.id], isUrdu)}` : null].filter(Boolean).join(' · ')}
                    </p>
                  </button>
                ))}
              </div>
            )}
          </>
        )
      })()}

      {!compact && (
        <button onClick={() => setShowGroup(true)} className="w-full flex items-center justify-center gap-1.5 bg-white border border-dp-outline-variant rounded-lg p-3 mt-4 font-sans text-[13px] font-semibold text-dp-secondary cursor-pointer">
          <Users size={14} /> {t('mv.routeGroupHeading')}
        </button>
      )}
      {showGroup && <RouteGroupPanel routeId={route.id} onClose={() => setShowGroup(false)} departureTime={route.departure_time} />}

      {!compact && !route.is_monthly_fixed && myBookings.length > 0 && (
        <div className="flex flex-col gap-2 mt-4">
          <p className="font-sans text-[12px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em]">{t('mv.myUpcomingSeatsHeading')}</p>
          {myBookings.map((b) => {
            // Dec 29 retest 2.4: same statusFor() word this seat's own
            // ticket/My-bookings row now shows, not a bespoke note here.
            // The "awaiting driver" sub-state has no code in that table
            // (genuinely pre-acceptance, not one of its lifecycle steps)
            // and keeps only the note below.
            const tripStatusCode: StatusCode | undefined =
              b.boarded_at ? 'boarded'
              : b.status === 'reserved_unpaid' ? 'reserved_unpaid'
              : (b.status === 'announced' && !b.seat_accepted_at) ? undefined
              : 'confirmed'
            return (
            <div key={b.id} className="bg-white border border-dp-outline-variant rounded-lg p-3.5">
              <div className="flex items-center justify-between gap-3">
                <p className="font-sans text-[13px] font-semibold text-dp-on-surface"><bdi dir="ltr" className="ltr-num">{new Date(`${b.travel_date}T00:00:00`).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })}</bdi> · {t('rw.seats').replace('{n}', String(b.seats))}</p>
                <p className="font-sans text-[13px] font-bold text-dp-secondary ltr-num">₨{fmt(b.total_amount_pkr)}</p>
              </div>
              {tripStatusCode && <TripStatusPill code={tripStatusCode} isUrdu={isUrdu} className="mt-1.5" />}
              {b.status === 'announced' && (
                <p className={`font-sans text-[11px] font-bold mt-1 ${b.seat_accepted_at ? 'text-emerald-700' : 'text-amber-700'}`}>
                  {b.seat_accepted_at ? t('mv.seatConfirmedInGroupNote') : (b.announced_proof_url ? t('mv.seatPendingApprovalNote') : t('mv.seatPendingDriverNote'))}
                </p>
              )}
              {/* H1: a reserved_unpaid hold was never "sent for
                  confirmation" at all -- distinct wording from the
                  announced-pending-driver-confirm case above. */}
              {b.status === 'reserved_unpaid' && (
                <p className="font-sans text-[11px] font-bold mt-1 text-amber-700">{isUrdu ? statusFor('reserved_unpaid').wordUr : statusFor('reserved_unpaid').wordEn}</p>
              )}
              {b.ticket_no && (
                <button onClick={() => {
                  const boardStop = b.board_stop_id ? stops.find((s) => s.id === b.board_stop_id) : null
                  const alightStop = b.alight_stop_id ? stops.find((s) => s.id === b.alight_stop_id) : null
                  // Real bug found live, 2026-12-05: same direction-
                  // reversal bug already fixed on the floating button
                  // (2026-11-27) and the Trips page (today) — a 'return'
                  // leg booking always showed this route's forward
                  // origin/destination/departure_time here too.
                  const isReturnLeg = b.direction === 'return'
                  setTicketView({
                    // B4: same routeId/seatNumbers fix as the post-
                    // booking popup above -- this reopened ticket used
                    // to show neither.
                    bookingId: b.id, vehicleId: route.vehicle_id, routeId: route.id, ticketNo: b.ticket_no!, seatNumbers: b.seatNumbers,
                    origin: isUrdu
                      ? (isReturnLeg ? route.destination_ur ?? route.destination : route.origin_ur ?? route.origin)
                      : (isReturnLeg ? route.destination : route.origin),
                    destination: isUrdu
                      ? (isReturnLeg ? route.origin_ur ?? route.origin : route.destination_ur ?? route.destination)
                      : (isReturnLeg ? route.origin : route.destination),
                    travelDate: b.travel_date, departureTime: isReturnLeg ? route.return_departure_time : route.departure_time, seats: b.seats, amountPkr: b.total_amount_pkr,
                    boardLabel: boardStop ? (isUrdu && boardStop.label_ur ? boardStop.label_ur : boardStop.label) : null,
                    alightLabel: alightStop ? (isUrdu && alightStop.label_ur ? alightStop.label_ur : alightStop.label) : null,
                    vehicleNumber: vehicle?.vehicle_number ?? null,
                    paymentConfirmed: !!b.seat_accepted_at, isPerOrder,
                    isReservedUnpaid: b.status === 'reserved_unpaid',
                    createdAt: b.created_at, proofUrl: b.announced_proof_url,
                    durationMin: route.route_duration_min,
                    luggageAllowance: route.luggage_allowance, reportingMinutes: route.reporting_minutes, cnicRequired: route.cnic_required,
                  })
                }} className="mt-1.5 font-sans text-[11px] font-bold text-dp-secondary underline cursor-pointer">
                  {t('mv.viewTicketBtn')}
                </button>
              )}
              {b.boarded_at && b.travel_date === todayStr() && (
                <div className="mt-1.5 bg-emerald-50 border border-emerald-200 rounded-lg px-2.5 py-2">
                  <p className="font-sans text-[11.5px] font-bold text-emerald-800">✅ {t('mv.youAreOnboardNote')}</p>
                  {alightRequestedIds.has(b.id) ? (
                    <p className="font-sans text-[11px] text-emerald-700 mt-1">{t('mv.alightRequestPendingNote')}</p>
                  ) : (
                    <>
                      <button onClick={() => requestMidRouteAlight(b.id)} disabled={alightCheckingId === b.id} className="mt-1.5 px-3 py-1.5 rounded-lg bg-emerald-700 text-white font-sans text-[11.5px] font-semibold cursor-pointer disabled:opacity-50">
                        {alightCheckingId === b.id ? t('action.loading') : t('mv.requestAlightHereBtn')}
                      </button>
                      {alightFeasibility && !alightFeasibility.eligible && (
                        <p className="font-sans text-[11px] text-amber-800 mt-1">{alightFeasibility.reason}</p>
                      )}
                    </>
                  )}
                </div>
              )}
              {(() => {
                // Real ask, 2026-11-07: "distance of the stop... shown on
                // the live map, not anywhere else" — a full-route booking
                // (no specific board_stop_id) boards at the route's own
                // origin, so it gets the exact same plain-text distance
                // check instead of only existing for a stop-segmented one.
                const stop = b.board_stop_id ? stops.find((s) => s.id === b.board_stop_id) : null
                const lat = stop ? stop.lat : route.origin_lat
                const lng = stop ? stop.lng : route.origin_lng
                const label = stop ? (isUrdu && stop.label_ur ? stop.label_ur : stop.label) : (isUrdu && route.origin_ur ? route.origin_ur : route.origin)
                if (lat == null || lng == null) return null
                return (
                  <div className="flex items-center justify-between gap-2 mt-1.5 bg-dp-secondary-container/30 rounded-lg px-2.5 py-1.5">
                    <p className="font-sans text-[11.5px] text-dp-on-surface-variant truncate">{t('mv.yourStopLabel')}: <span className="font-semibold text-dp-on-surface">{label}</span></p>
                    <button onClick={() => checkDistanceToStop(b.id, lat!, lng!)} className="shrink-0 font-sans text-[11px] font-bold text-dp-secondary cursor-pointer">
                      {distanceByBooking[b.id] ? <bdi dir="ltr" className="ltr-num">{distanceByBooking[b.id]}</bdi> : t('mv.howFarBtn')}
                    </button>
                  </div>
                )
              })()}
              {reschedulingId === b.id ? (
                <div className="flex flex-col gap-1.5 mt-2">
                  <input type="date" min={todayStr()} value={rescheduleDate} onChange={(e) => setRescheduleDate(e.target.value)} className="input-field text-[12.5px]" />
                  {!isFlex && stops.length > 0 && b.status === 'announced' && (
                    <>
                      <select value={rescheduleBoardStopId ?? ''} onChange={(e) => setRescheduleBoardStopId(e.target.value || null)} className="input-field text-[12.5px]">
                        <option value="">{t('mv.fullRouteOption')}</option>
                        {stops.map((s) => <option key={s.id} value={s.id}>{isUrdu && s.label_ur ? s.label_ur : s.label}</option>)}
                      </select>
                      {rescheduleBoardStopId && (
                        <select value={rescheduleAlightStopId ?? ''} onChange={(e) => setRescheduleAlightStopId(e.target.value || null)} className="input-field text-[12.5px]">
                          <option value="">{t('mv.alightStopLabel')}</option>
                          {stops.map((s) => <option key={s.id} value={s.id}>{isUrdu && s.label_ur ? s.label_ur : s.label}</option>)}
                        </select>
                      )}
                    </>
                  )}
                  <div className="flex items-center gap-1.5">
                    <button onClick={() => rescheduleBooking(b.id, b)} disabled={actionId === b.id || !rescheduleDate} className="shrink-0 px-2.5 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[12px] font-semibold cursor-pointer disabled:opacity-50">{t('action.save')}</button>
                    <button onClick={() => { setReschedulingId(null); setRescheduleDate(''); setRescheduleBoardStopId(null); setRescheduleAlightStopId(null) }} className="shrink-0 px-2.5 py-2 border border-dp-outline-variant rounded-lg font-sans text-[12px] font-semibold cursor-pointer">{t('action.cancel')}</button>
                  </div>
                </div>
              ) : confirmCancelId === b.id ? (
                <div className="bg-red-50 border border-dp-error/30 rounded-lg p-2.5 mt-2 flex flex-col gap-2">
                  {/* Real bug found live, 2026-11-23: checked status ===
                      'confirmed' only -- an ordinary route-seat booking's
                      driver-confirm action (accept_ride_booking_seat)
                      only ever sets seat_accepted_at, never flips status
                      to 'confirmed' (that's a separate, older admin-order
                      concept -- migrations 389/394/410). mp.confirmCancel
                      ConfirmedHint is written for a DRIVER cancelling
                      someone else's booking -- wrong voice for the rider
                      cancelling their own seat, but reused as-is here. */}
                  <p className="font-sans text-[11.5px] text-dp-error">{(b.status === 'confirmed' || b.seat_accepted_at) ? t('mp.confirmCancelMyConfirmedHint') : b.status === 'reserved_unpaid' ? t('mp.confirmCancelReservedUnpaidHint') : t('mp.confirmCancelAnnouncedHint')}</p>
                  <FarePolicyCard service="seat" routeId={route.id} defaultOpen />
                  <label className="block font-sans text-[11px] font-semibold text-[#991b1b] mb-1">{t('mp.cancelReasonPrompt')}</label>
                  <textarea value={cancelReasonInput} onChange={(e) => setCancelReasonInput(e.target.value)} rows={2} placeholder=""
                    className="w-full px-2.5 py-1.5 border border-dp-outline-variant rounded-lg font-sans text-[12px] bg-white" />
                  <div className="flex items-center gap-2">
                    <button onClick={() => confirmCancelMyBooking(b.id)} disabled={actionId === b.id} className="flex-1 py-2 rounded-lg bg-dp-error text-white font-sans text-[12px] font-bold cursor-pointer disabled:opacity-50">{actionId === b.id ? t('action.loading') : t('mp.confirmCancelBtn')}</button>
                    <button onClick={() => setConfirmCancelId(null)} disabled={actionId === b.id} className="flex-1 py-2 rounded-lg border border-dp-outline-variant bg-white font-sans text-[12px] font-semibold cursor-pointer disabled:opacity-50">{t('mp.keepMySeatBtn')}</button>
                  </div>
                </div>
              ) : (
                <div className="flex items-center gap-3 mt-2">
                  <button onClick={() => { setReschedulingId(b.id); setRescheduleDate(b.travel_date); setRescheduleBoardStopId(b.board_stop_id); setRescheduleAlightStopId(b.alight_stop_id) }} disabled={actionId === b.id} className="inline-flex items-center gap-1 font-sans text-[12px] font-semibold text-dp-secondary cursor-pointer disabled:opacity-50"><CalendarClock size={12} /> {t('mv.rescheduleBtn')}</button>
                  <button onClick={() => startCancelMyBooking(b.id)} disabled={actionId === b.id} className="font-sans text-[12px] font-semibold text-dp-error cursor-pointer disabled:opacity-50">{t('mp.cancelBookingBtn')}</button>
                </div>
              )}
            </div>
          )})}
        </div>
      )}

      {route.is_monthly_fixed && monthlyDetail && (
        <div className="bg-white border border-dp-outline-variant rounded-lg p-4 mt-4">
          <p className="font-sans text-[12px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-2">{t('mv.monthlyFixedBadge')} · {monthlyDetail.active_count}/{monthlyDetail.seats_total}</p>
          {monthlyDetail.my_subscription ? (
            <div className="flex flex-col gap-2">
              {monthlyDetail.my_subscription.status === 'waitlisted' ? (
                <p className="font-sans text-[13px] font-semibold text-amber-700">{t('mv.waitlistPositionLabel').replace('{n}', String(monthlyDetail.my_subscription.queue_position ?? '?'))}</p>
              ) : monthlyDetail.my_subscription.status === 'pending' ? (
                <p className="font-sans text-[13px] font-semibold text-amber-700">⏳ {t('mv.monthlyPendingConfirmStatusLabel')}</p>
              ) : monthlyDetail.my_subscription.status === 'pending_cancellation' ? (
                <p className="font-sans text-[13px] font-semibold text-amber-700">{t('mv.monthlyPendingCancellationStatusLabel').replace('{date}', monthlyDetail.my_subscription.scheduled_cancellation_at ? formatUrduDateShort(new Date(monthlyDetail.my_subscription.scheduled_cancellation_at), false, true) : '')}</p>
              ) : (
                <p className="font-sans text-[13px] font-semibold text-emerald-700">✅ {t('mv.monthlyActiveStatusLabel')}</p>
              )}
              <p className="font-sans text-[13px] text-dp-on-surface">{t('mv.yourMonthlyFeeLabel')}: <span className="font-bold ltr-num">₨{fmt(monthlyDetail.my_subscription.monthly_fee_pkr)}</span></p>
              {myAttendance.length > 0 && (() => {
                const todayRow = myAttendance.find((a) => a.run_date === todayStr())
                return (
                  <div className="bg-sky-50 border border-sky-200 rounded-lg p-2.5 flex flex-col gap-1.5">
                    <p className="font-sans text-[11.5px] font-bold text-sky-900">{t('mv.myAttendanceHeading')}</p>
                    {todayRow?.present && (
                      <div className="flex items-center justify-between gap-2">
                        <span className="font-sans text-[12px] font-semibold text-sky-800">✅ {t('mv.markedPresentTodayLabel')}</span>
                        <button onClick={declineTodaysAttendance} disabled={decliningAttendance} className="text-[11.5px] font-bold text-dp-error cursor-pointer disabled:opacity-50">
                          {decliningAttendance ? t('action.saving') : t('mv.notOnboardedBtn')}
                        </button>
                      </div>
                    )}
                    <div className="flex flex-wrap gap-1">
                      {myAttendance.slice(0, 7).map((a) => (
                        <span key={a.run_date} className={`text-[10px] font-bold px-1.5 py-0.5 rounded-full ltr-num ${a.present ? 'bg-emerald-100 text-emerald-700' : 'bg-gray-100 text-gray-500'}`}>
                          {a.run_date.slice(5)}
                        </span>
                      ))}
                    </div>
                  </div>
                )
              })()}
              {(monthlyDetail.my_subscription.status === 'active' || monthlyDetail.my_subscription.status === 'pending_cancellation') && (
                <div className="bg-amber-50 border border-amber-200 rounded-lg p-2.5 flex flex-col gap-1.5">
                  <p className="font-sans text-[11.5px] font-bold text-amber-900">{t('mv.markLeaveDayHeading')}</p>
                  {monthlyDetail.my_leave_days.length > 0 && (
                    <div className="flex flex-wrap gap-1.5">
                      {monthlyDetail.my_leave_days.map((d) => (
                        <span key={d} className="inline-flex items-center gap-1 bg-white border border-amber-300 rounded-full px-2 py-0.5 font-sans text-[11px] text-amber-800 ltr-num">
                          {d} <button onClick={() => cancelLeave(d)} className="text-amber-500 cursor-pointer font-bold">×</button>
                        </span>
                      ))}
                    </div>
                  )}
                  <div className="flex gap-1.5 items-center">
                    <input type="date" value={leaveDate} min={todayStr()} onChange={(e) => setLeaveDate(e.target.value)} className="input-field flex-1 text-[12.5px]" />
                    <span className="font-sans text-[11px] text-amber-700">{t('mv.toLabel')}</span>
                    <input type="date" value={leaveDateEnd} min={leaveDate || todayStr()} onChange={(e) => setLeaveDateEnd(e.target.value)} className="input-field flex-1 text-[12.5px]" placeholder={t('mv.sameDayHint')} />
                  </div>
                  <p className="font-sans text-[10.5px] text-amber-700">{t('mv.leaveRangeHint')}</p>
                  <button onClick={markLeave} disabled={markingLeave || !leaveDate} className="w-full px-3 py-1.5 rounded-lg bg-amber-600 text-white font-sans text-[12px] font-semibold cursor-pointer disabled:opacity-50">
                    {markingLeave ? t('action.saving') : t('mv.markLeaveDayBtn')}
                  </button>
                </div>
              )}
              {monthlyDetail.my_subscription.status !== 'pending_cancellation' && (
                <button onClick={leaveSeat} disabled={leavingSeat} className="w-full border border-dp-error text-dp-error rounded-lg py-2 font-sans text-[13px] font-semibold cursor-pointer disabled:opacity-50">
                  {leavingSeat ? t('action.saving') : t('mv.leaveMonthlySeatBtn')}
                </button>
              )}
            </div>
          ) : (
            <div className="flex flex-col gap-2">
              <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant">{t('mv.pickBoardStopLabel')}</label>
              <select value={selectedBoardStopId ?? ''} onChange={(e) => setSelectedBoardStopId(e.target.value || null)} className="input-field">
                <option value="">—</option>
                {stops.map((s) => <option key={s.id} value={s.id}>{isUrdu && s.label_ur ? s.label_ur : s.label}</option>)}
              </select>
              {isSeatNumbered && vehicle && (
                <SeatPickerField totalSeats={vehicle.total_seats} takenSeatNumbers={takenSeatsMonthly} seatsNeeded={1} isSleeper={vehicle.is_sleeper} ladiesSeatNumbers={vehicle.ladies_seat_numbers ?? undefined}
                  selected={selectedMonthlySeat ? [selectedMonthlySeat] : []} onChange={(s) => setSelectedMonthlySeat(s[0] ?? null)} />
              )}
              {depositPreview && (
                <div className="bg-sky-50 border border-sky-200 rounded-lg p-2.5 flex flex-col gap-1">
                  <p className="font-sans text-[12px] text-sky-900">{t('mv.monthlyFeeLabel')}: <span className="font-bold ltr-num">₨{fmt(depositPreview.monthly_fee_pkr)}</span></p>
                  {depositPreview.deposit_pkr > 0 ? (
                    <>
                      <p className="font-sans text-[12.5px] font-bold text-sky-900">{t('mv.advanceDueLabel')}: <span className="ltr-num">₨{fmt(depositPreview.deposit_pkr)}</span></p>
                      <p className="font-sans text-[10.5px] text-sky-700">{t('mv.advanceDaysHint').replace('{remaining}', String(depositPreview.days_remaining)).replace('{total}', String(depositPreview.days_total))}</p>
                      <p className="font-sans text-[10.5px] font-semibold text-amber-700">{t('mv.advanceNonRefundableNote')}</p>
                    </>
                  ) : (
                    <p className="font-sans text-[11.5px] text-sky-700">{t('mv.noAdvanceDueHint')}</p>
                  )}
                </div>
              )}
              {depositPreview && depositPreview.deposit_pkr > 0 && !isPerOrder && (
                <>
                  <select value={applyMethod} onChange={(e) => setApplyMethod(e.target.value)} className="input-field">
                    <option value="cash">{t('w.cash')}</option>
                    {payChannels.jazzcash_number && <option value="jazzcash">{t('w.jazzcash')}</option>}
                    {payChannels.easypaisa_number && <option value="easypaisa">{t('w.easypaisa')}</option>}
                    {payChannels.bank_account_number && <option value="bank">{t('a.bank')}</option>}
                  </select>
                  <DonationReceiptUpload onUpload={setApplyProofPath} />
                </>
              )}
              {depositPreview && depositPreview.deposit_pkr > 0 && isPerOrder && (
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant bg-dp-secondary-container/40 rounded-lg px-3 py-2.5">{t('mv.payDriverDirectlyNote')}</p>
              )}
              <p className="font-sans text-[11.5px] text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-3 py-2.5">{t('mv.willNeedDriverConfirmNote')}</p>
              <button onClick={applyForSeat} disabled={applying || !selectedBoardStopId || (isSeatNumbered && !selectedMonthlySeat) || (!isPerOrder && (depositPreview?.deposit_pkr ?? 0) > 0 && !applyProofPath)} className="w-full bg-dp-secondary text-white rounded-lg py-2.5 font-sans font-semibold active:scale-[0.98] cursor-pointer disabled:opacity-50 disabled:cursor-not-allowed">
                {applying ? t('mp.placingBooking') : t('mv.applyMonthlySeatBtn')}
              </button>
            </div>
          )}
        </div>
      )}

      {/* 850: "departed Xm ago" status + the catch-a-departed-ride flow.
          Catch mode only applies to ad-hoc (non-monthly) bookings — a
          monthly rider already has a standing seat, not a one-off catch. */}
      {runStatus?.has_active_run && (
        <div className="mt-4 bg-amber-50 border border-amber-200 rounded-lg p-3.5">
          <p className="font-sans text-[13px] font-bold text-amber-900">
            {t('mv.departedAgoLabel').replace('{n}', String(runStatus.minutes_since_departure ?? 0))}
            {' · '}
            {(runStatus.seats_available ?? 0) > 0
              ? t('mv.seatsLeftLabel').replace('{n}', String(runStatus.seats_available))
              : t('mv.routeFullLabel')}
          </p>
          {/* 851: catch now applies to monthly-fixed routes too — a
              one-off ad-hoc rider pays a fair single-day share of the
              monthly fee (place_ride_booking), computed server-side. */}
          {(runStatus.seats_available ?? 0) > 0 && (
            catchBookingId ? (
              <p className="font-sans text-[12px] text-amber-800 mt-2">{t('mv.catchSharingActiveHint')}</p>
            ) : !catchFeasibility ? (
              <button onClick={checkCatchEligibility} disabled={catchChecking} className="mt-2 px-3 py-2 rounded-lg bg-amber-700 text-white font-sans text-[12.5px] font-semibold cursor-pointer disabled:opacity-50">
                {catchChecking ? t('action.loading') : t('mv.tryToCatchBtn')}
              </button>
            ) : !catchFeasibility.eligible ? (
              <div className="mt-2">
                <p className="font-sans text-[12.5px] text-amber-900">{catchFeasibility.reason}</p>
                <button onClick={checkCatchEligibility} disabled={catchChecking} className="mt-1.5 font-sans text-[12px] font-bold text-amber-800 underline cursor-pointer">{t('action.retry')}</button>
              </div>
            ) : (
              <div className="mt-2.5 bg-white border border-amber-200 rounded-lg p-3">
                <p className="font-sans text-[12px] text-emerald-700 font-semibold">{t('mv.catchEligibleHint')}</p>
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1 mt-2">{t('mv.alightStopLabel')}</label>
                <select value={catchAlightStopId ?? ''} onChange={(e) => setCatchAlightStopId(e.target.value || null)} className="input-field">
                  <option value="">—</option>
                  {stops.map((s) => <option key={s.id} value={s.id}>{isUrdu && s.label_ur ? s.label_ur : s.label}</option>)}
                </select>
                <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5 mt-3">{t('mk.seatsLabel')}</label>
                <div className="flex items-center gap-3">
                  <button onClick={() => setCatchSeats((s) => Math.max(1, s - 1))} className="w-8 h-8 rounded-full bg-dp-surface-container-high flex items-center justify-center cursor-pointer"><Minus size={14} /></button>
                  <span className="font-sans text-[15px] font-bold ltr-num w-8 text-center">{catchSeats}</span>
                  <button onClick={() => setCatchSeats((s) => s + 1)} className="w-8 h-8 rounded-full bg-dp-secondary text-white flex items-center justify-center cursor-pointer"><Plus size={14} /></button>
                </div>
                {isSeatNumbered && vehicle && (
                  <div className="mt-3">
                    <SeatPickerField totalSeats={catchEffectiveSeats ?? vehicle.total_seats} takenSeatNumbers={catchTakenSeats} seatsNeeded={catchSeats} selected={catchSelectedSeats} onChange={setCatchSelectedSeats} isSleeper={vehicle.is_sleeper} ladiesSeatNumbers={vehicle.ladies_seat_numbers ?? undefined} />
                  </div>
                )}
                {!isPerOrder && (
                  <>
                    <div className="mt-3">
                      <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('w.paymentMethod')}</label>
                      <select value={catchMethod} onChange={(e) => setCatchMethod(e.target.value)} className="input-field">
                        <option value="cash">{t('w.cash')}</option>
                        {payChannels.jazzcash_number && <option value="jazzcash">{t('w.jazzcash')}</option>}
                        {payChannels.easypaisa_number && <option value="easypaisa">{t('w.easypaisa')}</option>}
                        {payChannels.bank_account_number && <option value="bank">{t('a.bank')}</option>}
                      </select>
                    </div>
                    <div className="mt-3">
                      <DonationReceiptUpload onUpload={setCatchProofPath} />
                    </div>
                  </>
                )}
                <button onClick={submitCatchBooking} disabled={catchSubmitting} className="mt-3 w-full px-4 py-2.5 rounded-xl bg-amber-700 text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
                  {catchSubmitting ? t('action.loading') : t('mv.requestToCatchBtn')}
                </button>
              </div>
            )
          )}
        </div>
      )}

      {!route.is_monthly_fixed && !bookable && (
        <div className="bg-amber-50 border border-amber-200 rounded-lg p-3.5 mt-4">
          <p className="font-sans text-[13px] text-amber-900">{t('cm.notBookableExplain')}</p>
        </div>
      )}

      {!route.is_monthly_fixed && bookable && (
      <div className="bg-white border border-dp-outline-variant rounded-lg p-4 mt-5">
        {!compact && myBookings.length > 0 && (
          <p className="font-sans text-[11.5px] text-amber-700 bg-amber-50 border border-amber-200 rounded-lg px-2.5 py-2 mb-3">{t('mv.bookNewVsEditHint')}</p>
        )}

        {/* Fixed by the search form's own date picker — no point asking
            again here, same reasoning as hiding the map/group/history
            above. */}
        {compact ? (
          <p className="font-sans text-[13px] font-semibold text-dp-on-surface">{t('mp.travelDateLabel')}: <bdi dir="ltr" className="ltr-num">{travelDate}</bdi></p>
        ) : (
          <>
            <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('mp.travelDateLabel')}</label>
            <input type="date" min={todayStr()} value={travelDate} onChange={(e) => setTravelDate(e.target.value)} className="input-field" />
          </>
        )}
        {wrongDay && <p className="font-sans text-[12px] text-dp-error mt-1.5">{t('mp.wrongDayError')}</p>}

        <div className="mt-4">
            {/* D3.4-D3.6: the booking form used to be one long page --
                seats, passengers and payment all inline. Three real
                steps now, each with its own sticky continue action; the
                date/board-alight pickers above/below stay visible on
                step 1 since they're prerequisites to a seat pick, not
                booking data of their own. */}
            {!wrongDay && travelDate && (
              <BookingStepHeader step={bookingStep} onBack={() => setBookingStep(bookingStep === 'payment' ? 'passengers' : 'seats')} t={t} />
            )}
            {bookingStep === 'seats' && (
              <>
            {stops.length > 0 && (
              <div className="mb-4 pb-4 border-b border-dp-outline-variant">
                <p className="font-sans text-[12px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-2">{t('mv.boardAlightHeading')}</p>
                <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1">{t('mv.boardStopLabel')}</label>
                {/* text-[13px]: .input-field's own 16px is an unlayered
                    rule (see its own comment in globals.css) that beats a
                    plain utility class regardless of specificity -- only
                    the .tr-shell table's own !important rules win over it. */}
                <select value={boardStopId ?? ''} onChange={(e) => { setBoardStopId(e.target.value || null); if (e.target.value && e.target.value === alightStopId) setAlightStopId(null) }} className="input-field text-[13px]">
                  <option value="">{t('mv.fullRouteOption')}</option>
                  {/* Real bug found 2026-12-22: the last stop (the route's
                      own destination) was offered as a boarding option --
                      nobody can board at the final stop, and picking it
                      left the alight list (which only shows stops after
                      the chosen board stop, above) with nothing to offer. */}
                  {stops.filter((s) => s.stop_order < Math.max(...stops.map((x) => x.stop_order))).map((s) => <option key={s.id} value={s.id}>{isUrdu && s.label_ur ? s.label_ur : s.label}</option>)}
                </select>
                {boardStopId && (
                  <>
                    <label className="block font-sans text-[12.5px] font-semibold text-dp-on-surface-variant mb-1 mt-2.5">{t('mv.alightStopLabel')}</label>
                    <select value={alightStopId ?? ''} onChange={(e) => setAlightStopId(e.target.value || null)} className="input-field text-[13px]">
                      <option value="">—</option>
                      {/* Real bug found live, 2026-11-22: the alight list
                          used to include the already-picked board stop
                          itself, letting a rider pick e.g. Peshawar→
                          Peshawar — segmentFraction then silently fell
                          back to 1 (full fare) instead of erroring.
                          Excluding it here removes the nonsensical pick
                          at the source, on top of the fallback fix below. */}
                      {stops.filter((s) => s.stop_order > (stops.find((b) => b.id === boardStopId)?.stop_order ?? -Infinity)).map((s) => <option key={s.id} value={s.id}>{isUrdu && s.label_ur ? s.label_ur : s.label}</option>)}
                    </select>
                  </>
                )}
                {boardStopId && alightStopId && (
                  isFlex ? (
                    <p className="font-sans text-[11.5px] text-dp-on-surface-variant mt-1.5">{t('mv.flexStopNoFareChangeHint')}</p>
                  ) : usesFareQuote ? (
                    stopPairQuote && (
                      <p className="font-sans text-[11.5px] text-dp-secondary mt-1.5">₨{fmt(stopPairQuote.fare_per_seat_pkr)} {t('mk.perSeat')}</p>
                    )
                  ) : segmentFraction <= 0 ? (
                    <p className="font-sans text-[11.5px] text-dp-error mt-1.5">{t('mv.invalidStopPairError')}</p>
                  ) : (
                    <p className="font-sans text-[11.5px] text-dp-secondary mt-1.5">{t('mv.segmentFareHint').replace('{pct}', String(Math.round(segmentFraction * 100)))}</p>
                  )
                )}
              </div>
            )}

            {/* 868: real gap — booking for today used to carry zero signal
                about whether the scheduled departure had already passed.
                Ambiguous case (no live run yet — delayed, or the driver
                forgot to tap Start): warn, don't block, since we genuinely
                don't know if it left. Confirmed case (a live run exists AND
                this exact board point has already been physically passed):
                block this board point outright — the "Ride Now" section
                below is the only way to still catch it from here. A board
                point still ahead of the vehicle (common on a long route) is
                never touched by either check. */}
            {!wrongDay && travelDate === todayStr() && runStatus && (
              runStatus.has_active_run && runStatus.already_passed ? (
                <p className="font-sans text-[12px] text-dp-error bg-red-50 border border-red-200 rounded-lg px-3 py-2.5 mt-2.5">{t('mv.boardPointAlreadyPassedHint')}</p>
              ) : !runStatus.has_active_run && runStatus.departure_time_passed ? (
                <p className="font-sans text-[12px] text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-3 py-2.5 mt-2.5">{t('mv.departureTimePassedNoRunHint')}</p>
              ) : null
            )}
            {!wrongDay && travelDate && (
              <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1.5">
                {/* Round 5 retest, item I: the singular suffix only ever
                    had an Urdu value, so English always printed the
                    literal placeholder text "seat(s) available" (now a
                    real singular/plural branch in both languages). */}
                {checkingAvailability ? t('action.loading') : available !== null ? `${available} ${available === 1 ? t('mp.seatAvailableSuffixSingular') : t('mp.seatsAvailableSuffix')}` : ''}
              </p>
            )}

            {!wrongDay && travelDate && available !== null && available > 0 && (
              <>
                {/* Round 5 retest, item I: mk.seatsLabel is the my-vehicle
                    namespace's own "نشستیں" convention -- this screen is
                    the mv.* booking flow, where every other seat word
                    ("سیٹیں") already matches. */}
                <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5 mt-4">{t('mv.seatsLabel')}</label>
                <div className="flex items-center gap-3">
                  <button onClick={() => setSeats((s) => Math.max(1, s - 1))} className="w-8 h-8 rounded-full bg-dp-surface-container-high flex items-center justify-center cursor-pointer"><Minus size={14} /></button>
                  <span className="font-sans text-[15px] font-bold ltr-num w-8 text-center">{seats}</span>
                  <button onClick={() => setSeats((s) => Math.min(available, s + 1))} className="w-8 h-8 rounded-full bg-dp-secondary text-white flex items-center justify-center cursor-pointer"><Plus size={14} /></button>
                </div>

                {isSeatNumbered && vehicle && (
                  <div className="mt-3">
                    <SeatPickerField totalSeats={effectiveSeatsForDate ?? vehicle.total_seats} takenSeatNumbers={takenSeats} seatsNeeded={seats} selected={selectedSeats} onChange={setSelectedSeats} isSleeper={vehicle.is_sleeper} ladiesSeatNumbers={vehicle.ladies_seat_numbers ?? undefined}
                      takenSeatGenders={takenSeatGenders} selectedGenders={selectedSeatGenders}
                      onGenderChange={(sn, g) => setSelectedSeatGenders((prev) => ({ ...prev, [sn]: g }))} />
                  </div>
                )}

                {isFlex && (
                  <p className="font-sans text-[11.5px] text-dp-on-surface-variant mt-2">{t('mp.flexEstimateNote').replace('{n}', String(seatsBookedSoFar + seats))}</p>
                )}
                {!submitting && isSeatNumbered && selectedSeats.length !== seats && (
                  <p className="font-sans text-[12px] text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-3 py-2.5 mt-3">{t('mv.pickASeatError')}</p>
                )}
                <button onClick={goToPassengersStep} disabled={stepOneBlocked} className="w-full mt-4 bg-dp-secondary text-white py-3 rounded-lg font-sans font-semibold active:scale-[0.98] cursor-pointer hover:bg-dp-primary transition-colors disabled:opacity-50 disabled:cursor-not-allowed">
                  {t('mv.continueBtn')}
                </button>
              </>
            )}
            {!wrongDay && travelDate && available === 0 && (
              <p className="font-sans text-[13px] text-dp-error mt-3">{t('mp.fullyBookedError')}</p>
            )}
              </>
            )}

            {bookingStep === 'passengers' && (
              <>
                {/* R-5: "اپنے لیے"/"کسی اور کے لیے" only changes the
                    prefill -- the booking rule underneath (blank means
                    the account's own details server-side) is unchanged. */}
                <SegmentedControl
                  options={[{ value: 'self', label: t('mv.forMyselfOption') }, { value: 'other', label: t('mv.forSomeoneElseOption') }]}
                  value={forSomeoneElse ? 'other' : 'self'}
                  onChange={(v) => setForSomeoneElse(v === 'other')}
                  className="w-full"
                />
                {/* Round 5 retest, item J: this question ("Booking for
                    someone else? (optional)") kept showing even on the
                    "اپنے لیے" (for myself) tab, where it's already
                    answered -- self's own name/mobile stay prefilled
                    and blank still resolves to the account's own
                    details server-side either way, so there's nothing
                    this block adds once forSomeoneElse is false. */}
                {forSomeoneElse && (
                  <div className="mt-3">
                    <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('mv.passengerOverrideLabel')}</label>
                    <div className="flex gap-2">
                      <input value={passengerName} onChange={(e) => setPassengerName(e.target.value)} placeholder={t('mv.passengerOverrideNamePlaceholder')} className="flex-1 min-w-0 px-2.5 py-2 border border-dp-outline-variant rounded-lg font-sans text-[12.5px]" />
                      <input value={passengerMobile} onChange={(e) => setPassengerMobile(e.target.value)} placeholder={t('mv.passengerOverrideMobilePlaceholder')} className="w-[130px] shrink-0 px-2.5 py-2 border border-dp-outline-variant rounded-lg font-sans text-[12.5px] ltr-num" />
                    </div>
                  </div>
                )}
                {/* B6, Dec 27 deep retest: this window/aisle/ladies
                    "preference" dropdown asked the same question the
                    seat map above it already answers exactly, once a
                    real seat is picked -- only shown now for the
                    non-numbered vehicles where no exact seat exists to
                    pick. */}
                {!isSeatNumbered && (
                  <div className="mt-3">
                    <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('mv.seatTypeLabel')}</label>
                    <select value={seatType} onChange={(e) => setSeatType(e.target.value)} dir={isUrdu ? 'rtl' : 'ltr'} className="input-field">
                      <option value="">{t('mv.seatTypeNone')}</option>
                      <option value="window">{t('mv.seatTypeWindow')}</option>
                      <option value="aisle">{t('mv.seatTypeAisle')}</option>
                      <option value="ladies">{t('mv.seatTypeLadies')}</option>
                    </select>
                  </div>
                )}
                <button onClick={() => setBookingStep('payment')} className="w-full mt-4 bg-dp-secondary text-white py-3 rounded-lg font-sans font-semibold active:scale-[0.98] cursor-pointer hover:bg-dp-primary transition-colors">
                  {t('mv.toPaymentBtn')}
                </button>
              </>
            )}

            {bookingStep === 'payment' && (
              <>
                <div className="flex items-center justify-between pt-3 border-t border-dp-outline-variant">
                  <p className="font-sans text-[14px] font-bold text-dp-on-surface">{t('mp.cartTotal')}</p>
                  <p className="font-heading text-[19px] font-bold text-dp-secondary">₨{fmt(total)}</p>
                </div>

                {isPerOrder ? (
                  <p className="font-sans text-[12.5px] text-dp-on-surface-variant bg-dp-secondary-container/40 rounded-lg px-3 py-2.5 mt-4">{t('mv.payDriverDirectlyNote')}</p>
                ) : (
                  /* Real fix, 2026-11-12: booking and paying are now two
                     separate steps — the payment method + receipt upload
                     moved to the waiting sheet, shown only once the rider
                     has read the unconfirmed-seat notice and decided to pay.
                     Requiring it here, before the booking even existed,
                     meant a rider could pay for a bus that had already left
                     with no chance to find that out first. Design order
                     R-6 asks for payment method choice as this third step,
                     but that would re-introduce exactly the bug this fix
                     avoided -- rules win over looks on money, per the
                     order's own stated precedence. This step stays a
                     review-and-confirm screen; choosing how to actually
                     pay still happens afterward, from the ticket/waiting
                     sheet, once the rider has decided to.
                     Real bug found live, 2026-11-23: this reused mv.seat-
                     NeedsDriverConfirmNote ("your seat IS booked but not
                     confirmed"), worded for an existing booking, shown
                     here BEFORE the Book button is even tapped — a rider
                     reading this mid-form saw language describing a
                     booking that doesn't exist yet. mv.willNeedDriverConfirmNote
                     is the same warning in the right tense for a form. */
                  <p className="font-sans text-[11.5px] text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-3 py-2.5 mt-4">{t('mv.willNeedDriverConfirmNote')}</p>
                )}
                <div className="mt-3"><FarePolicyCard service="seat" routeId={route.id} defaultOpen={false} /></div>
                {/* H7, overnight order Dec 28: "Full route" (board stop
                    left unset) on a stop_pair/terminal_zone route never
                    gets a stopPairQuote at all -- the old disabled check
                    only looked for a MISSING quote once alightStopId was
                    set, so total silently sat at ₨0 while Book stayed
                    enabled. total<=0 is the one check that actually
                    guarantees a real fare was found, for every fare mode. */}
                {/* Section 4, Dec 28 design pass: the button went grey
                    on every one of these conditions with nothing on
                    screen saying why -- "already passed today" is the
                    one case that already has its own banner further up
                    this form, so it's deliberately left out here. */}
                {/* B4, Dec 29 fix order: this warning used to fire off
                    the bare `total <= 0` check -- true, by design, for
                    every usesFareQuote route until BOTH stops are
                    picked (stopPairQuote never gets fetched before
                    alightStopId is set), so it showed before drop-off
                    was even chosen, not only once a real fare lookup
                    had failed. Gated the total<=0 clause behind
                    alightStopId for fare-quote routes too, matching
                    the stricter clause right after it. */}
                {!submitting && (((!usesFareQuote || !!alightStopId) && total <= 0) || (!usesFareQuote && !!alightStopId && segmentFraction <= 0) || (usesFareQuote && !!alightStopId && !stopPairQuote)) && (
                  <p className="font-sans text-[12px] text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-3 py-2.5 mt-3">{t('mv.fareNotReadyHint')}</p>
                )}
                {!submitting && companyProfileBlocked && (
                  <p className="font-sans text-[12px] text-dp-error bg-red-50 border border-red-200 rounded-lg px-3 py-2.5 mt-3">{t('mv.companyProfileBlockedHint')}</p>
                )}
                <button onClick={submit} disabled={submitting || companyProfileBlocked || total <= 0 || (isSeatNumbered && selectedSeats.length !== seats) || (!usesFareQuote && !!alightStopId && segmentFraction <= 0) || (usesFareQuote && !!alightStopId && !stopPairQuote) || (travelDate === todayStr() && !!runStatus?.has_active_run && !!runStatus?.already_passed)} className="w-full mt-4 bg-dp-secondary text-white py-3 rounded-lg font-sans font-semibold active:scale-[0.98] cursor-pointer hover:bg-dp-primary transition-colors disabled:cursor-not-allowed">
                  {submitting ? t('mp.placingBooking') : t('mp.bookSeatsBtn')}
                </button>
              </>
            )}
          </div>
      </div>
      )}
      <ActionConfirmSheet
        open={ladiesSeatWarnOpen}
        title={t('mv.ladiesSeatWarnTitle')}
        fields={[{ label: t('mk.seatsLabel'), value: maleOnLadiesSeatNumbers.join('، ') }]}
        resultText={t('mv.ladiesSeatWarnBody')}
        confirmLabel={t('mv.ladiesSeatWarnContinueBtn')}
        confirmTone="neutral"
        onConfirm={() => { setLadiesSeatWarnOpen(false); setBookingStep('passengers') }}
        onCancel={() => setLadiesSeatWarnOpen(false)}
      />
      {ticketView && <RideTicketSheet info={ticketView} onClose={() => setTicketView(null)} onPaid={loadMyBookings} />}
    </div>
  )
}
