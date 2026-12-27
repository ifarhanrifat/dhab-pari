'use client'

// F8, Dec 27 fix order: "Terminal pages (address, map pin, phone,
// hours) linked from results and ticket." Same no-login public-page
// convention as /transport/track (F2, already shipped) -- backed by
// public_terminal_detail (1279), the public-read equivalent of
// fleet_company_profile()'s own counters[] (which is gated to the
// fleet's own owner/fleet_manager and can't be used here).

import { useEffect, useState } from 'react'
import { useParams } from 'next/navigation'
import { MapPin, Phone, Clock, Building2 } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'

interface TerminalDetail {
  id: string; city: string; city_ur: string | null; name: string | null; name_ur: string | null
  address: string | null; address_ur: string | null; phone: string | null; opening_hours: string | null
  lat: number | null; lng: number | null
  fleet_name: string | null; fleet_name_ur: string | null; fleet_logo_url: string | null
}

// Plain coordinate query when we have real lat/lng (a sharper pin than
// a name+address text search) -- same no-API-key technique
// ManualTicketDocument.tsx's own mapUrl already uses for a pickup pin.
function mapsCoordUrl(lat: number, lng: number) { return `https://www.google.com/maps?q=${lat},${lng}` }
function mapsSearchUrl(name: string, location: string) { return `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(`${name} ${location}`)}` }

export default function TerminalPage() {
  const { counterId } = useParams<{ counterId: string }>()
  const { t, isUrdu } = useLocale()
  const supabase = createClient()
  const [data, setData] = useState<TerminalDetail | null>(null)
  const [notFound, setNotFound] = useState(false)
  const nm = (en: string | null, ur: string | null) => (isUrdu && ur ? ur : (en ?? ur ?? ''))

  useEffect(() => {
    if (!counterId) return
    supabase.rpc('public_terminal_detail', { p_counter_id: counterId }).then(({ data: d }) => {
      if (!d) { setNotFound(true); return }
      setData(d as TerminalDetail)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [counterId])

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
    <div className="max-w-2xl mx-auto px-4 py-8" dir={isUrdu ? 'rtl' : 'ltr'}>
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
    </div>
  )
}
