'use client'

// Real bug found live, 2026-11-23: a two-way route (e.g. Peshawar →
// Karachi, with its own return_departure_time/return_days_of_week)
// never appeared in the new search flow's Return tab at all. That tab
// only ever looked for a SEPARATE route record going toCity→fromCity
// (a different company's own route) — a two-way route's return leg
// isn't a separate route row, it's the SAME row's return_departure_
// time/return_days_of_week, booked via the existing
// book_standalone_return_seat RPC (direction='return' on the same
// route_id), not place_ride_booking on a different route. This sheet
// is that booking path's own compact UI — same spirit as the compact
// RouteDetailPanel mode (no date picker, no map, date fixed from the
// search tab), kept separate because the underlying RPC and its
// single-seat-per-call shape genuinely differ from an ordinary
// multi-seat place_ride_booking.
import { useEffect, useState } from 'react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { SeatPickerField } from '@/components/mobility/SeatPickerField'
import { RideTicketSheet, type RideTicketInfo } from '@/components/mobility/RideTicketSheet'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface RouteInfo {
  id: string; origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  return_departure_time: string | null; fare_per_seat_pkr: number | null; vehicle_id: string; fare_mode: string
}
interface VehicleInfo { id: string; owner_name: string; vehicle_type: string; total_seats: number; commission_mode: string; category_id: string | null; is_sleeper?: boolean }
interface Stop { id: string; label: string; label_ur: string | null; stop_order: number; lat: number | null; lng: number | null }

function fmt(n: number) { return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

export function OwnReturnLegSheet({ routeId, travelDate, seatsWanted, isGenuineReturn, onClose, onBooked }: {
  // True only when this is actually the return half of a round-trip
  // booking the rider deliberately started (tripType === 'roundtrip' and
  // they're on the Return tab). False for a plain one-way search that
  // happens to match a two-way route's reverse direction -- for that
  // rider this leg isn't a "return" at all, it's their whole trip, and
  // the copy below must read that way (real report, 2026-12-22: a
  // one-way Karachi -> Peshawar search called itself a return booking).
  routeId: string; travelDate: string; seatsWanted: number; isGenuineReturn: boolean; onClose: () => void; onBooked?: () => void
}) {
  const { t, isUrdu } = useLocale()
  const supabase = createClient()
  const [route, setRoute] = useState<RouteInfo | null>(null)
  const [vehicle, setVehicle] = useState<VehicleInfo | null>(null)
  const [vehicleKind, setVehicleKind] = useState<string | null>(null)
  const [stops, setStops] = useState<Stop[]>([])
  const [boardStopId, setBoardStopId] = useState<string | null>(null)
  const [passengerName, setPassengerName] = useState('')
  const [passengerMobile, setPassengerMobile] = useState('')
  const [takenSeats, setTakenSeats] = useState<number[]>([])
  const [selectedSeats, setSelectedSeats] = useState<number[]>([])
  const [available, setAvailable] = useState<number | null>(null)
  const [loading, setLoading] = useState(true)
  const [submitting, setSubmitting] = useState(false)
  const [ticketView, setTicketView] = useState<RideTicketInfo | null>(null)
  const isSeatNumbered = vehicleKind === 'van'
  const isPerOrder = vehicle?.commission_mode === 'per_order'

  useEffect(() => {
    supabase.from('vehicle_routes').select('id, origin, origin_ur, destination, destination_ur, return_departure_time, fare_per_seat_pkr, vehicle_id, fare_mode').eq('id', routeId).single().then(async ({ data: r }) => {
      setRoute(r)
      if (r) {
        const [{ data: v }, { data: st }] = await Promise.all([
          supabase.from('vehicles').select('id, owner_name, vehicle_type, total_seats, commission_mode, category_id, is_sleeper').eq('id', r.vehicle_id).single(),
          supabase.from('route_stops').select('id, label, label_ur, stop_order, lat, lng').eq('route_id', r.id).order('stop_order'),
        ])
        setVehicle(v)
        setStops(st ?? [])
        if (v?.category_id) {
          const { data: vc } = await supabase.from('vehicle_categories').select('vehicle_kind').eq('id', v.category_id).single()
          setVehicleKind(vc?.vehicle_kind ?? null)
        }
      }
      setLoading(false)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId])

  useEffect(() => {
    supabase.rpc('return_seats_available', { p_route_id: routeId, p_travel_date: travelDate }).then(({ data }) => setAvailable(data as number))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId, travelDate])

  useEffect(() => {
    if (!isSeatNumbered) { setTakenSeats([]); return }
    supabase.rpc('route_seat_status', { p_route_id: routeId, p_travel_date: travelDate, p_direction: 'return' }).then(({ data }) => setTakenSeats((data as number[]) ?? []))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routeId, travelDate, isSeatNumbered])

  // Real bug found 2026-12-22: this estimate always quoted the full
  // fare regardless of which stop was picked, even though
  // book_standalone_return_seat already charges less for a shorter
  // board stop (v_forward_fraction = 1 - route_fraction_remaining(...)
  // in that RPC) -- so the actual charge was already correct, but the
  // quote shown before booking wasn't, and didn't match it. Mirrors the
  // server's own formula for the fare_mode it applies to; terminal_zone
  // routes use a separate per-city-zone fare table server-side that
  // this sheet doesn't have the city data to preview yet, so those
  // still show the flat per-seat fare here (unchanged, still correct
  // for that fare mode at the search-results level).
  const [segmentFraction, setSegmentFraction] = useState(1)
  useEffect(() => {
    if (!route || route.fare_mode === 'terminal_zone' || !boardStopId) { setSegmentFraction(1); return }
    const boardStop = stops.find((s) => s.id === boardStopId)
    if (!boardStop || boardStop.lat == null || boardStop.lng == null) { setSegmentFraction(1); return }
    supabase.rpc('route_fraction_remaining', { p_route_id: route.id, p_lat: boardStop.lat, p_lng: boardStop.lng }).then(({ data }) => {
      setSegmentFraction(1 - (data as number))
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [route?.id, route?.fare_mode, boardStopId, stops])

  const fare = route?.fare_per_seat_pkr ?? 0
  const total = fare * seatsWanted * segmentFraction

  const submit = async () => {
    if (!route) return
    if (!boardStopId) { toast.error(t('mv.pickBoardStopLabel')); return }
    if (isSeatNumbered && selectedSeats.length !== seatsWanted) { toast.error(t('mv.pickASeatError')); return }
    setSubmitting(true)
    const boardStop = stops.find((s) => s.id === boardStopId)
    // book_standalone_return_seat books exactly one seat per call (its
    // real original purpose: one rider grabbing one freed seat) — a
    // multi-seat pick here just calls it once per seat, same as
    // multiple independent riders would.
    type BookResult = { booking_id: string; ticket_no: string; total: number }
    let lastResult: BookResult | null = null
    const ticketNos: string[] = []
    for (let i = 0; i < seatsWanted; i++) {
      const { data, error } = await supabase.rpc('book_standalone_return_seat', {
        p_route_id: route.id, p_travel_date: travelDate, p_board_stop_id: boardStopId,
        p_method: isPerOrder ? 'direct' : null, p_proof_url: null,
        p_seat_number: isSeatNumbered ? selectedSeats[i] : null,
        p_passenger_name: passengerName.trim() || null, p_passenger_mobile: passengerMobile.trim() || null,
      })
      if (error) { setSubmitting(false); toast.error(friendlyError(error, undefined, isUrdu)); return }
      lastResult = data as BookResult
      ticketNos.push(lastResult.ticket_no)
    }
    setSubmitting(false)
    if (!lastResult) return
    toast.success(t(isGenuineReturn ? 'mv.returnSeatBookedToast' : 'mv.seatBookedToast').replace('{amount}', fmt(lastResult.total * seatsWanted)))
    setTicketView({
      bookingId: lastResult.booking_id, vehicleId: route.vehicle_id, ticketNo: ticketNos.join(' + '),
      origin: boardStop ? (isUrdu && boardStop.label_ur ? boardStop.label_ur : boardStop.label) : (isUrdu && route.destination_ur ? route.destination_ur : route.destination),
      destination: isUrdu && route.origin_ur ? route.origin_ur : route.origin,
      travelDate, departureTime: route.return_departure_time, seats: seatsWanted,
      seatNumbers: isSeatNumbered ? selectedSeats : null, amountPkr: lastResult.total * seatsWanted,
      paymentConfirmed: false, isPerOrder, passengerName: passengerName.trim() || null,
    })
    onBooked?.()
  }

  return (
    <MobilityBottomSheet title={t('mv.routeDetailsHeading')} onClose={onClose}>
      {/* shop-ink-theme dropped here too — same fix as RouteDetailPanel,
          this sheet is the return-leg twin of that same booking flow and
          had the identical coral/square leftover. */}
      <div dir={isUrdu ? 'rtl' : 'ltr'}>
        {loading || !route ? (
          <div className="py-10 text-center"><LoadingDots /></div>
        ) : (
          <>
            <h1 className="font-heading text-[18px] font-bold text-dp-primary">
              {isUrdu && route.destination_ur ? route.destination_ur : route.destination} → {isUrdu && route.origin_ur ? route.origin_ur : route.origin}
            </h1>
            {vehicle && <p className="font-sans text-[13px] text-dp-on-surface-variant mt-1">{vehicle.owner_name} · {vehicle.vehicle_type}</p>}
            <p className="font-sans text-[13px] text-dp-on-surface-variant mt-1 ltr-num">
              🕒 {route.return_departure_time ? route.return_departure_time.slice(0, 5) : t('mk.noFixedTime')} · {travelDate}
            </p>
            <p className="font-heading text-[20px] font-bold text-dp-secondary mt-2">{fmt(fare)} <span className="font-sans font-normal text-dp-on-surface-variant text-[13px]">{t('mk.perSeat')}</span></p>
            {isGenuineReturn && (
              <p className="font-sans text-[12px] text-dp-on-surface-variant bg-dp-secondary-container/30 rounded-lg px-3 py-2 mt-2">{t('mv.returnSeatHint')}</p>
            )}

            <div className="bg-white border border-dp-outline-variant rounded-lg p-4 mt-4">
              <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('mv.pickBoardStopLabel')}</label>
              <select value={boardStopId ?? ''} onChange={(e) => setBoardStopId(e.target.value || null)} className="input-field">
                <option value="">{t('mv.pickBoardStopLabel')}</option>
                {/* Real bug found live, 2026-12-22 (retest): this sheet
                    books the RETURN leg, which runs from the route's own
                    forward destination back to its forward origin -- so
                    boarding at the route's forward-origin stop (lowest
                    stop_order) means riding zero remaining distance,
                    which is exactly what made the fare show as Rs 0
                    (segmentFraction's 1 - route_fraction_remaining(...)
                    is ~0 there). Same fix as RouteDetailPanel.tsx's
                    board-stop filter, mirrored for this leg's direction:
                    exclude the lowest stop_order instead of the highest.
                    Second retest pass, same day: also sort descending --
                    `stops` comes back in forward travel order, but this
                    leg travels in the opposite direction, so the list
                    should read in the order the bus actually reaches
                    each stop on the way back, not the outbound order. */}
                {stops.filter((s) => s.stop_order > Math.min(...stops.map((x) => x.stop_order)))
                  .sort((a, b) => b.stop_order - a.stop_order)
                  .map((s) => <option key={s.id} value={s.id}>{isUrdu && s.label_ur ? s.label_ur : s.label}</option>)}
              </select>

              {available != null && (
                <p className="font-sans text-[11.5px] text-dp-on-surface-variant mt-2 ltr-num">{t(isGenuineReturn ? 'mv.returnSeatsOpenNote' : 'mv.seatsOpenNote').replace('{n}', String(available))}</p>
              )}

              {isSeatNumbered && vehicle && (
                <div className="mt-3">
                  <SeatPickerField totalSeats={vehicle.total_seats} takenSeatNumbers={takenSeats} seatsNeeded={seatsWanted} selected={selectedSeats} onChange={setSelectedSeats} isSleeper={vehicle.is_sleeper} />
                </div>
              )}

              <div className="mt-3">
                <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('mv.passengerOverrideLabel')}</label>
                <div className="flex gap-2">
                  <input value={passengerName} onChange={(e) => setPassengerName(e.target.value)} placeholder={t('mv.passengerOverrideNamePlaceholder')} className="flex-1 min-w-0 px-2.5 py-2 border border-dp-outline-variant rounded-lg font-sans text-[12.5px]" />
                  <input value={passengerMobile} onChange={(e) => setPassengerMobile(e.target.value)} placeholder={t('mv.passengerOverrideMobilePlaceholder')} className="w-[130px] shrink-0 px-2.5 py-2 border border-dp-outline-variant rounded-lg font-sans text-[12.5px] ltr-num" />
                </div>
              </div>
              <div className="flex items-center justify-between pt-3 mt-3 border-t border-dp-outline-variant">
                <p className="font-sans text-[14px] font-bold text-dp-on-surface">{t('mp.cartTotal')}</p>
                <p className="font-heading text-[19px] font-bold text-dp-secondary">{fmt(total)}</p>
              </div>

              {isPerOrder ? (
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant bg-dp-secondary-container/40 rounded-lg px-3 py-2.5 mt-4">{t('cm.payDirectlyNote')}</p>
              ) : (
                <p className="font-sans text-[11.5px] text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-3 py-2.5 mt-4">{t('mv.willNeedDriverConfirmNote')}</p>
              )}

              <button onClick={submit} disabled={submitting || !boardStopId || (isSeatNumbered && selectedSeats.length !== seatsWanted) || available === 0 || (route?.fare_mode !== 'terminal_zone' && total <= 0)}
                className="w-full mt-4 bg-dp-secondary text-white py-3 rounded-lg font-sans font-semibold active:scale-[0.98] cursor-pointer hover:bg-dp-primary transition-colors disabled:opacity-50 disabled:cursor-not-allowed">
                {submitting ? t('mp.placingBooking') : t(isGenuineReturn ? 'mv.bookReturnSeatBtn' : 'mv.bookSeatBtn')}
              </button>
              {available === 0 && <p className="font-sans text-[13px] text-dp-error mt-3">{t(isGenuineReturn ? 'mv.noReturnSeatsYetHint' : 'mv.noSeatsYetHint')}</p>}
            </div>
          </>
        )}
      </div>
      {ticketView && <RideTicketSheet info={ticketView} onClose={() => { setTicketView(null); onClose() }} />}
    </MobilityBottomSheet>
  )
}
