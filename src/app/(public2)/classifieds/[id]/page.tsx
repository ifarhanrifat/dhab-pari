'use client'

import { useEffect, useState } from 'react'
import { useParams } from 'next/navigation'
import Link from 'next/link'
import Image from 'next/image'
import { createClient } from '@/lib/supabase/client'
import { ShoppingBag, ArrowLeft, MapPin, User, ZoomIn } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { Lightbox } from '@/components/public/Lightbox'
import { ClassifiedsContactButtons } from '@/components/public/ClassifiedsContactButtons'
import { fmtNum, classifiedDetailLine, type ClassifiedDetailFields } from '@/lib/classifieds'

interface Listing extends ClassifiedDetailFields {
  id: string; title: string; description: string | null; price_pkr: number | null
  location_text: string | null; contact_name: string; contact_mobile: string; contact_whatsapp: string | null
}
interface Photo { url: string; display_order: number }

// Real ask, 2026-12-08: the list card's small thumbnail is deliberately
// compact (hundreds of items need to fit on one screen), but a shopper
// still needs to actually SEE the item -- a real photo set (front/back/
// sides), full-size, zoomable, the way a real marketplace does it. That
// never existed before this page: classifieds was a flat browse list
// with no per-listing page at all (every card, and Home2's own
// marketplace card, used to link back to /classifieds itself — see
// Home2.tsx's own comment on that). This is that missing page.
export default function ClassifiedDetailPage() {
  const { t, isUrdu } = useLocale()
  const params = useParams<{ id: string }>()
  const [listing, setListing] = useState<Listing | null>(null)
  const [photos, setPhotos] = useState<Photo[]>([])
  const [loading, setLoading] = useState(true)
  const [activeIndex, setActiveIndex] = useState(0)
  const [lightboxIndex, setLightboxIndex] = useState(-1)

  useEffect(() => {
    const supabase = createClient()
    Promise.all([
      supabase.from('classified_listings')
        .select(`id, title, description, price_pkr, location_text, contact_name, contact_mobile, contact_whatsapp, category,
          animal_type, animal_age_stage, animal_weight_kg, brand, model, item_condition, specifications, vehicle_year, vehicle_mileage_km, land_size, land_size_unit`)
        .eq('id', params.id).eq('is_active', true).maybeSingle(),
      supabase.from('classified_listing_photos').select('url, display_order').eq('listing_id', params.id).order('display_order'),
    ]).then(([listingRes, photosRes]) => {
      setListing(listingRes.data as Listing | null)
      setPhotos(photosRes.data ?? [])
      setLoading(false)
    })
  }, [params.id])

  const detail = listing ? classifiedDetailLine(t, listing) : null
  const gallery = photos.map((p) => ({ url: p.url }))

  return (
    <div className="max-w-[1100px] mx-auto py-10 min-h-screen" dir={isUrdu ? 'rtl' : 'ltr'} style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
      <Link href="/classifieds" className="inline-flex items-center gap-2 text-dp2-primary-dark font-sans text-[14px] font-semibold hover:underline mb-6">
        <ArrowLeft size={16} className={isUrdu ? 'rotate-180' : ''} /> {t('cl.backToListings')}
      </Link>

      {loading ? (
        <p className="font-sans text-[15px] text-slate-500 text-center py-16"><LoadingDots /></p>
      ) : !listing ? (
        <div className="text-center py-16 text-slate-500 font-sans text-[15px]">{t('cl.listingNotFound')}</div>
      ) : (
        <div className="grid grid-cols-1 md:grid-cols-[1.3fr_1fr] gap-8 items-start">
          {/* Gallery — one big image, a thumbnail strip below it to switch,
              tapping the big image opens the full zoomable/swipeable
              Lightbox (same component /gallery already uses). */}
          <div>
            <button
              onClick={() => gallery.length > 0 && setLightboxIndex(activeIndex)}
              className="relative w-full aspect-[4/3] rounded-2xl overflow-hidden border border-dp2-card-border bg-dp2-surface group cursor-pointer"
            >
              {gallery.length > 0 ? (
                <>
                  <Image src={gallery[activeIndex].url} alt="" fill sizes="(min-width: 768px) 60vw, 100vw" priority className="object-contain" />
                  <span className="absolute bottom-3 end-3 flex items-center gap-1.5 bg-black/50 text-white text-[12px] font-sans font-semibold px-2.5 py-1.5 rounded-full opacity-0 group-hover:opacity-100 transition-opacity">
                    <ZoomIn size={14} /> {t('cl.viewFull')}
                  </span>
                </>
              ) : (
                <div className="w-full h-full flex items-center justify-center text-dp2-card-border"><ShoppingBag size={48} /></div>
              )}
            </button>

            {gallery.length > 1 && (
              <div className="flex gap-2 mt-3 overflow-x-auto pb-1">
                {gallery.map((p, i) => (
                  <button
                    key={i}
                    onClick={() => setActiveIndex(i)}
                    className={`relative shrink-0 w-16 h-16 rounded-lg overflow-hidden border-2 cursor-pointer transition-colors ${i === activeIndex ? 'border-dp2-primary-dark' : 'border-dp2-card-border opacity-70 hover:opacity-100'}`}
                  >
                    <Image src={p.url} alt="" fill sizes="64px" className="object-cover" />
                  </button>
                ))}
              </div>
            )}
          </div>

          {/* Details */}
          <div>
            <span className="inline-block text-[11px] font-bold px-2.5 py-1 rounded-full bg-emerald-100 text-emerald-700 uppercase mb-2">{t(`cl.cat.${listing.category}`)}</span>
            <h1 className="font-heading text-[21px] md:text-[23px] font-bold leading-snug text-slate-800">{listing.title}</h1>
            {listing.price_pkr != null && <p className="font-heading text-[22px] font-bold text-dp2-primary-dark mt-2 ltr-num">PKR {fmtNum(listing.price_pkr)}</p>}
            {detail && <p className="font-sans text-[14.5px] text-slate-600 mt-2">{detail}</p>}
            {listing.location_text && (
              <p className="flex items-center gap-1.5 font-sans text-[14px] text-slate-500 mt-2"><MapPin size={14} /> {listing.location_text}</p>
            )}
            {listing.description && (
              <p className="font-sans text-[14.5px] text-slate-700 leading-relaxed mt-4 whitespace-pre-line">{listing.description}</p>
            )}

            <div className="border-t border-dp2-card-border mt-6 pt-5">
              <p className="flex items-center gap-1.5 font-sans text-[13px] font-semibold text-slate-500 mb-3"><User size={14} /> {t('cl.sellerContact')}: {listing.contact_name}</p>
              <ClassifiedsContactButtons contactMobile={listing.contact_mobile} contactWhatsapp={listing.contact_whatsapp} size="lg" />
            </div>
          </div>
        </div>
      )}

      <Lightbox
        images={gallery}
        index={lightboxIndex}
        onClose={() => setLightboxIndex(-1)}
        onNavigate={(i) => { setLightboxIndex(i); setActiveIndex(i) }}
      />
    </div>
  )
}
