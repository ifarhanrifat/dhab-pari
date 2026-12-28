'use client'

// Rider bottom nav for the new design (Home / Machinery / Bookings /
// Chat / Account — the design's own `navR` array), scoped only to the
// mobility route group (marketplace/(mobility)/*), not portal-wide —
// same scoping precedent as the existing MarketplaceBottomNav it
// replaces on these specific pages.

import Link from 'next/link'
import { usePathname } from 'next/navigation'
import { Home, Bus, Construction, Receipt, MessageCircle, User } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'

// Section 4, Dec 28 design pass: this bar's six tabs were emoji
// (🏠/🚐/🏗️/🧾/💬/👤, Phase 6's mockup glyph swap) -- every other icon
// in the portal chrome is Lucide; map pins and category icons (shop
// types, etc.) are the deliberate exception and stay untouched.
export function MobilityBottomNav() {
  const { t } = useLocale()
  const pathname = usePathname()

  const tabs = [
    { key: 'home', href: '/portal/marketplace/travel', Icon: Home, label: t('mb.navHome'), active: pathname === '/portal/marketplace/travel' || pathname === '/portal/marketplace/results' },
    { key: 'bus', href: '/portal/marketplace/buses', Icon: Bus, label: t('mb.navBuses'), active: pathname.startsWith('/portal/marketplace/buses') || pathname.startsWith('/portal/marketplace/route/') },
    { key: 'mach', href: '/portal/marketplace/machinery', Icon: Construction, label: t('mb.navMachinery'), active: pathname.startsWith('/portal/marketplace/machinery') || pathname.startsWith('/portal/marketplace/tractor') || pathname.startsWith('/portal/marketplace/loader') },
    { key: 'trips', href: '/portal/marketplace/trips', Icon: Receipt, label: t('mb.navBookings'), active: pathname.startsWith('/portal/marketplace/trips') },
    { key: 'chat', href: '/portal/marketplace/negotiations', Icon: MessageCircle, label: t('mb.navChat'), active: pathname.startsWith('/portal/marketplace/negotiations') },
    { key: 'acct', href: '/portal/marketplace/account', Icon: User, label: t('mb.navAccount'), active: pathname === '/portal/marketplace/account' },
  ]

  // Fix-list, 2026-12-22: "on desktop the bottom phone menu becomes
  // the side menu" — this used to stay fixed at the bottom on every
  // width, just centered and capped to max-w-md, reading as an
  // undersized phone bar stranded in the middle of an otherwise
  // full-width desktop page. PortalSidebar's own Marketplace group now
  // carries these same 6 destinations for md+; this bar is phone-only.
  //
  // 5.7, Dec 24 review (part of "a bottom tab bar narrower than the
  // screen"): the max-w-md cap from that fix was still in effect
  // *inside* the md:hidden breakpoint too, so any phone wider than
  // 448px (plenty of Android phones, and most phones in landscape)
  // saw this same bar centered with visible gaps on both sides.
  // md:hidden alone already solves the desktop case; dropped the cap.
  return (
    <nav className="fixed bottom-0 inset-x-0 z-40 md:hidden">
      <div className="grid grid-cols-6 bg-white border-t border-[#e5e2d0]">
        {tabs.map((tab) => (
          <Link key={tab.key} href={tab.href} className="flex flex-col items-center gap-0.5 py-2.5 cursor-pointer" style={{ color: tab.active ? '#005A36' : '#94a3b8' }}>
            <tab.Icon size={19} strokeWidth={tab.active ? 2.25 : 2} />
            <span className="font-sans text-[10px] leading-tight text-center" style={{ fontWeight: tab.active ? 700 : 500 }}>{tab.label}</span>
          </Link>
        ))}
      </div>
    </nav>
  )
}
