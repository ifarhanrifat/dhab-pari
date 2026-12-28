'use client'

// Header for the new "Dhab Pari Mobility" design (imported from
// Dhab Pari Mobility.dc.html) — logo circle, brand name, language
// toggle, bell. The design's own header has no hamburger/sidebar at all
// (bottom-nav covers every mobility screen), so the root portal layout
// now skips PortalHeader/PortalSidebar entirely on these routes instead
// of stacking a second header under this one (a real visual bug found
// auditing against the design: two logos, two language toggles).
//
// The bell here is a plain link to the notifications screen, not
// <PortalNotificationBell>, deliberately: that component opens a live
// Supabase Realtime channel, and a second instance of it alongside
// PortalHeader's embedded one crashed the page outright (duplicate
// .channel().subscribe() on the same channel name). Since PortalHeader
// no longer renders on these routes there's no live instance to collide
// with any more, but this still stays a static link rather than
// resurrecting a second live subscription for no real benefit — the
// notifications screen itself fetches the list on load regardless.
//
// Colors are the design file's own literal hex values (#005A36 etc),
// not the app-wide --color-dp-* tokens — a different palette, kept
// exact per direct instruction ("exactly like the provided html file").

import Link from 'next/link'
import { Bell, Bus, Globe, Menu } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { useSite } from '@/components/layout/SiteProvider'
import { usePortalMobileNavToggle } from '@/components/portal/PortalMobileNavContext'

// Recheck, 2026-12-23: on the departures board specifically, this bar's
// own left side already hides at md+ (the sidebar carries the brand
// name there), leaving a green bar with nothing in it but the bell —
// dead chrome taking up a full row above a page that already has its
// own header row. `hideAtLg` (opt-in, off by default so every other
// page that still relies on this bar for its bell/language toggle at
// desktop is unaffected) drops the whole bar at the 1024px point the
// recheck named; the caller is then responsible for giving the bell a
// home in its own page header at that width.
// B11, Dec 29 fix order: "Header still 'ڈھاب پڑی پورٹل · سواری، خریداری
// اور مشینری'" on a terminal-staff counter page -- that subtitle is this
// component's own rider/consumer-marketplace tagline (Rides, Shopping
// and Machinery), shown below md where fleet pages have no title block
// of their own to replace it with. Not wrong on a genuine mobility/
// marketplace screen, but out of place for fleet staff, who only ever
// see this bar for its bell/menu/language toggle. Opt-in, off by
// default, same convention as hideAtLg.
export function MobilityHeader({ hideAtLg = false, hideSubtitle = false }: { hideAtLg?: boolean; hideSubtitle?: boolean } = {}) {
  const { t, isUrdu, setLocale } = useLocale()
  const site = useSite()
  const openMobileNav = usePortalMobileNavToggle()

  return (
    // Real ask, 2026-10-17: "hamburger menu... profile section should
    // remain in the left side" for both English and Urdu — dir here used
    // to flip with the language (same pattern PortalHeader already fixed
    // for exactly this reason), which visually swapped the hamburger/logo
    // group to the right in Urdu. Hardcoded ltr so the chrome's physical
    // layout never moves; Urdu text inside still renders RTL correctly on
    // its own via each element's own dir/the browser's bidi handling.
    // Real bug, reported live: once PortalHeader/AnnouncementBar were
    // correctly stopped from rendering above this on mobility routes
    // (they used to accidentally supply the safe-area padding), this
    // became the very first element on the page — with no safe-area
    // inset of its own it sat up under the phone's status bar
    // (signal/battery/clock) on an edge-to-edge device.
    <header dir="ltr" className={`bg-[#005A36] text-white px-3.5 py-2.5 flex items-center justify-between gap-2 shadow-[0_4px_10px_rgba(0,0,0,.15)] sticky top-0 z-20 ${hideAtLg ? 'lg:hidden' : ''}`} style={{ paddingTop: 'calc(env(safe-area-inset-top, 0px) + 10px)' }}>
      {/* Logo/title hidden md+ (recheck, 2026-12-23: "sidebar and a second
          green top bar" -- PortalSidebar's own profile block already
          shows the same brand name permanently at that breakpoint, so this
          was a second, redundant copy stacked above it). The language
          toggle and notification bell on the right stay at every width --
          neither one exists anywhere in the sidebar, so hiding the whole
          header would have been a real loss of function on desktop, not
          just a visual trim. */}
      <div className="flex items-center gap-2.5 min-w-0 md:hidden">
        {/* Only the sidebar's own trigger -- hidden on md+ where the
            sidebar already shows permanently, same breakpoint it uses. */}
        {openMobileNav && (
          <button onClick={openMobileNav} className="md:hidden shrink-0 w-8 h-8 rounded-full bg-[#166534] flex items-center justify-center" aria-label={t('g.toggleMenu')}>
            <Menu size={16} />
          </button>
        )}
        <div className="shrink-0 w-[38px] h-[38px] rounded-full bg-[#D4AF37] flex items-center justify-center shadow-[0_0_0_2px_rgba(212,175,55,.5)]"><Bus size={18} color="#2a1c05" /></div>
        {/* Real bug, live: the title here was a hardcoded translation
            string ("Dhab Pari Portal" / "ڈھاب پری پورٹل") -- wrong
            spelling even for this one tenant (real name is "ڈھاب پڑی",
            with ڑ not ر), and flatly wrong for the other two tenants,
            who'd see Dhab Pari's own name on their own mobility screens.
            Pulled from the same real per-tenant useSite() PortalHeader
            already uses, instead of inventing a second, hand-typed copy
            of a name that's already configured correctly elsewhere. */}
        <div dir={isUrdu ? 'rtl' : 'ltr'} className="min-w-0 text-start">
          <p className="font-bold text-[13px] leading-tight whitespace-nowrap">{isUrdu ? site.nameUrdu : site.name} {t('mb.portalSuffix')}</p>
          {!hideSubtitle && (
            <p className="text-[9.5px] leading-tight text-[#bbf7d0] whitespace-nowrap overflow-hidden text-ellipsis">{t('mb.headerSubtitle')}</p>
          )}
        </div>
      </div>
      <div className="flex items-center gap-2 shrink-0">
        {/* md+: the sidebar's own profile block already carries a
            LanguageToggle permanently -- this one stays mobile-only,
            same reasoning as the logo/title above. The bell has no
            sidebar equivalent, so it stays at every width. */}
        <button onClick={() => setLocale(isUrdu ? 'en' : 'ur')} className="md:hidden shrink-0 flex items-center gap-1 bg-[#166534] text-[#fbbf24] border border-[#D4AF37]/40 px-2.5 py-0.5 rounded-full text-[10.5px] font-semibold cursor-pointer">
          <Globe size={11} /> {isUrdu ? 'English' : 'اردو'}
        </button>
        <Link href="/portal/marketplace/notifications" className="shrink-0 w-8 h-8 rounded-full bg-[#166534] flex items-center justify-center" aria-label={t('g.notifications')}>
          <Bell size={15} />
        </Link>
      </div>
    </header>
  )
}
