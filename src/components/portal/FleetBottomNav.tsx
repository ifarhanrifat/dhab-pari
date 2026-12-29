'use client'

// Dec 28 design order, Part 3: per-role bottom nav for the fleet shell
// (terminal staff / owner+manager / accountant — driver already has its
// own, see drive/page.tsx's inline tab bar; my_managed_fleet() excludes
// 'driver' entirely, so a driver can never reach fleet/layout.tsx in
// the first place). A FleetBottomNav existed once before and was
// removed 2026-11-17 for duplicating PortalSidebar's hamburger drawer
// (same 5 destinations, no room for the other ~10) — this one doesn't
// repeat that: it only carries the handful of destinations each role's
// own design-order spec names, and owner/manager's spec explicitly
// includes a "More" tab (not a route — opens that same drawer via
// usePortalMobileNavToggle, the exact hook MobilityHeader's own
// hamburger already uses) for everything else. Phone-only (md:hidden),
// matching MobilityBottomNav's own precedent — desktop already has the
// full sidebar.
import Link from 'next/link'
import { usePathname } from 'next/navigation'
import { LayoutGrid, Clock, Ticket, Wallet, Bus, CheckSquare, FileBarChart, Menu } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { usePortalMobileNavToggle } from '@/components/portal/PortalMobileNavContext'

export type FleetRole = 'owner' | 'fleet_manager' | 'terminal_staff' | 'accountant' | null

interface Tab { key: string; href?: string; Icon: typeof Clock; label: string; active: boolean; raised?: boolean; onClick?: () => void }

export function FleetBottomNav({ role, canEditCash = true }: { role: FleetRole; canEditCash?: boolean }) {
  const { t } = useLocale()
  const pathname = usePathname()
  const openMobileNav = usePortalMobileNavToggle()

  let tabs: Tab[]
  if (role === 'terminal_staff') {
    // Spec's own 5 tabs (Departures/Bookings/[Sell ticket]/Board/Cash)
    // assume separate sell-ticket and boarding screens — D4.2/D4.3,
    // not built yet (still Stage 4). Today both live on fleet/bookings,
    // so that's the one raised, primary-action middle tab for now;
    // this grows to the full 5 once those screens exist.
    tabs = [
      { key: 'departures', href: '/portal/fleet/departures', Icon: Clock, label: t('fn.departuresTab'), active: pathname === '/portal/fleet/departures' },
      { key: 'bookings', href: '/portal/fleet/bookings', Icon: Ticket, label: t('fn.sellTicketTab'), active: pathname === '/portal/fleet/bookings', raised: true },
      { key: 'cash', href: '/portal/fleet/cash', Icon: Wallet, label: t('fn.cashTab'), active: pathname === '/portal/fleet/cash' },
    ]
  } else if (role === 'accountant') {
    tabs = [
      { key: 'cash', href: '/portal/fleet/cash', Icon: Wallet, label: t('fn.cashTab'), active: pathname === '/portal/fleet/cash' },
      { key: 'approvals', href: '/portal/fleet/payment-approvals', Icon: CheckSquare, label: t('fn.approvalsTab'), active: pathname === '/portal/fleet/payment-approvals' },
      { key: 'expenses', href: '/portal/fleet/expenses', Icon: FileBarChart, label: t('fn.expensesTab'), active: pathname === '/portal/fleet/expenses' },
      { key: 'reports', href: '/portal/fleet/reports', Icon: LayoutGrid, label: t('fn.reportsTab'), active: pathname === '/portal/fleet/reports' },
    ]
  } else if (role === 'owner' || role === 'fleet_manager') {
    tabs = [
      { key: 'overview', href: '/portal/fleet', Icon: LayoutGrid, label: t('fn.overviewTab'), active: pathname === '/portal/fleet' },
      { key: 'departures', href: '/portal/fleet/departures', Icon: Clock, label: t('fn.departuresTab'), active: pathname === '/portal/fleet/departures' },
      { key: 'buses', href: '/portal/fleet/vehicles', Icon: Bus, label: t('fn.busesTab'), active: pathname === '/portal/fleet/vehicles' },
      // B20, Dec 29 fix order: a fleet_manager with no cash permission
      // still saw this tab, which only ever opened cash/page.tsx's own
      // FleetNoAccess screen (H10 gated the page, not this nav).
      ...(canEditCash ? [{ key: 'cash', href: '/portal/fleet/cash', Icon: Wallet, label: t('fn.cashTab'), active: pathname === '/portal/fleet/cash' }] : []),
      { key: 'more', Icon: Menu, label: t('fn.moreTab'), active: false, onClick: openMobileNav ?? undefined },
    ]
  } else {
    return null
  }

  return (
    <nav className="fixed bottom-0 inset-x-0 z-40 md:hidden">
      <div className="grid bg-white border-t border-dp2-card-border" style={{ gridTemplateColumns: `repeat(${tabs.length}, minmax(0, 1fr))` }}>
        {tabs.map((tab) => {
          const content = (
            <>
              <span className={tab.raised ? 'flex items-center justify-center w-11 h-11 rounded-full -mt-5 shadow-[0_4px_10px_rgba(0,0,0,.2)]' : 'flex items-center justify-center'}
                style={tab.raised ? { background: 'linear-gradient(135deg,#005A36,#166534)' } : undefined}>
                <tab.Icon size={tab.raised ? 20 : 19} strokeWidth={tab.active ? 2.25 : 2} color={tab.raised ? '#fff' : tab.active ? '#005A36' : '#94a3b8'} />
              </span>
              <span className="font-sans text-[10px] leading-tight text-center" style={{ color: tab.active ? '#005A36' : '#94a3b8', fontWeight: tab.active ? 700 : 500 }}>{tab.label}</span>
            </>
          )
          const cls = 'flex flex-col items-center gap-0.5 py-2.5 cursor-pointer'
          return tab.href ? (
            <Link key={tab.key} href={tab.href} className={cls}>{content}</Link>
          ) : (
            <button key={tab.key} type="button" onClick={tab.onClick} className={cls}>{content}</button>
          )
        })}
      </div>
    </nav>
  )
}
