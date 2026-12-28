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
import { Bus, Search, Users, ArrowRightLeft, Loader2, CircleAlert } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { today, pktNowTimeHHMM } from '@/lib/dateRangePresets'
import { formatUrduTime12 } from '@/lib/urduFormat'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { useFormValidationFocus } from '@/lib/useFormValidationFocus'

interface RouteRow {
  id: string; origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  fare_per_seat_pkr: number | null; departure_time: string | null; service_class: string | null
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
  const [fromCity, setFromCity] = useState('')
  const [toCity, setToCity] = useState('')
  const [date, setDate] = useState(today())
  const [searched, setSearched] = useState(false)
  const [seatsByRoute, setSeatsByRoute] = useState<Record<string, number>>({})
  const [seatsLoading, setSeatsLoading] = useState(false)
  const fromRef = useRef<HTMLSelectElement>(null)
  const toRef = useRef<HTMLSelectElement>(null)
  const { flaggedMessage, validateAndFocus, clearFlag } = useFormValidationFocus()

  useEffect(() => {
    supabase.from('vehicle_routes')
      .select('id, origin, origin_ur, destination, destination_ur, fare_per_seat_pkr:route_headline_fare_per_seat, departure_time, service_class')
      .eq('is_active', true).order('departure_time')
      .then(({ data }) => { setRoutes((data ?? []) as RouteRow[]); setLoading(false) })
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

  const results = useMemo(() => {
    if (!searched) return []
    return routes.filter((r) => r.origin.trim().toLowerCase() === fromCity && r.destination.trim().toLowerCase() === toCity && !isDeparted(r))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routes, searched, fromCity, toCity, date])

  const search = async () => {
    if (date < today()) setDate(today())
    setSearched(true)
    setSeatsLoading(true)
    const entries = await Promise.all(
      routes
        .filter((r) => r.origin.trim().toLowerCase() === fromCity && r.destination.trim().toLowerCase() === toCity && !isDeparted(r))
        .map(async (r) => {
          const { data } = await supabase.rpc('route_seats_available', { p_route_id: r.id, p_travel_date: date })
          return [r.id, (data as number | null) ?? 0] as const
        })
    )
    setSeatsLoading(false)
    setSeatsByRoute(Object.fromEntries(entries))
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
        <input type="date" value={date} onChange={(e) => setDate(e.target.value)} min={today()} className="input-field ltr-num" />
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
          {results.length === 0 ? (
            <p className="font-sans text-[13.5px] text-dp-on-surface-variant text-center py-8">{t('pt.noRoutesFoundHint')}</p>
          ) : (
            results.map((r) => (
              <div key={r.id} className="bg-white border border-dp-outline-variant rounded-xl p-3.5 flex items-center justify-between gap-3">
                <div className="min-w-0">
                  <p className="font-sans text-[14px] font-bold text-dp-on-surface truncate"><RouteLabel from={nm(r.origin, r.origin_ur)} to={nm(r.destination, r.destination_ur)} /></p>
                  <p className="font-sans text-[12px] text-dp-on-surface-variant ltr-num">
                    {fmtTime(r.departure_time, isUrdu) ?? '—'}{r.fare_per_seat_pkr != null ? ` · ₨${fmt(r.fare_per_seat_pkr)}` : ''}
                  </p>
                  <p className="font-sans text-[11.5px] text-dp-on-surface-variant flex items-center gap-1 mt-0.5">
                    <Users size={11} /> {seatsLoading ? <Loader2 size={11} className="animate-spin" /> : `${seatsByRoute[r.id] ?? 0} ${t('bus.seatsLeft')}`}
                  </p>
                </div>
                <button onClick={() => bookRoute(r.id)} className="shrink-0 px-3.5 py-2 bg-dp-primary text-white rounded-lg font-sans text-[12px] font-bold cursor-pointer">
                  {t('pt.bookBtn')}
                </button>
              </div>
            ))
          )}
        </div>
      )}
    </div>
  )
}
