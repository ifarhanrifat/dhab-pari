'use client'

// F8, Dec 27 fix order: "Terminal pages (address, map pin, phone,
// hours) linked from results and ticket." Same no-login public-page
// convention as /transport/track (F2, already shipped) -- backed by
// public_terminal_detail (1279), the public-read equivalent of
// fleet_company_profile()'s own counters[] (which is gated to the
// fleet's own owner/fleet_manager and can't be used here).

import { useEffect, useState } from 'react'
import { useParams, useRouter } from 'next/navigation'
import { MapPin, Phone, Clock, Building2, Ticket } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { formatUrduTime12 } from '@/lib/urduFormat'
import { today as pktToday } from '@/lib/dateRangePresets'

interface TerminalDetail {
  id: string; city: string; city_ur: string | null; name: string | null; name_ur: string | null
  address: string | null; address_ur: string | null; phone: string | null; opening_hours: string | null
  lat: number | null; lng: number | null
  fleet_name: string | null; fleet_name_ur: string | null; fleet_logo_url: string | null
}
interface Departure { route_id: string; direction: 'outbound' | 'return'; time: string; destination: string; destination_ur: string | null; seats_available: number }

// Plain coordinate query when we have real lat/lng (a sharper pin than
// a name+address text search) -- same no-API-key technique
// ManualTicketDocument.tsx's own mapUrl already uses for a pickup pin.
function mapsCoordUrl(lat: number, lng: number) { return `https://www.google.com/maps?q=${lat},${lng}` }
function mapsSearchUrl(name: string, location: string) { return `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(`${name} ${location}`)}` }

// Same as /transport/track's own copy — this page's "raw HH:mm:ss"
// departure times need the identical no-seconds + Urdu period-word
// treatment, not shared since it's one five-line pure function.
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

export default function TerminalPage() {
  const { counterId } = useParams<{ counterId: string }>()
  const { t, isUrdu } = useLocale()
  const router = useRouter()
  const supabase = createClient()
  const [data, setData] = useState<TerminalDetail | null>(null)
  const [notFound, setNotFound] = useState(false)
  const [departures, setDepartures] = useState<Departure[] | null>(null)
  const nm = (en: string | null, ur: string | null) => (isUrdu && ur ? ur : (en ?? ur ?? ''))

  useEffect(() => {
    if (!counterId) return
    supabase.rpc('public_terminal_detail', { p_counter_id: counterId }).then(({ data: d }) => {
      if (!d) { setNotFound(true); return }
      setData(d as TerminalDetail)
    })
    supabase.rpc('public_terminal_departures', { p_counter_id: counterId }).then(({ data: d }) => setDepartures((d as Departure[] | null) ?? []))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [counterId])

  // Same auth-check-then-route pattern /transport's own bookRoute uses
  // (Part J, Dec 28: a signed-in visitor shouldn't be bounced through
  // login a second time) — today's date, since this list is already
  // scoped to today's departures only.
  const book = async (routeId: string) => {
    // A3, Dec 29 fix order: this was my own raw new Date().toISOString()
    // from the 1333 commit -- same UTC-instant-vs-PKT bug as everywhere
    // else in this sweep.
    const next = `/portal/marketplace/buses?open=${routeId}&date=${encodeURIComponent(pktToday())}`
    const { data: u } = await supabase.auth.getUser()
    router.push(u.user ? next : `/portal/login?next=${encodeURIComponent(next)}`)
  }

  if (notFound) {
    return <div className="max-w-2xl mx-auto px-4 py-8 text-center font-sans text-[13.5px] text-dp-on-surface-variant">{t('tt.notFound')}</div>
  }
  if (!data) {
    return <div className="max-w-2xl mx-auto px-4 py-8 text-center font-sans text-[13.5px] text-dp-on-surface-variant">{t('action.loading')}</div>
  }

  const terminalName = nm(data.name, data.name_ur) || nm(data.city, data.city_ur)
  const address = nm(data.address, data.address_ur)
  const mapUrl = data.lat != null && data.lng != null
    ? mapsCoordUrl(data.lat, data.lng)
    : address ? mapsSearchUrl(terminalName, address) : null

  return (
    // Dec 29 live finding: counter screens "share these sizes" with
    // departures/drive but were never opted into the .tr-shell
    // scoping hook -- tr-shell carries no styles of its own, this
    // only changes which size/line-height table applies.
    <div className="tr-shell max-w-2xl mx-auto px-4 py-8" dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="flex items-center gap-2.5 mb-5">
        {data.fleet_logo_url ? (
          <img src={data.fleet_logo_url} alt="" className="w-10 h-10 rounded-lg object-cover shrink-0" />
        ) : (
          <span className="w-10 h-10 rounded-lg bg-dp-secondary-container/40 flex items-center justify-center shrink-0"><Building2 size={18} className="text-dp-secondary" /></span>
        )}
        <div className="min-w-0">
          <p className="font-sans text-[11px] text-dp-on-surface-variant truncate"><bdi>{nm(data.fleet_name, data.fleet_name_ur)}</bdi></p>
          <h1 className="font-heading text-[19px] font-bold text-dp-primary truncate"><bdi>{terminalName}</bdi></h1>
        </div>
      </div>

      <div className="bg-white border border-dp-outline-variant rounded-xl p-4 flex flex-col gap-3">
        {address && (
          <div className="flex items-start gap-2.5">
            <MapPin size={17} className="text-dp-secondary shrink-0 mt-0.5" />
            <p className="font-sans text-[13.5px] text-dp-on-surface"><bdi>{address}</bdi></p>
          </div>
        )}
        {data.phone && (
          <div className="flex items-center gap-2.5">
            <Phone size={17} className="text-dp-secondary shrink-0" />
            <a href={`tel:${data.phone}`} className="font-sans text-[13.5px] font-semibold text-dp-secondary ltr-num">{data.phone}</a>
          </div>
        )}
        {data.opening_hours && (
          <div className="flex items-center gap-2.5">
            <Clock size={17} className="text-dp-secondary shrink-0" />
            <p className="font-sans text-[13.5px] text-dp-on-surface"><bdi>{data.opening_hours}</bdi></p>
          </div>
        )}
        {mapUrl && (
          <a href={mapUrl} target="_blank" rel="noopener noreferrer"
            className="mt-1 flex items-center justify-center gap-1.5 px-4 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[13px] font-bold">
            <MapPin size={14} /> {t('tt.openInMapsBtn')}
          </a>
        )}
      </div>

      {departures && (
        <div className="bg-white border border-dp-outline-variant rounded-xl p-4 mt-4">
          <h2 className="font-sans text-[14px] font-bold text-dp-primary mb-3">{t('tt.todaysDeparturesHeading')}</h2>
          {departures.length === 0 ? (
            <p className="font-sans text-[12.5px] text-dp-on-surface-variant text-center py-3">{t('mv.noDeparturesTodayHint')}</p>
          ) : (
            <div className="flex flex-col divide-y divide-dp-outline-variant/60">
              {departures.map((d) => (
                <div key={`${d.route_id}_${d.direction}`} className="flex items-center justify-between gap-2 py-2.5">
                  <div className="min-w-0">
                    <p className="font-bold text-[13.5px] text-dp-on-surface ltr-num" dir="auto">{fmtTime(d.time, isUrdu)}</p>
                    <p className="font-sans text-[12.5px] text-dp-on-surface-variant truncate"><bdi>{nm(d.destination, d.destination_ur)}</bdi>{d.direction === 'return' ? ` · ${t('tt.returnLegTag')}` : ''}</p>
                  </div>
                  <div className="flex items-center gap-2 shrink-0">
                    <span className="font-sans text-[11px] text-dp-on-surface-variant ltr-num" dir="auto">{t(d.seats_available === 1 ? 'mv.seatsAvailLabelSingular' : 'mv.seatsAvailLabel').replace('{n}', String(d.seats_available))}</span>
                    <button onClick={() => book(d.route_id)} disabled={d.seats_available <= 0}
                      className="flex items-center gap-1 px-3 py-1.5 rounded-lg bg-dp-secondary disabled:bg-dp-secondary/40 text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:cursor-not-allowed">
                      <Ticket size={12} /> {t('tt.bookBtn')}
                    </button>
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
