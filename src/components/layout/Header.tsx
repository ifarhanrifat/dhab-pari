'use client'

import Link from 'next/link'
import { usePathname } from 'next/navigation'
import { useEffect, useState } from 'react'
import { MessageCircle, Menu, UserCircle2 } from 'lucide-react'
import { MobileNav } from './MobileNav'
import { useMobileNav } from './MobileNavContext'
import { createClient } from '@/lib/supabase/client'
import { LanguageToggle } from '@/components/layout/LanguageToggle'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { useSite } from '@/components/layout/SiteProvider'
import { OnlineUsersBadge } from './OnlineUsersBadge'

// Real gap found 2026-10-08: a water-supply-only tenant's own public
// site still showed every donor/community nav item -- none of these
// were ever tagged by module, unlike the admin sidebar (fixed earlier
// the same day). Same classification reused verbatim: Home/Water Bill/
// Committee are universal, everything else bundles under donors_projects.
const navLinks: { href: string; label: string; tKey: string; system?: 'water_supply' | 'donors_projects' }[] = [
  { href: '/', label: 'Home', tKey: 'site.home' },
  // F1, Dec 27 fix order: /transport (search buses without signing in)
  // already existed and worked, but wasn't linked from anywhere -- a
  // visitor had no way to discover it short of typing the URL.
  { href: '/transport', label: 'Bus Tickets', tKey: 'site.transport' },
  { href: '/water', label: 'Water Bill', tKey: 'site.waterBill', system: 'water_supply' },
  // High in the list on purpose: someone looking for this is looking for it in
  // an emergency, and will not hunt through a sidebar card to find it.
  { href: '/blood', label: 'Blood', tKey: 'site.blood', system: 'donors_projects' },
  { href: '/projects', label: 'Projects', tKey: 'site.projects', system: 'donors_projects' },
  { href: '/jobs', label: 'Jobs', tKey: 'site.jobs', system: 'donors_projects' },
  { href: '/marketplace', label: 'Marketplace', tKey: 'site.accounts', system: 'donors_projects' },
  // Real gap found 2026-10-02: the whole Agriculture section (disease
  // awareness, schemes, help centers, livestock, tractor directory) was
  // reachable only by typing the URL directly -- not in this nav, the
  // homepage, or even the footer's Quick Links.
  { href: '/agriculture', label: 'Agriculture', tKey: 'ag.pageTitle', system: 'donors_projects' },
  { href: '/donate', label: 'Donate', tKey: 'site.donate', system: 'donors_projects' },
  { href: '/welfare', label: 'Welfare', tKey: 'site.welfare', system: 'donors_projects' },
  { href: '/news', label: 'News', tKey: 'site.news', system: 'donors_projects' },
  { href: '/videos', label: 'Videos', tKey: 'site.videos', system: 'donors_projects' },
  { href: '/gallery', label: 'Gallery', tKey: 'site.gallery', system: 'donors_projects' },
  { href: '/about', label: 'Committee', tKey: 'site.committee' },
]

export function Header() {
  const { t } = useLocale()
  const site = useSite()
  const pathname = usePathname()
  const { open: mobileOpen, setOpen: setMobileOpen } = useMobileNav()
  const visibleNavLinks = navLinks.filter((l) =>
    l.system === 'water_supply' ? site.waterSupplyEnabled : l.system === 'donors_projects' ? site.donorsEnabled : true
  )
  const [isPortalUser, setIsPortalUser] = useState(false)
  // Real report, 2026-09-25: a staff/admin account has no portal_users row
  // at all, so navigating here from /admin via the sidebar's new "Back to
  // Website" link showed the plain "Log In" button -- indistinguishable
  // from being logged out, even though the same Supabase session is still
  // fully active underneath. Checked separately from isPortalUser (a real
  // person can be neither, either, or in principle both).
  const [isStaffUser, setIsStaffUser] = useState(false)
  // B10, Dec 29 fix order: "لاگ اِن" (Log In) flashed on first paint
  // even for a signed-in visitor -- isPortalUser/isStaffUser both
  // start false, same as a genuinely logged-out state, and the real
  // check below only resolves one tick after mount. Tracked separately
  // so the identity slot can render nothing for that one tick instead
  // of the wrong button.
  const [authChecked, setAuthChecked] = useState(false)

  // A registered donor/consumer is a website user too — surface a single
  // "My Portal" entry point when logged in, rather than duplicating the
  // portal's own navigation into the public site's header.
  useEffect(() => {
    const supabase = createClient()
    supabase.auth.getUser().then(async ({ data: { user } }) => {
      if (!user) { setAuthChecked(true); return }
      const [{ data: pu }, { data: au }] = await Promise.all([
        supabase.from('portal_users').select('id').eq('auth_user_id', user.id).eq('is_active', true).maybeSingle(),
        supabase.from('admin_users').select('id').eq('auth_user_id', user.id).eq('is_active', true).maybeSingle(),
      ])
      if (pu) setIsPortalUser(true)
      if (au) setIsStaffUser(true)
      setAuthChecked(true)
    })
  }, [])

  return (
    <>
      <header className="bg-dp-primary sticky top-0 z-50 w-full">
        <div className="max-w-[1200px] mx-auto w-full px-6 py-3.5 flex items-center justify-between gap-3">
          {/* Menu button sits on the LEFT, next to the logo, so it points at
              the drawer that slides in from the left — it used to be on the
              far right, which made the panel appear to come from nowhere. */}
          <div className="flex items-center gap-2.5 min-w-0">
            <button
              className="lg:hidden text-white p-1.5 -ms-1.5 shrink-0"
              onClick={() => setMobileOpen(true)}
              aria-label="Open menu"
            >
              <Menu size={26} />
            </button>
            {/* Logo — tagline only shows once there's room to spare (xl+),
                so it never competes with the nav for space at lg. */}
            <div className="shrink-0 relative z-10 bg-dp-primary pe-2">
              <Link href="/" className="font-heading text-[28px] font-bold leading-[34px] text-white tracking-tight">
                {site.name}
              </Link>
              <p className="text-white/60 text-[12px] font-sans hidden xl:block">
                {t('y.villageTransparency')}
              </p>
            </div>
          </div>

          {/* Desktop Nav — every link rendered directly, no "More" trigger.
              flex-1 + min-w-0 + scroll is still the fallback if this ever
              doesn't fit (justify-start means overflow pushes off the END
              of the list, scrollable, not hidden under the logo like
              before) — but the real fix for actually fitting is freeing up
              width elsewhere: Facebook is gone and the WhatsApp button's
              text is shorter (see Right Actions below), and the gap here
              is tighter than it was. */}
          <nav className="hidden lg:flex flex-1 min-w-0 justify-start items-center gap-2 xl:gap-3.5 overflow-x-auto hide-scrollbar relative z-0 ps-3">
            {visibleNavLinks.map((link) => {
              const isActive = pathname === link.href
              return (
                <Link
                  key={link.href}
                  href={link.href}
                  className={
                    isActive
                      ? 'text-[#86f8c9] font-bold border-b-2 border-[#86f8c9] pb-1 text-[12.5px] xl:text-[13.5px] font-sans tracking-[0.02em] whitespace-nowrap'
                      : 'text-white/80 hover:text-white transition-colors text-[12.5px] xl:text-[13.5px] font-sans tracking-[0.02em] whitespace-nowrap'
                  }
                >
                  {t(link.tKey, link.label)}
                </Link>
              )
            })}
          </nav>

          {/* Right Actions — Login/My Portal is deliberately last, the true
              rightmost item, not sandwiched between the nav and the
              WhatsApp/language buttons. The corner a visitor already
              expects their own identity in on any site. Facebook's own
              icon button used to sit here too; dropped to give the nav
              row more width to work with. */}
          <div className="flex items-center gap-1.5 shrink-0">
            {/* WhatsApp's own brand green (#25D366) — deliberately distinct
                from the site's teal so it reads as "this opens WhatsApp",
                not as another site action. Joins the committee's community
                group (not a 1:1 chat) — the floating button on every page
                is the direct "chat with us" contact instead. Sized down
                (padding, icon, text) to give the nav row more room. */}
            {/* h-[32px] explicit, same escape hatch LanguageToggle already
                uses (see its own comment) and for the same reason: these
                three sit in one row, and a plain py-1.5-driven natural
                height drifts a couple of px under Urdu (the html[lang='ur']
                a { line-height, padding-bottom } rule in globals.css) while
                the toggle's fixed height never moves — real report,
                2026-09-24, "WhatsApp/Login buttons not aligned with the
                toggle". Explicit height on all three removes the drift
                instead of chasing it with more line-height tuning. */}
            {site.whatsappGroupLink && (
              <a
                href={site.whatsappGroupLink}
                target="_blank"
                rel="noopener noreferrer"
                className="hidden md:flex items-center gap-1 h-[32px] bg-[#25D366] text-white px-2.5 rounded-lg font-sans text-[12px] font-semibold tracking-[0.02em] hover:bg-[#1ebe5a] transition-all active:scale-95 whitespace-nowrap"
              >
                <MessageCircle size={14} />
                {t('site.joinGroup')}
              </a>
            )}
            {/* Sits where the old dead "EN/UR" placeholder was, so the
                control is where people were already looking for it — that one
                had no handler and never switched anything. Hidden on the
                narrowest phones, where the mobile drawer carries its own. */}
            <span className="hidden sm:block"><LanguageToggle compact /></span>
            {isStaffUser ? (
              <Link
                href="/admin"
                className="hidden md:flex items-center gap-1 h-[32px] bg-sky-600 text-white px-2.5 rounded-lg font-sans text-[12px] font-semibold tracking-[0.02em] hover:bg-sky-700 transition-all active:scale-95 whitespace-nowrap"
              >
                <UserCircle2 size={14} />
                {t('site.adminPanel')}
              </Link>
            ) : isPortalUser ? (
              <Link
                href="/portal"
                className="hidden md:flex items-center gap-1 h-[32px] bg-amber-500 text-white px-2.5 rounded-lg font-sans text-[12px] font-semibold tracking-[0.02em] hover:bg-amber-600 transition-all active:scale-95 whitespace-nowrap"
              >
                <UserCircle2 size={14} />
                {t('site.myPortal')}
              </Link>
            ) : authChecked ? (
              <Link
                href="/portal/login"
                className="hidden md:flex items-center gap-1 h-[32px] border border-white/40 text-white px-2.5 rounded-lg font-sans text-[12px] font-semibold tracking-[0.02em] hover:bg-white/10 hover:border-white/70 transition-all active:scale-95 whitespace-nowrap"
              >
                <UserCircle2 size={14} />
                {t('site.login')}
              </Link>
            ) : (
              <span className="hidden md:block h-[32px] w-[72px]" aria-hidden="true" />
            )}
            {/* Real ask, 2026-10-01: "move the online users button on the
                same row where dhab pari is written there is much place is
                exist there at the far right side" — it used to sit under
                the logo on the left; most of the right-actions items here
                are hidden below md/sm, which is exactly the empty space
                being pointed at, so this one stays visible at every
                width, true rightmost item in the row. */}
            <div className="text-white/90 text-[10.5px] font-sans">
              <OnlineUsersBadge />
            </div>
          </div>
        </div>
      </header>

      <MobileNav
        open={mobileOpen}
        onClose={() => setMobileOpen(false)}
        navLinks={visibleNavLinks}
        isPortalUser={isPortalUser}
        isStaffUser={isStaffUser}
      />
    </>
  )
}
