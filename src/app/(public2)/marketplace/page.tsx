'use client'

// Marketplace phase 5 — this route used to be a leftover early scaffold
// (a disconnected legacy transactions table next to a hardcoded fake
// "Cash Position" sidebar — neither wired to anything real). Replaced
// entirely: public search + browse for the community marketplace (shops,
// vehicle routes). Checkout itself needs a portal account (the RPCs are
// portal-authenticated, same as every other payment in this app), so a
// card here links to sign-in rather than a cart — browsing/comparison
// works for everyone, ordering is for signed-in villagers.
//
// Same site-wide "Accounts Display Language" convention /projects already
// uses (site_settings.display_language), not the portal's own per-user
// toggle — this page has no signed-in user to read a preference from.

import { useState } from 'react'
import Link from 'next/link'
import { useRouter } from 'next/navigation'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { Search, Store, Bus, LogIn, ChevronRight } from 'lucide-react'
import { usePortalUser } from '@/hooks/usePortalUser'

type Lang = 'en' | 'ur'

const t = {
  heading: { en: 'Marketplace', ur: 'مارکیٹ پلیس' },
  subheading: { en: 'Order from local shops, or book a seat on a local ride.', ur: 'گاؤں کی دکانوں سے چیزیں منگوائیں، یا کسی گاڑی میں نشست بک کروائیں۔' },
  searchPlaceholder: { en: 'Search for a product...', ur: 'کوئی چیز تلاش کریں...' },
  searchResultsHeading: { en: 'Search results', ur: 'تلاش کے نتائج' },
  noResults: { en: 'Nothing matched that search.', ur: 'اس تلاش سے کچھ نہیں ملا۔' },
  visitStoreNote: { en: 'visit this store to buy', ur: 'خریدنے کے لیے دکان پر جائیں' },
  signInToOrder: { en: 'Sign in to order or book', ur: 'آرڈر یا بکنگ کے لیے سائن ان کریں' },
  signInCta: { en: 'Sign In', ur: 'سائن ان کریں' },
  signInHint: {
    en: 'Buying and booking happen through your portal account — the same one you already use to pay a water bill or make a donation.',
    ur: 'خریداری اور بکنگ آپ کے پورٹل اکاؤنٹ سے ہوتی ہے — بالکل اسی طرح جیسے آپ پانی کا بل ادا کرتے ہیں یا عطیہ دیتے ہیں۔',
  },
}

interface SearchResult {
  product_id: string; product_name: string; product_name_ur: string | null; flavor: string | null; flavor_ur: string | null; unit_price_pkr: number
  shop_id: string; shop_name: string; shop_name_ur: string | null; delivery_enabled: boolean
}

function fmt(n: number) {
  return Number(n).toLocaleString(undefined, { maximumFractionDigits: 0 })
}

export default function MarketplaceLandingPage() {
  // Real bug, 2026-09-27: this page always showed "Sign in to order or
  // book" regardless of whether a portal session actually existed — the
  // original build (see the file's own top comment) assumed no session
  // was ever available here, which was wrong; a logged-in villager saw
  // the same prompt telling them to log in.
  const { user: portalUser } = usePortalUser()
  const router = useRouter()
  // Real bug, 2026-10-01: "why the marketplace from the web is not
  // navigate to the shops and adda for the portal logged in users" —
  // the shop and route cards below were plain <div>s with no Link or
  // onClick at all, so clicking one did nothing no matter who was
  // logged in. goTo() sends a logged-in user straight to the real
  // detail page, anyone else to login first (same next= pattern the
  // sign-in banner above already uses).
  // encodeURIComponent is required now, not optional — the buses
  // destination below carries its own `?open=` query string, and an
  // unencoded `?` inside next='s own value would get parsed as a
  // second, top-level query param on the login URL instead of staying
  // part of next (searchParams.get('next') on the login page decodes
  // it back automatically).
  const goTo = (path: string) => router.push(portalUser ? path : `/portal/login?next=${encodeURIComponent(path)}`)
  // Follows the visitor's own English/Urdu toggle (which itself falls back
  // to the committee's display_language default), so this page never
  // stays in one language while the header and nav around it are in the
  // other.
  const { isUrdu: localeIsUrdu, t: gt } = useLocale()
  const lang: Lang = localeIsUrdu ? 'ur' : 'en'
  const isUrdu = lang === 'ur'
  const dt = (key: keyof typeof t) => t[key][lang]

  const [query, setQuery] = useState('')
  const [searching, setSearching] = useState(false)
  const [results, setResults] = useState<SearchResult[] | null>(null)

  const runSearch = async (q: string) => {
    setQuery(q)
    if (!q.trim()) { setResults(null); return }
    setSearching(true)
    const supabase = createClient()
    const { data } = await supabase.rpc('search_marketplace_products', { p_query: q.trim() })
    setResults((data ?? []) as SearchResult[])
    setSearching(false)
  }

  return (
    <div className="max-w-[1000px] mx-auto py-8" dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="mb-6">
        <h1 className="font-heading text-[20px] md:text-[34px] font-bold text-dp2-primary section-title flex items-center gap-2.5">
          <Store size={26} className="text-dp2-primary-dark" /> {dt('heading')}
        </h1>
        <p className="text-slate-500 font-sans text-[16px] mt-1.5">{dt('subheading')}</p>
      </div>

      <div className="relative mb-6">
        <Search size={17} className="absolute start-3.5 top-1/2 -translate-y-1/2 text-slate-500 pointer-events-none" />
        <input
          value={query} onChange={(e) => runSearch(e.target.value)} placeholder={dt('searchPlaceholder')}
          className="w-full ps-11 pe-4 py-3 rounded-xl border border-dp2-card-border font-sans text-[16px] focus:outline-none focus:border-dp2-primary-dark"
        />
      </div>

      {!portalUser && (
        <div className="bg-emerald-100/40 border border-dp2-primary-dark/20 rounded-xl p-4 flex items-center gap-3 mb-8">
          <div className="w-10 h-10 rounded-full bg-dp2-primary-dark text-white flex items-center justify-center shrink-0"><LogIn size={18} /></div>
          <div className="min-w-0 flex-1">
            <p className="font-sans text-[15px] font-bold text-slate-800">{dt('signInToOrder')}</p>
            <p className="font-sans text-[13.5px] text-slate-500 mt-0.5">{dt('signInHint')}</p>
          </div>
          <Link href="/portal/login" className="shrink-0 px-4 py-2 bg-dp2-primary-dark text-white rounded-xl font-sans text-[14.5px] font-semibold hover:bg-dp2-primary transition-all">{dt('signInCta')}</Link>
        </div>
      )}

      {results !== null && (
        <div className="mb-8">
          <p className="font-sans text-[13.5px] font-bold text-slate-500 uppercase tracking-[0.05em] mb-2.5">{dt('searchResultsHeading')}</p>
          {searching && <p className="font-sans text-[15px] text-slate-500">…</p>}
          {!searching && results.length === 0 && <p className="font-sans text-[15px] text-slate-500">{dt('noResults')}</p>}
          <div className="space-y-2">
            {results.map((r) => (
              <button key={`${r.shop_id}-${r.product_id}`} onClick={() => goTo(`/portal/marketplace/shop/${r.shop_id}`)}
                className="w-full text-start flex items-center justify-between gap-3 bg-white border border-dp2-card-border rounded-2xl p-3.5 cursor-pointer hover:border-dp2-primary-dark transition-all">
                <div className="min-w-0">
                  <p className="font-sans text-[15px] font-semibold text-slate-800 truncate">
                    {isUrdu && r.product_name_ur ? r.product_name_ur : r.product_name}
                    {(isUrdu ? (r.flavor_ur || r.flavor) : r.flavor) && <span className="font-normal text-slate-500"> ({isUrdu ? (r.flavor_ur || r.flavor) : r.flavor})</span>}
                  </p>
                  <p className="font-sans text-[13.5px] text-slate-500 mt-0.5 truncate">{isUrdu && r.shop_name_ur ? r.shop_name_ur : r.shop_name}{!r.delivery_enabled && ` · ${dt('visitStoreNote')}`}</p>
                </div>
                <p className="font-sans text-[16px] font-bold text-dp2-primary-dark shrink-0">{fmt(r.unit_price_pkr)}</p>
              </button>
            ))}
          </div>
        </div>
      )}

      {/* Real report, 2026-12-09: picking a pillar used to reveal an
          inline list built fresh on this public page -- a second,
          different-looking copy of the real browse screens that
          already exist in the portal (/portal/marketplace/shops,
          /portal/marketplace/travel). That duplication is exactly what
          read as "a garbage page" to a villager who already knows what
          the real portal screen looks like. These two cards now just
          forward straight to those real pages via goTo() -- a signed-in
          visitor lands on the actual portal screen, anyone else gets
          sent to login first (next= carries them back to the right
          page after signing in), same pattern this file's own search
          results already used below. */}
      {results === null && (
        <div className="flex flex-col gap-3.5">
          <button onClick={() => goTo('/portal/marketplace/shops')}
            className="text-start flex items-center gap-4 bg-white border border-dp2-card-border rounded-2xl p-5 cursor-pointer hover:border-dp2-primary-dark transition-all">
            <span className="shrink-0 w-14 h-14 rounded-2xl bg-dp2-surface flex items-center justify-center"><Store size={26} className="text-dp2-primary-dark" /></span>
            <div className="min-w-0 flex-1">
              <p className="font-sans text-[17px] font-bold text-slate-800">{gt('mp.shopsPillarTitle')}</p>
              <p className="font-sans text-[13.5px] text-slate-500 mt-0.5">{gt('mp.shopsPillarHint')}</p>
            </div>
            <ChevronRight size={20} className="shrink-0 text-slate-400 rtl:rotate-180" />
          </button>
          {/* F1, Dec 27 fix order: this used to route through goTo(), which
              sends a signed-out visitor to /portal/login first -- but
              /transport exists specifically so a visitor can search
              buses with no sign-in at all (its own header comment: "Search
              buses without signing in"). Linking straight there instead,
              same as this fix order's new header/home tiles. */}
          <Link href="/transport"
            className="text-start flex items-center gap-4 rounded-2xl p-5 text-white cursor-pointer transition-all"
            style={{ backgroundImage: 'linear-gradient(135deg,#166534,#15803d)' }}>
            <span className="shrink-0 w-14 h-14 rounded-2xl bg-white/15 flex items-center justify-center"><Bus size={26} /></span>
            <div className="min-w-0 flex-1">
              <p className="font-sans text-[17px] font-bold">{gt('mp.travelPillarTitle')}</p>
              <p className="font-sans text-[13.5px] text-white/80 mt-0.5">{gt('mp.travelPillarHint')}</p>
            </div>
            <ChevronRight size={20} className="shrink-0 text-white/70 rtl:rotate-180" />
          </Link>
        </div>
      )}
    </div>
  )
}
