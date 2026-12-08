'use client'

import { useEffect, useMemo, useState } from 'react'
import Link from 'next/link'
import Image from 'next/image'
import { createClient } from '@/lib/supabase/client'
import { ShoppingBag } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { ClassifiedsDisclaimer } from '@/components/public/ClassifiedsDisclaimer'
import { ClassifiedsContactButtons } from '@/components/public/ClassifiedsContactButtons'
import { fmtNum, classifiedDetailLine, type ClassifiedDetailFields } from '@/lib/classifieds'

interface Listing extends ClassifiedDetailFields {
  id: string; title: string; description: string | null; price_pkr: number | null; photo_url: string | null
  location_text: string | null; contact_name: string; contact_mobile: string; contact_whatsapp: string | null
}

const CATEGORIES = ['electronics', 'vehicles', 'animals', 'furniture', 'land', 'agriculture', 'household', 'other']

// Phase 2 of the "Village OS" feature set, 2026-09-30 — OLX-style, but
// only for this village and nearby area, same public/self-manage/staff-
// moderate shape as the Jobs board. Deliberately at /classifieds, not
// folded into the existing /marketplace (vehicles/shops/dispatch booking
// system) — a used phone or a cow for sale isn't a booking.
//
// Category-specific detail line + a contact-confirmation gate added
// 2026-09-30, real ask: the committee is only hosting the listing, not a
// party to the sale — this has to be seen before a call is actually
// placed, not just written somewhere on the page.
export default function ClassifiedsPage() {
  const { t, isUrdu } = useLocale()
  const [listings, setListings] = useState<Listing[]>([])
  const [loading, setLoading] = useState(true)
  const [category, setCategory] = useState('')
  const [search, setSearch] = useState('')

  useEffect(() => {
    createClient().from('classified_listings')
      .select(`id, category, title, description, price_pkr, photo_url, location_text, contact_name, contact_mobile, contact_whatsapp,
        animal_type, animal_age_stage, animal_weight_kg, brand, model, item_condition, specifications, vehicle_year, vehicle_mileage_km, land_size, land_size_unit`)
      .eq('is_active', true).eq('status', 'active').order('created_at', { ascending: false })
      .then(({ data }) => { setListings((data ?? []) as Listing[]); setLoading(false) })
  }, [])

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase()
    return listings.filter((l) =>
      (!category || l.category === category) &&
      (!q || l.title.toLowerCase().includes(q) || (l.description ?? '').toLowerCase().includes(q))
    )
  }, [listings, category, search])

  const renderCard = (l: Listing) => {
    // Real bug, 2026-12-08: the detail line ("Samsung · A-14 · used", or
    // "cow · calf · 250 kg") had `ltr-num` on the WHOLE paragraph. That
    // class forces direction:ltr + display:inline-block (meant for a
    // short, pure numeric/code token quoted in the CSS comment -- "account
    // codes, voucher numbers, phone numbers" -- not a full mixed Urdu/
    // English sentence). Under Urdu, inline-block strips this <p>'s own
    // line break, so it rode up onto the SAME line as the price <p> right
    // after it (also inline-block) with zero gap -- that's what read as
    // "250" glued onto the price, and "kg" ending up on the wrong side:
    // the whole line's base direction flipped to ltr, reordering the
    // Urdu words around it. Removed here; plain RTL text already orders
    // embedded Latin/digits correctly without any override.
    const detail = [classifiedDetailLine(t, l), l.location_text].filter(Boolean).join(' · ')
    // Real ask, 2026-12-08: a full-width hero photo per listing doesn't
    // scale to "hundreds of items" -- re-shaped into a compact row card
    // (small fixed thumbnail + text beside it, like the Jobs/Marketplace
    // row cards on the homepage) instead of a tall photo card, so many
    // more listings fit on screen at once. Project cards elsewhere were
    // left as-is (explicit ask: those sizes are fine, this one wasn't).
    //
    // The thumbnail here stays small and cropped on purpose (a dense list
    // needs that); the full, uncropped, multi-photo, zoomable view now
    // lives on its own detail page (migration 1007) -- tapping the
    // thumbnail or the title/price/detail text opens it.
    return (
      <div key={l.id} className="bg-white border border-dp2-card-border rounded-2xl overflow-hidden shadow-[0_1px_3px_rgba(0,0,0,.05)] hover:shadow-[0_3px_10px_rgba(0,0,0,.08)] transition-shadow flex gap-3 p-3">
        <Link href={`/classifieds/${l.id}`} className="relative shrink-0 w-[92px] h-[92px] rounded-xl overflow-hidden border border-dp2-card-border bg-dp2-surface">
          {l.photo_url ? (
            <Image src={l.photo_url} alt="" fill sizes="92px" className="object-cover" />
          ) : (
            <div className="w-full h-full flex items-center justify-center text-dp2-card-border"><ShoppingBag size={22} /></div>
          )}
        </Link>
        <div className="min-w-0 flex-1 flex flex-col">
          <Link href={`/classifieds/${l.id}`} className="block">
            <span className="self-start text-[9px] font-bold px-2 py-0.5 rounded-full bg-emerald-100 text-emerald-700 uppercase">{t(`cl.cat.${l.category}`)}</span>
            <h3 className="font-sans text-[14px] font-semibold text-slate-800 mt-1 truncate">{l.title}</h3>
            {l.price_pkr != null && <p className="font-heading text-[14.5px] font-bold text-dp2-primary-dark mt-0.5 ltr-num">PKR {fmtNum(l.price_pkr)}</p>}
            {detail && <p className="font-sans text-[11px] text-slate-500 mt-0.5 truncate">{detail}</p>}
          </Link>
          <div className="mt-auto pt-1.5">
            <ClassifiedsContactButtons contactMobile={l.contact_mobile} contactWhatsapp={l.contact_whatsapp} />
          </div>
        </div>
      </div>
    )
  }

  return (
    <div className="max-w-[1100px] mx-auto py-10 min-h-screen" dir={isUrdu ? 'rtl' : 'ltr'} style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
      <div className="mb-8">
        <h1 className="font-heading text-[20px] md:text-[23px] font-bold leading-[28px] text-slate-800 flex items-center gap-3"><ShoppingBag size={28} className="text-dp2-primary-dark" /> {t('cl.pageTitle')}</h1>
        <p className="text-slate-500 font-sans text-[15px] leading-[26px] max-w-2xl mt-2">
          {t('cl.pageIntro')}{' '}
          <Link href="/portal/classifieds" className="text-dp2-primary-dark font-semibold hover:underline">{t('cl.postYourOwn')}</Link>.
        </p>
      </div>

      <ClassifiedsDisclaimer />

      <div className="flex flex-wrap gap-3 mb-8">
        <input value={search} onChange={(e) => setSearch(e.target.value)} placeholder={t('cl.searchPlaceholder')} className="input-field flex-1 min-w-[200px]" />
        <select value={category} onChange={(e) => setCategory(e.target.value)} className="input-field w-auto">
          <option value="">{t('x.allCategories')}</option>
          {CATEGORIES.map((c) => <option key={c} value={c}>{t(`cl.cat.${c}`)}</option>)}
        </select>
      </div>

      {loading ? (
        <p className="font-sans text-[15px] text-slate-500 text-center py-16"><LoadingDots /></p>
      ) : filtered.length === 0 ? (
        <div className="text-center py-16 text-slate-500 font-sans text-[15px]">{t('cl.noneFound')}</div>
      ) : category ? (
        // A specific category is already chosen via the filter — a
        // repeated section heading above a single grid would be noise.
        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">
          {filtered.map((l) => renderCard(l))}
        </div>
      ) : (
        // "All categories" — real ask, 2026-09-30: grouped into a
        // section per category instead of one undifferentiated grid.
        CATEGORIES.filter((c) => filtered.some((l) => l.category === c)).map((c) => (
          <div key={c} className="mb-8">
            <h2 className="font-sans text-[14px] font-bold text-slate-500 uppercase tracking-wide mb-3">{t(`cl.cat.${c}`)}</h2>
            <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">
              {filtered.filter((l) => l.category === c).map((l) => renderCard(l))}
            </div>
          </div>
        ))
      )}
    </div>
  )
}
