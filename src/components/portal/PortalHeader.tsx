'use client'

import { Menu } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { useSite } from '@/components/layout/SiteProvider'
import { usePortalUser } from '@/hooks/usePortalUser'
import { LanguageToggle } from '@/components/layout/LanguageToggle'
import { PortalNotificationBell } from '@/components/portal/PortalNotificationBell'

interface PortalHeaderProps {
  onMenuToggle?: () => void
}

// Real ask, live on device: "why did not you change the portal top bar
// like the website was having, profile and alert etc" — this used to be
// a bare green bar with just a hamburger and the word "Donor Portal", no
// branding/identity and the notification bell floating disconnected from
// it as a separate white circle. Rebuilt onto the same logo-circle +
// name / language-toggle + bell shape Header2 already uses on the public
// site, with the bell now rendered inline inside this bar (embedded)
// instead of floating on top of the page.
//
// Dec 28 design order, D2.1: white top bar, not the brand green — on
// desktop the always-open sidebar (PortalSidebar.tsx) is already that
// green, so a second green strip across the top read as a redundant,
// decorative band rather than real chrome. Flipped to white/dark-ink
// text; the logo circle's own gold background doesn't depend on the
// bar behind it so it's unchanged. PortalNotificationBell's `embedded`
// icon color and the hamburger button's border/background were both
// hardcoded for a dark bar — updated alongside this (only call site).
export function PortalHeader({ onMenuToggle }: PortalHeaderProps) {
  const { t, isUrdu } = useLocale()
  const site = useSite()
  const { user } = usePortalUser()
  return (
    <header className="bg-white border-b border-dp2-card-border text-dp2-text-ink px-4 pt-2.5 pb-3">
      <div dir="ltr" className="flex items-center justify-between gap-2">
        <div className="flex items-center gap-2 min-w-0">
          {/* Desktop already has the fixed sidebar always open (see
              PortalSidebar) -- this toggles its mobile slide-in drawer,
              so it only needs to exist below that breakpoint. */}
          <button onClick={onMenuToggle} className="md:hidden shrink-0 w-[34px] h-[34px] rounded-[10px] border border-dp2-card-border bg-dp2-surface flex items-center justify-center cursor-pointer" aria-label="Toggle menu">
            <Menu size={18} className="text-dp2-text-ink" />
          </button>
          <div className="shrink-0 relative w-10 h-10 rounded-full overflow-hidden bg-dp2-gold shadow-[0_0_0_2px_rgba(212,175,55,.5)]">
            {site.logoUrl ? (
              // eslint-disable-next-line @next/next/no-img-element
              <img src={site.logoUrl} alt="" className="absolute inset-0 w-full h-full object-cover" />
            ) : (
              <span className="absolute inset-0 flex items-center justify-center font-urdu font-bold text-[17px] text-[#033a22]">
                {(isUrdu ? site.nameUrdu : site.name).charAt(0)}
              </span>
            )}
          </div>
          <div dir={isUrdu ? 'rtl' : 'ltr'} className="min-w-0 text-start">
            {/* L14, Dec 27 fix order: this always said "Donor Portal"
                regardless of role -- a rider or fleet staff member has
                nothing to do with donations. site.name/nameUrdu (the
                tenant's own name) is already used for the logo-circle
                fallback letter just above; it's the one heading neutral
                enough for every role. */}
            <h1 className="font-heading text-[15px] font-bold leading-tight truncate text-dp2-text-ink">{isUrdu ? site.nameUrdu : site.name}</h1>
            <p className="text-[11px] leading-[1.6] text-dp2-text-muted truncate">{user?.full_name ?? ''}</p>
          </div>
        </div>

        <div className="flex items-center gap-1.5 shrink-0">
          <LanguageToggle compact />
          <PortalNotificationBell embedded />
        </div>
      </div>
    </header>
  )
}
