'use client'

// Shared app shell for the Transport design-brief re-skin (2026-12-23):
// driver home, terminal departures board, owner/fleet-manager overview,
// accountant, admin Transport overview. One real nav model reused by
// every one of those screens instead of each page hand-rolling its own
// chrome — same reuse precedent as PortalSidebar/AdminSidebar elsewhere
// in the app, just a deliberately smaller, Transport-only token set (see
// globals.css's "Transport design system" section) and an RTL-aware
// sidebar (logical start/end, not hardcoded left/right — a real,
// intentional difference from PortalSidebar, which pins itself to the
// physical left on purpose so donors never relearn where the menu is;
// these are newer, narrower-audience screens with no such history to
// preserve).
//
// navItems drives THREE renderings from one list: the permanent desktop
// sidebar (all items), the phone bottom nav (first 4-5 — "nothing
// floating over content" per the brief, so this is the one persistent
// phone nav, not a floating button), and the phone drawer (all items,
// opened via the hamburger TransportTopBar renders — see
// useTransportDrawer below).

import { createContext, useContext, useState } from 'react'
import Link from 'next/link'
import Image from 'next/image'
import { usePathname } from 'next/navigation'
import { LogOut, X } from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { SITE } from '@/lib/constants'

export interface TransportNavItem {
  href: string
  label: string
  icon: LucideIcon
  badge?: number
}

const TransportDrawerContext = createContext<(() => void) | null>(null)
// A screen's own TopBar renders the hamburger; the Shell around it owns
// the open/close state. Same split as PortalMobileNavContext, just
// self-contained in this one file since nothing else needs it yet.
export function useTransportDrawer() {
  return useContext(TransportDrawerContext)
}

interface TransportShellProps {
  navItems: TransportNavItem[]
  roleLabel: string
  userName?: string
  onLogout: () => void
  children: React.ReactNode
  // Dec-26 relayed order, Part 3: /admin/transport moved from its own
  // standalone route into admin/(dashboard), which already has its own
  // real nav (AdminSidebar) -- rendering this shell's own desktop aside/
  // phone drawer/bottom nav on top of that would be a second, redundant
  // navigation system stacked next to the first. embedded=true keeps the
  // .tr-shell token scope (page content below still reads var(--color-
  // tr-*)) and the page's own TopBar, but skips every piece of this
  // shell's OWN chrome; no TransportDrawerContext means TransportTopBar's
  // hamburger correctly renders nothing (useTransportDrawer() returns
  // null), since AdminSidebar's own hamburger already covers mobile nav.
  // transport-preview (the design-system reference page) is NOT this and
  // keeps the full standalone shell.
  embedded?: boolean
}

export function TransportShell({ navItems, roleLabel, userName, onLogout, children, embedded }: TransportShellProps) {
  const { isUrdu, t } = useLocale()
  const pathname = usePathname()
  const [drawerOpen, setDrawerOpen] = useState(false)
  const bottomItems = navItems.slice(0, 5)
  const dir = isUrdu ? 'rtl' : 'ltr'

  const isActive = (href: string) => pathname === href || pathname.startsWith(href + '/')

  const navRow = (item: TransportNavItem, onClick?: () => void) => {
    const Icon = item.icon
    const active = isActive(item.href)
    return (
      <Link
        key={item.href}
        href={item.href}
        onClick={onClick}
        className="flex items-center gap-3 px-4 py-3 min-h-[48px] rounded-xl tr-text-label font-sans transition-colors"
        style={active ? { background: 'var(--color-tr-accent)', color: '#fff', fontWeight: 700 } : { color: 'var(--color-tr-text-muted)' }}
      >
        <Icon size={20} strokeWidth={2} className="shrink-0" />
        <span className="min-w-0 truncate">{item.label}</span>
        {!!item.badge && item.badge > 0 && (
          <span className="ms-auto shrink-0 bg-red-600 text-white text-[11px] font-bold rounded-full min-w-[20px] h-5 px-1.5 flex items-center justify-center">
            {item.badge > 99 ? '99+' : item.badge}
          </span>
        )}
      </Link>
    )
  }

  // Logo + name block, shared by the desktop sidebar and the phone
  // drawer — Claude Duet's step 0 review wanted real branding at the
  // top, not just the logged-in user's own name. The app's icon asset
  // doubles as a plain square logo here rather than fetching a tenant's
  // configurable logoUrl (DocumentHeader's pattern) — that needs an
  // async branding-settings read this shared shell has no reason to own;
  // real per-tenant logos can replace this once a real screen needs one.
  const brandBlock = (
    <div className="flex items-center gap-2.5 px-4 pb-3">
      <Image src="/icons/icon-192.png" alt="" width={28} height={28} className="rounded-md shrink-0" />
      <span className="font-sans tr-text-body font-bold truncate" style={{ color: 'var(--color-tr-text)' }}>{SITE.nameUrdu}</span>
    </div>
  )

  if (embedded) {
    return (
      <div className="tr-shell" dir={dir} style={{ background: 'var(--color-tr-page-bg)' }}>
        {children}
      </div>
    )
  }

  return (
    <div className="tr-shell min-h-screen" dir={dir} style={{ background: 'var(--color-tr-page-bg)' }}>
      <div className="flex">
      {/* Desktop sidebar — logical start/end so it sits on the reading
          side in both languages, not pinned physically left like the
          donor portal's own sidebar.

          Claude Duet's step 0 recheck caught the previous `fixed
          inset-y-0` version still visually ending partway down a tall
          page, with logout floating mid-box — a `fixed` (or `sticky`
          with its own explicit height) element is deliberately capped
          to one viewport's height, which is correct for how a REAL
          user scrolling sees it, but means its white background can
          never visually cover a page taller than one screen in a
          single flattened capture. The outer <aside> below sets no
          height of its own, so as a flex sibling of the content column
          it simply stretches (flexbox's own default) to match
          whichever sibling is taller — covering the page's full content
          height the way a dashboard sidebar actually should. The INNER
          div is what's position: sticky, capped to one viewport
          (h-screen) — that's what stays pinned in view while a real
          user scrolls, with logout flex-pushed to ITS own bottom edge
          (the viewport's bottom, while stuck). */}
      <aside
        className="hidden md:block w-[220px] shrink-0 bg-white border-e z-30"
        style={{ borderColor: 'var(--color-tr-border)' }}
      >
        <div className="sticky top-0 h-screen flex flex-col py-5">
          {brandBlock}
          <div className="px-4 pb-4 mb-2 border-b" style={{ borderColor: 'var(--color-tr-border)' }}>
            <p className="font-sans tr-text-label font-bold truncate" style={{ color: 'var(--color-tr-text)' }}>{userName ?? '—'}</p>
            <p className="font-sans tr-text-label truncate" style={{ color: 'var(--color-tr-text-muted)' }}>{roleLabel}</p>
          </div>
          <nav className="flex-1 space-y-1 px-2 overflow-y-auto">{navItems.map((item) => navRow(item))}</nav>
          <div className="px-2 pt-2">
            <button
              onClick={onLogout}
              className="w-full flex items-center justify-center gap-2 py-2.5 min-h-[48px] rounded-xl tr-text-label font-sans font-semibold cursor-pointer text-red-600 hover:bg-red-50"
            >
              <LogOut size={18} /> {t('nav.logout')}
            </button>
          </div>
        </div>
      </aside>

      {/* Phone drawer */}
      {drawerOpen && (
        <div className="fixed inset-0 bg-black/50 z-[200] md:hidden" onClick={() => setDrawerOpen(false)} />
      )}
      <aside
        className="fixed inset-y-0 start-0 w-[260px] bg-white z-[201] md:hidden flex flex-col py-5 transition-transform duration-200 ease-in-out"
        style={{ transform: drawerOpen ? 'translateX(0)' : (isUrdu ? 'translateX(100%)' : 'translateX(-100%)'), paddingTop: 'calc(env(safe-area-inset-top, 0px) + 20px)' }}
      >
        <div className="flex items-start justify-between gap-2">
          <div className="flex-1 min-w-0">
            {brandBlock}
            <div className="px-4 pb-4 mb-2 border-b" style={{ borderColor: 'var(--color-tr-border)' }}>
              <p className="font-sans tr-text-label font-bold truncate" style={{ color: 'var(--color-tr-text)' }}>{userName ?? '—'}</p>
              <p className="font-sans tr-text-label truncate" style={{ color: 'var(--color-tr-text-muted)' }}>{roleLabel}</p>
            </div>
          </div>
          <button
            onClick={() => setDrawerOpen(false)}
            aria-label="مینو بند کریں"
            className="shrink-0 min-w-[48px] min-h-[48px] flex items-center justify-center cursor-pointer"
            style={{ color: 'var(--color-tr-text-muted)' }}
          >
            <X size={22} />
          </button>
        </div>
        <nav className="flex-1 space-y-1 px-2 overflow-y-auto">{navItems.map((item) => navRow(item, () => setDrawerOpen(false)))}</nav>
        <div className="px-2 pt-2">
          <button
            onClick={onLogout}
            className="w-full flex items-center justify-center gap-2 py-2.5 min-h-[48px] rounded-xl tr-text-label font-sans font-semibold cursor-pointer text-red-600 hover:bg-red-50"
          >
            <LogOut size={18} /> {t('nav.logout')}
          </button>
        </div>
      </aside>

      <TransportDrawerContext.Provider value={() => setDrawerOpen(true)}>
        <div className="flex-1 min-w-0 pb-20 md:pb-0">{children}</div>
      </TransportDrawerContext.Provider>
      </div>

      {/* Phone bottom nav — the one persistent phone nav; nothing else
          floats over content on these screens. */}
      <nav
        className="fixed bottom-0 inset-x-0 z-30 md:hidden bg-white border-t grid"
        style={{ borderColor: 'var(--color-tr-border)', gridTemplateColumns: `repeat(${bottomItems.length}, minmax(0, 1fr))`, paddingBottom: 'env(safe-area-inset-bottom, 0px)' }}
      >
        {bottomItems.map((item) => {
          const Icon = item.icon
          const active = isActive(item.href)
          return (
            <Link key={item.href} href={item.href} className="flex flex-col items-center gap-0.5 py-2 min-h-[48px] justify-center relative px-1 min-w-0">
              <Icon size={20} strokeWidth={2} color={active ? 'var(--color-tr-accent)' : 'var(--color-tr-text-muted)'} />
              <span className="font-sans tr-text-label w-full text-center truncate" style={{ color: active ? 'var(--color-tr-accent)' : 'var(--color-tr-text-muted)', fontWeight: active ? 700 : 500 }}>
                {item.label}
              </span>
              {!!item.badge && item.badge > 0 && (
                <span className="absolute top-1 end-[22%] bg-red-600 text-white text-[9px] font-bold rounded-full min-w-[15px] h-[15px] px-1 flex items-center justify-center">
                  {item.badge > 9 ? '9+' : item.badge}
                </span>
              )}
            </Link>
          )
        })}
      </nav>
    </div>
  )
}
