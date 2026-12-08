'use client'

import { Phone, MapPin, Navigation } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { mapsSearchUrl } from '@/lib/mapsLink'

export interface AgHelpCenter {
  id: string; name: string; name_ur: string; what_they_offer: string | null; what_they_offer_ur: string | null
  phone: string | null; address: string | null; address_ur: string | null
}

// Shared by /agriculture/help-centers and /agriculture/livestock -- same
// card markup used to be duplicated in both files. Real ask, 2026-12-08:
// "embedded google maps of all the address" -- a real inline iframe map
// needs a billed Google Maps Embed API key; the "View on Map" link below
// is the same no-key, no-billing technique already used by the real
// Directory page (mapsSearchUrl, src/lib/mapsLink.ts) -- opens Google
// Maps itself (app or web) with the center's name+address pre-searched,
// which is what an address actually needs to be useful on a phone.
export function AgHelpCenterCard({ center }: { center: AgHelpCenter }) {
  const { t, isUrdu } = useLocale()
  const name = isUrdu ? center.name_ur : center.name
  const address = isUrdu && center.address_ur ? center.address_ur : center.address

  return (
    <div className="bg-white border border-dp2-card-border rounded-2xl p-5">
      <h3 className="font-heading text-[15px] font-bold text-slate-800 mb-1.5">{name}</h3>
      {(isUrdu ? center.what_they_offer_ur : center.what_they_offer) && (
        <p className="font-sans text-[14.5px] text-slate-500 leading-relaxed mb-3">{isUrdu ? center.what_they_offer_ur : center.what_they_offer}</p>
      )}
      {address && <p className="font-sans text-[13.5px] text-slate-500 flex items-start gap-1.5 mb-2"><MapPin size={13} className="shrink-0 mt-0.5" /> {address}</p>}
      <div className="flex flex-wrap gap-2">
        {center.phone && (
          <a href={`tel:${center.phone.replace(/\s+/g, '')}`} className="inline-flex items-center gap-1.5 px-3 py-1.5 bg-dp2-primary-dark text-white rounded-xl font-sans text-[13px] font-semibold hover:bg-dp2-primary transition-all">
            <Phone size={12} /> <span className="ltr-num">{center.phone}</span>
          </a>
        )}
        {address && (
          <a
            href={mapsSearchUrl(center.name, address)}
            target="_blank" rel="noopener noreferrer"
            className="inline-flex items-center gap-1.5 px-3 py-1.5 border border-dp2-card-border text-slate-600 rounded-xl font-sans text-[13px] font-semibold hover:border-dp2-primary-dark hover:text-dp2-primary-dark transition-all"
          >
            <Navigation size={12} /> {t('agh.viewOnMap')}
          </a>
        )}
      </div>
    </div>
  )
}
