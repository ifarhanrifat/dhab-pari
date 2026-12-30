'use client'

// Plan 4 item 4.1, Dec 24 review: "Search buses without signing in."
// Riders had to sign in before seeing a single bus, the logged-in
// Travel home screen had no bus tile at all (searched only the local
// carpooling/adda cities), and /transport itself 404'd. vehicle_routes
// already has a public_read RLS policy for anon — this reuses that
// same table and the same from/to matching logic buses/page.tsx
// already has, just the search half, not the full booking UI. Picking
// a specific result deep-links into that existing page's own
// `?open=<routeId>` mechanism (already wired there for cross-tenant/
// public-site links) via the login screen's `next` redirect — sign-in
// is asked for only once a rider picks a seat, not before searching.

import { useEffect, useMemo, useRef, useState } from 'react'
import { useRouter } from 'next/navigation'
import { Bus, Search, Users, ArrowRightLeft, Loader2, CircleAlert, Clock } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { today, pktNowTimeHHMM } from '@/lib/dateRangePresets'
import { formatUrduTime12, formatMinutesDuration } from '@/lib/urduFormat'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { useFormValidationFocus } from '@/lib/useFormValidationFocus'
import { DateChips } from '@/components/ui/DateChips'
import { Chip, ChipRow } from '@/components/ui/Chip'

interface PublicTripOffer {
  id: string; vehicle_type: string; vehicle_number: string | null; company_name: string | null; company_name_ur: string | null
  departure_time_estimate: string | null; seats_available: number; listed_fare_per_seat_pkr: number
}
interface RouteRow {
  id: string; origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  fare_per_seat_pkr: number | null; departure_time: string | null; service_class: string | null
  route_duration_min: number | null
  company_name?: string | null; company_name_ur?: string | null
}
// B7, Dec 29 fix order: cards showed no duration/arrival -- same
// cross-midnight day-overflow bug as buses/page.tsx's own arrivalLabel
// (B5), tracked explicitly here instead of silently modulo-ing it away.
function arrivalAndDuration(departureTime: string | null, durationMin: number | null, isUrdu: boolean, t: (key: string, fallback?: string) => string): { arrival: string; duration: string } | null {
  if (!departureTime || durationMin == null) return null
  const [h, m] = departureTime.split(':').map(Number)
  const totalMinutesFromMidnight = h * 60 + m + Math.round(durationMin)
  const dayOffset = Math.floor(totalMinutesFromMidnight / (24 * 60))
  const total = totalMinutesFromMidnight % (24 * 60)
  const arrivalTime = `${String(Math.floor(total / 60)).padStart(2, '0')}:${String(total % 60).padStart(2, '0')}:00`
  const arrival = (fmtTime(arrivalTime, isUrdu) ?? '—') + (dayOffset > 0 ? (isUrdu ? ` +${dayOffset} دن` : ` (+${dayOffset}d)`) : '')
  // Dec 29 second retest item 7: "24h 0m" showed on every card
  // regardless of locale -- formatMinutesDuration already gives the
  // right word per locale (buses/page.tsx's own card uses it too).
  const duration = formatMinutesDuration(durationMin, t)
  return { arrival, duration }
}

function fmt(n: number) { return Number(n).toLocaleString(undefined, { maximumFractionDigits: 0 }) }
// Section 4, Dec 28 design pass: this rider-facing search result showed
// the raw time-column string ("08:00:00"), seconds included.
function fmtTimeEn(t: string | null) {
  if (!t) return null
  const [h, m] = t.split(':')
  const hour = Number(h)
  const ampm = hour >= 12 ? 'PM' : 'AM'
  const h12 = hour % 12 === 0 ? 12 : hour % 12
  return `${h12}:${m} ${ampm}`
}
function fmtTime(t: string | null, isUrdu: boolean) {
  if (!t) return null
  return isUrdu ? formatUrduTime12(t) : fmtTimeEn(t)
}

export default function PublicTransportSearchPage() {
  const { t, isUrdu } = useLocale()
  const router = useRouter()
  const supabase = createClient()

  const [routes, setRoutes] = useState<RouteRow[]>([])
  const [loading, setLoading] = useState(true)
  // Dec 29 second retest item 4: route_sale_blocked_by_company_profile
  // (1357/1360) only showed up once a rider tapped through to the
  // route panel -- bulk-fetched here (1363) so the card itself can
  // hide the Book button before that happens.
  const [blockedByRoute, setBlockedByRoute] = useState<Record<string, boolean>>({})
  const [fromCity, setFromCity] = useState('')
  const [toCity, setToCity] = useState('')
  const [date, setDate] = useState(today())
  const [searched, setSearched] = useState(false)
  const [seatsByRoute, setSeatsByRoute] = useState<Record<string, number>>({})
  // Order 1 item 1.6: same running-bus signal buses/page.tsx uses,
  // batched the same way (routes_running_now, 1370) -- a departed
  // route the driver has actually started, with seats still open,
  // stays in the results here too instead of being filtered out.
  const [runningByRouteId, setRunningByRouteId] = useState<Record<string, { has_active_run: boolean; minutes_since_departure: number | null; seats_available: number | null }>>({})
  const [carOffers, setCarOffers] = useState<PublicTripOffer[]>([])
  const [seatsLoading, setSeatsLoading] = useState(false)
  const fromRef = useRef<HTMLSelectElement>(null)
  const toRef = useRef<HTMLSelectElement>(null)
  const { flaggedMessage, validateAndFocus, clearFlag } = useFormValidationFocus()

  useEffect(() => {
    supabase.from('vehicle_routes')
      .select('id, origin, origin_ur, destination, destination_ur, fare_per_seat_pkr:route_headline_fare_per_seat, departure_time, service_class, route_duration_min')
      .eq('is_active', true).order('departure_time')
      .then(async ({ data }) => {
        const rows = (data ?? []) as RouteRow[]
        // B7, Dec 29 fix order: vehicles/fleets have no anon SELECT RLS
        // policy at all, so a direct embed from here would silently come
        // back empty -- public_route_companies (1344, not yet applied)
        // is a curated, non-financial RPC for exactly this.
        if (rows.length) {
          const { data: companies } = await supabase.rpc('public_route_companies', { p_route_ids: rows.map((r) => r.id) })
          const byId = new Map(((companies ?? []) as { route_id: string; company_name: string | null; company_name_ur: string | null }[]).map((c) => [c.route_id, c]))
          for (const r of rows) { const c = byId.get(r.id); r.company_name = c?.company_name ?? null; r.company_name_ur = c?.company_name_ur ?? null }
          const { data: blocked } = await supabase.rpc('route_sale_blocked_by_company_profile_bulk', { p_route_ids: rows.map((r) => r.id) })
          setBlockedByRoute(Object.fromEntries(((blocked ?? []) as { route_id: string; blocked: boolean }[]).map((b) => [b.route_id, b.blocked])))
        }
        setRoutes(rows)
        setLoading(false)
      })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  const nm = (en: string, ur: string | null) => (isUrdu && ur ? ur : en)

  const cityOptions = useMemo(() => {
    const seen = new Map<string, string>()
    for (const r of routes) { seen.set(r.origin.trim().toLowerCase(), nm(r.origin, r.origin_ur)); seen.set(r.destination.trim().toLowerCase(), nm(r.destination, r.destination_ur)) }
    return Array.from(seen.entries()).map(([key, label]) => ({ key, label })).sort((a, b) => a.label.localeCompare(b.label))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routes, isUrdu])

  const isDeparted = (r: RouteRow) => date === today() && !!r.departure_time && r.departure_time <= pktNowTimeHHMM()
  const isCatchable = (r: RouteRow) => isDeparted(r) && !!runningByRouteId[r.id]?.has_active_run && (runningByRouteId[r.id]?.seats_available ?? 0) > 0

  // B7, Dec 29 fix order: "no operator filter" -- chips above the
  // results, never grouped blocks per company; the list itself stays
  // flat and sorted by departure_time (already true, the query above
  // orders by it server-side).
  const [operator, setOperator] = useState<string | null>(null)
  const preOperatorResults = useMemo(() => {
    if (!searched) return []
    return routes.filter((r) => r.origin.trim().toLowerCase() === fromCity && r.destination.trim().toLowerCase() === toCity && (!isDeparted(r) || isCatchable(r)))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routes, searched, fromCity, toCity, date, runningByRouteId])
  const operatorOptions = useMemo(() => {
    const seen = new Map<string, string>()
    for (const r of preOperatorResults) { if (r.company_name) seen.set(r.company_name, nm(r.company_name, r.company_name_ur ?? null)) }
    return Array.from(seen.entries()).map(([key, label]) => ({ key, label })).sort((a, b) => a.label.localeCompare(b.label))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [preOperatorResults, isUrdu])
  const results = useMemo(() => preOperatorResults.filter((r) => !operator || r.company_name === operator), [preOperatorResults, operator])

  const search = async () => {
    if (date < today()) setDate(today())
    setSearched(true)
    setOperator(null)
    setSeatsLoading(true)
    const matching = routes.filter((r) => r.origin.trim().toLowerCase() === fromCity && r.destination.trim().toLowerCase() === toCity)
    // Order 1 item 1.6: fetched once per search, same batched signal
    // buses/page.tsx uses, so a route the driver already started stays
    // visible (with its own live chip) instead of silently dropping out.
    const runningMap: Record<string, { has_active_run: boolean; minutes_since_departure: number | null; seats_available: number | null }> = {}
    if (date === today() && matching.length > 0) {
      const { data } = await supabase.rpc('routes_running_now', { p_route_ids: matching.map((r) => r.id) })
      for (const row of (data ?? []) as { route_id: string; has_active_run: boolean; minutes_since_departure: number | null; seats_available: number | null }[]) runningMap[row.route_id] = row
    }
    setRunningByRouteId(runningMap)
    const isCatchableNow = (r: RouteRow) => isDeparted(r) && !!runningMap[r.id]?.has_active_run && (runningMap[r.id]?.seats_available ?? 0) > 0
    const entries = await Promise.all(
      matching
        .filter((r) => !isDeparted(r) || isCatchableNow(r))
        .map(async (r) => {
          const { data } = await supabase.rpc('route_seats_available', { p_route_id: r.id, p_travel_date: date })
          return [r.id, (data as number | null) ?? 0] as const
        })
    )
    setSeatsLoading(false)
    setSeatsByRoute(Object.fromEntries(entries))
    // Order 1 item 2.5: same "cars sharing this route" section
    // buses/page.tsx now shows, read-only here -- exact origin/
    // destination/date match via public_open_trip_offers (1371, not
    // anon-grantable browse_open_trip_offers is destination-only).
    const { data: offers } = await supabase.rpc('public_open_trip_offers', { p_origin: fromCity, p_destination: toCity, p_travel_date: date })
    setCarOffers((offers ?? []) as PublicTripOffer[])
  }

  const bookRoute = async (routeId: string) => {
    // G5, Dec 27 fix order: carries the date the rider already picked
    // here through to the seat panel, instead of landing them there
    // with no date selected at all.
    const next = `/portal/marketplace/buses?open=${routeId}&date=${encodeURIComponent(date)}`
    // Part J, overnight order Dec 28 (B3, single booking flow): /transport
    // always bounced a pick through /portal/login, even for a visitor who
    // already has a session (the portal nav's own "Bus Tickets" entry
    // links straight to marketplace/buses -- /transport is reached
    // separately, pre-login, so a signed-in visitor landing here from a
    // bookmark or shared link had to sign in a second time for no
    // reason). portal/login itself has no auth-check-on-mount redirect,
    // so this has to be handled at the source.
    const { data } = await supabase.auth.getUser()
    router.push(data.user ? next : `/portal/login?next=${encodeURIComponent(next)}`)
  }

  // Order 1 item 2.5: same sign-in-then-deep-link pattern as bookRoute
  // above, for a car trip offer instead -- buses/page.tsx's own
  // ?openTrip= (1370 commit) resolves it once `trips` loads there.
  const bookTrip = async (tripId: string) => {
    const next = `/portal/marketplace/buses?openTrip=${tripId}`
    const { data } = await supabase.auth.getUser()
    router.push(data.user ? next : `/portal/login?next=${encodeURIComponent(next)}`)
  }


  if (loading) return <div className="max-w-2xl mx-auto px-4 py-16 text-center"><LoadingDots /></div>

  return (
    <div className="max-w-2xl mx-auto px-4 py-8">
      <h1 className="font-heading text-[22px] font-bold text-dp-primary flex items-center gap-2 mb-1"><Bus size={22} /> {t('pt.pageTitle')}</h1>
      <p className="font-sans text-[13.5px] text-dp-on-surface-variant mb-5">{t('pt.pageSubtitle')}</p>

      <div className="bg-white border border-dp-outline-variant rounded-xl p-4 flex flex-col gap-2.5">
        <div className="flex items-center gap-2">
          <select ref={fromRef} value={fromCity} onChange={(e) => { setFromCity(e.target.value); clearFlag() }} className="input-field flex-1">
            <option value="">{t('pt.fromPlaceholder')}</option>
            {cityOptions.map((c) => <option key={c.key} value={c.key}>{c.label}</option>)}
          </select>
          <button type="button" aria-label={t('bus.swapCitiesAlt')} onClick={() => { const a = fromCity; setFromCity(toCity); setToCity(a) }}
            className="shrink-0 w-9 h-9 rounded-full border border-dp-outline-variant flex items-center justify-center cursor-pointer">
            <ArrowRightLeft size={14} />
          </button>
          <select ref={toRef} value={toCity} onChange={(e) => { setToCity(e.target.value); clearFlag() }} className="input-field flex-1">
            <option value="">{t('pt.toPlaceholder')}</option>
            {cityOptions.map((c) => <option key={c.key} value={c.key}>{c.label}</option>)}
          </select>
        </div>
        {/* B7, Dec 29 fix order: "US date '12/29/2026', no آج/کل chips"
            -- the raw native <input type="date"> rendered in whatever
            format the browser/OS locale picked (MM/DD/YYYY here), with
            no quick-pick chips at all. DateChips (src/components/ui/
            DateChips.tsx) was already built for exactly this during the
            Dec 28 design pass but never actually wired into a real
            screen anywhere -- only used in the dev/design preview page. */}
        <DateChips value={date} onChange={setDate} />
        {flaggedMessage && (
          <span className="flex items-center gap-1 font-sans text-[12.5px]" style={{ color: '#B91C1C' }}>
            <CircleAlert size={13} strokeWidth={2} /> {flaggedMessage}
          </span>
        )}
        {/* D1.2, design order section 2.5: the main action never greys out
            for a missing field -- it stays brand-colored and validates on
            tap instead, scrolling to and flagging whichever select is the
            problem. Only disabled while the search itself is in flight. */}
        <button
          onClick={() => {
            if (!validateAndFocus([
              { ref: fromRef, valid: !!fromCity, message: t('pt.chooseFromCityError') },
              { ref: toRef, valid: !!toCity, message: t('pt.chooseToCityError') },
              { ref: toRef, valid: fromCity === '' || toCity === '' || fromCity !== toCity, message: t('pt.sameCityError') },
            ])) return
            search()
          }}
          disabled={seatsLoading}
          className="flex items-center justify-center gap-1.5 px-4 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[13px] font-bold cursor-pointer disabled:cursor-not-allowed disabled:opacity-70"
        >
          {seatsLoading ? <Loader2 size={14} className="animate-spin" /> : <Search size={14} />} {t('pt.searchBtn')}
        </button>
      </div>

      {searched && (
        <div className="mt-5 flex flex-col gap-2.5">
          {/* B7, Dec 29 fix order: operator filter chips above the flat
              results list -- not grouped into per-company blocks. Only
              worth showing once there's more than one operator to pick
              between. */}
          {operatorOptions.length > 1 && (
            <ChipRow className="mb-1">
              <Chip selected={!operator} onClick={() => setOperator(null)}>{t('pt.allOperatorsChip')}</Chip>
              {operatorOptions.map((o) => <Chip key={o.key} selected={operator === o.key} onClick={() => setOperator(o.key)}>{o.label}</Chip>)}
            </ChipRow>
          )}
          {results.length === 0 && carOffers.length === 0 ? (
            <p className="font-sans text-[13.5px] text-dp-on-surface-variant text-center py-8">{t('pt.noRoutesFoundHint')}</p>
          ) : (
            results.map((r) => {
              const ad = arrivalAndDuration(r.departure_time, r.route_duration_min, isUrdu, t)
              const catchable = isCatchable(r)
              const running = runningByRouteId[r.id]
              return (
                <div key={r.id} className={`border rounded-xl p-3.5 flex items-center justify-between gap-3 ${catchable ? 'bg-amber-50 border-amber-200' : 'bg-white border-dp-outline-variant'}`}>
                  <div className="min-w-0">
                    {r.company_name && <p className="font-sans text-[11px] font-bold text-dp-secondary truncate"><bdi>{nm(r.company_name, r.company_name_ur ?? null)}</bdi>{r.service_class ? ` · ${t(`mv.serviceClass.${r.service_class}`)}` : ''}</p>}
                    <p className="font-sans text-[14px] font-bold text-dp-on-surface truncate"><RouteLabel from={nm(r.origin, r.origin_ur)} to={nm(r.destination, r.destination_ur)} /></p>
                    {catchable ? (
                      <p className="font-sans text-[11.5px] font-bold text-amber-700">
                        {t('bus.liveNowChip').replace('{n}', String(running?.minutes_since_departure ?? 0)).replace('{m}', String(running?.seats_available ?? 0))}
                      </p>
                    ) : (
                      <p className="font-sans text-[12px] text-dp-on-surface-variant ltr-num">
                        {fmtTime(r.departure_time, isUrdu) ?? '—'}{r.fare_per_seat_pkr != null ? ` · ₨${fmt(r.fare_per_seat_pkr)}` : ''}
                      </p>
                    )}
                    {ad && !catchable && (
                      <p className="font-sans text-[11px] text-dp-on-surface-variant flex items-center gap-1 mt-0.5">
                        <Clock size={10} /> {t('pt.arrivesLabel')} <bdi dir="ltr" className="ltr-num">{ad.arrival} · {ad.duration}</bdi>
                      </p>
                    )}
                    {!catchable && (
                      <p className="font-sans text-[11.5px] text-dp-on-surface-variant flex items-center gap-1 mt-0.5">
                        <Users size={11} /> {seatsLoading ? <Loader2 size={11} className="animate-spin" /> : `${seatsByRoute[r.id] ?? 0} ${t('bus.seatsLeft')}`}
                      </p>
                    )}
                  </div>
                  {blockedByRoute[r.id] ? (
                    <p className="shrink-0 font-sans text-[11px] text-dp-error text-right max-w-[90px]">{t('mv.companyProfileBlockedHint')}</p>
                  ) : (
                    <button onClick={() => bookRoute(r.id)} className={`shrink-0 px-3.5 py-2 rounded-lg font-sans text-[12px] font-bold cursor-pointer ${catchable ? 'bg-amber-600 text-white' : 'bg-dp-primary text-white'}`}>
                      {catchable ? t('bus.catchFromStopBtn') : t('pt.bookBtn')}
                    </button>
                  )}
                </div>
              )
            })
          )}
          {/* Order 1 item 2.5: read-only here (no in-place booking without
              a session) -- same "no bus found" framing buses/page.tsx uses
              when it's the only thing in the results. */}
          {carOffers.length > 0 && (
            <div className="flex flex-col gap-2.5 mt-1">
              {results.length === 0 && <p className="font-sans text-[12.5px] font-semibold text-[#7c3aed]">{t('bus.noBusesCarsHint')}</p>}
              <p className="font-sans text-[12.5px] font-bold text-dp-on-surface">{t('bus.carsSectionHeading')}</p>
              {carOffers.map((o) => (
                <div key={o.id} className="bg-white border border-dashed border-[#94a3b8] rounded-xl p-3.5 flex items-center justify-between gap-3">
                  <div className="min-w-0">
                    <p className="font-sans text-[11px] font-bold text-[#7c3aed] truncate">{o.vehicle_type}{o.vehicle_number ? ` · ${o.vehicle_number}` : ''}</p>
                    <p className="font-sans text-[13px] font-bold text-dp-on-surface truncate"><bdi>{nm(o.company_name ?? '', o.company_name_ur)}</bdi></p>
                    <p className="font-sans text-[11.5px] text-dp-on-surface-variant flex items-center gap-1 mt-0.5">
                      <bdi dir="ltr" className="ltr-num">{fmtTime(o.departure_time_estimate, isUrdu) ?? '—'}</bdi> · <Users size={11} /> <bdi dir="ltr" className="ltr-num">{o.seats_available}</bdi> {t('bus.seatsLeft')}
                    </p>
                  </div>
                  <div className="text-end shrink-0 flex flex-col items-end gap-1">
                    <p className="font-sans text-[14px] font-black text-[#14532d] ltr-num">₨{fmt(o.listed_fare_per_seat_pkr)}</p>
                    <button onClick={() => bookTrip(o.id)} className="px-3.5 py-2 bg-dp-primary text-white rounded-lg font-sans text-[12px] font-bold cursor-pointer">{t('pt.bookBtn')}</button>
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
      )}
    </div>
  )
}
