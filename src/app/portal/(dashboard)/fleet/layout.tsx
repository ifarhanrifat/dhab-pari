'use client'

// 860: the fleet owner/staff shell, a direct sibling of my-vehicle's own
// layout.tsx — same MobilityHeader + padded phone-width body, but (as of
// 2026-11-17) navigated only through the header's hamburger drawer
// (PortalSidebar's fleetChildren), not a second bottom tab bar — see the
// comment on Chrome below. No vehicle-registration/online-toggle concerns
// at all (those are driver concepts, not fleet-owner ones). This is the
// actual fix for "admin is mentioned as a driver" — an owner/staff member
// lands here, never inside my-vehicle's single-vehicle driver shell,
// regardless of whether they also happen to personally drive one of the
// fleet's vehicles (my-vehicle/layout.tsx's old "fall back to the fleet's
// first vehicle" hack is removed in the same pass as this file's addition).

import { useEffect, useState } from 'react'
import { usePathname } from 'next/navigation'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { MobilityHeader } from '@/components/mobility/MobilityHeader'
import { FleetNoAccess } from '@/components/portal/FleetPanel'
import { FleetBottomNav, type FleetRole } from '@/components/portal/FleetBottomNav'

function Chrome({ children, fleetRole, canEditCash }: { children: React.ReactNode; fleetRole: FleetRole; canEditCash: boolean }) {
  const { isUrdu } = useLocale()
  const pathname = usePathname()
  // Recheck, 2026-12-23, item 1 / item 14, 2026-12-24: scoped to just
  // the pages that now put a bell in their own page header the way
  // departures/page.tsx first did (bookings, cash, payment-approvals
  // now do too) — every other fleet page still needs this bar's own
  // bell/language toggle at desktop width.
  // Item 4.7, Dec 28: added the owner overview (/portal/fleet) itself,
  // the page named directly in the live complaint about an "empty
  // green bar on desktop" — it now carries its own bell in-page too.
  const hideHeaderAtLg = ['/portal/fleet', '/portal/fleet/departures', '/portal/fleet/bookings', '/portal/fleet/cash', '/portal/fleet/payment-approvals'].includes(pathname)
  return (
    // 2026-11-25: desktop-only de-"floating card" pass — below md this
    // is untouched (the tan backdrop + shadowed white card reads fine
    // as a phone-width screen); at md+ the same frame just got wider,
    // which on a real desktop monitor reads as an oversized app
    // screenshot rather than a real desktop page (the one thing every
    // real fleet-ops console — SAFAR included — never does). At md+ the
    // tan backdrop, shadow and edge-to-edge negative margins are
    // dropped so fleet content sits flush inside the dashboard's own
    // sidebar+padding chrome, same as every other admin page in the app.
    <div className="min-h-[calc(100vh-1px)] md:min-h-0 bg-[#e5e2d0] md:bg-transparent sm:py-5 md:py-0 -m-4 sm:-m-6 md:m-0">
      <div dir={isUrdu ? 'rtl' : 'ltr'} className="sm:max-w-[460px] md:max-w-none bg-[#F9F9F6] md:bg-transparent min-h-[calc(100vh-1px)] sm:min-h-[calc(100vh-40px)] md:min-h-0 sm:shadow-[0_25px_50px_-12px_rgba(0,0,0,.35)] md:shadow-none">
        {/* B11, Dec 29 fix order: the shared bar's own rider/marketplace
            tagline ("Rides, Shopping and Machinery") reads out of place
            for fleet staff at every fleet page, not just the ones that
            also drop the bar above lg. */}
        <MobilityHeader hideAtLg={hideHeaderAtLg} hideSubtitle />
        {/* Dec 28 design order, Part 3: FleetBottomNav is back, but not
            as the same duplicate that got it removed 2026-11-17 (its 5
            tabs were a full copy of the hamburger drawer's own 5-of-15
            destinations). This one carries only each role's handful of
            spec'd destinations, with a "More" tab (owner/manager) that
            opens that same drawer for everything else instead of
            re-listing it — one source of truth, not two. pb restored
            on phone to clear it; unaffected at md+, where it doesn't
            render at all (sidebar already covers every destination). */}
        <div className="p-3.5 pb-24 md:p-0 md:pt-5 md:pb-0">{children}</div>
      </div>
      <FleetBottomNav role={fleetRole} canEditCash={canEditCash} />
    </div>
  )
}

export default function FleetLayout({ children }: { children: React.ReactNode }) {
  const { user, loading: userLoading } = usePortalUser()
  const { t } = useLocale()
  const pathname = usePathname()
  const supabase = createClient()
  const [checked, setChecked] = useState(false)
  const [isManager, setIsManager] = useState(false)
  const [fleetRole, setFleetRole] = useState<FleetRole>(null)
  const [canEditCash, setCanEditCash] = useState(false)

  useEffect(() => {
    if (!user) return
    supabase.rpc('my_managed_fleet').then(({ data }) => {
      const managed = data as { fleet_id?: string; is_owner?: boolean; role?: string; can_edit_cash?: boolean } | null
      setIsManager(!!managed?.fleet_id)
      // Same precedence PortalSidebar's own fleetRole already uses: an
      // owner who ALSO has a fleet_staff row (e.g. also tagged
      // fleet_manager) is still "owner" first.
      setFleetRole(managed?.is_owner ? 'owner' : (managed?.role as FleetRole) ?? null)
      // B20, Dec 29 fix order: a fleet_manager with no cash permission
      // still saw a "نقدی" (Cash) tab in the bottom nav that opened
      // cash/page.tsx's own FleetNoAccess screen -- the page itself was
      // already gated on can_edit_cash (H10), the nav just never knew
      // about that flag to hide the tab in the first place.
      setCanEditCash(managed?.is_owner || !!managed?.can_edit_cash)
      setChecked(true)
    })
  }, [user]) // eslint-disable-line react-hooks/exhaustive-deps

  // my_managed_fleet() returns null for someone with no fleet at all — the
  // Fleet tab in PortalSidebar only ever shows for a fleet owner/staff
  // member, but a stale link or bookmark could still land anyone here.
  //
  // Real bug found live, 2026-11-25: this redirect fired on the fleet
  // home page too, which is the ONLY place create_my_fleet's own form
  // lives (page.tsx's own `if (!fleetId)` branch) — so a brand new
  // portal_user had no way to ever create their first fleet at all; the
  // one page meant to onboard them bounced them straight back out
  // before it could render. Scoped the redirect to every OTHER fleet
  // page, which do assume an existing fleet_id and would otherwise show
  // a broken/empty state for someone with none.
  const isFleetHome = pathname === '/portal/fleet'

  if (userLoading || !checked) return <div className="text-center py-12"><LoadingDots /></div>
  // H10, overnight order Dec 28 (item 5): this used to router.replace
  // straight back to /portal with no explanation -- a rider following
  // a direct/bookmarked link to a fleet page just saw it vanish and
  // land somewhere else with nothing said about why. Same standard
  // no-access layout every role-gated fleet page already uses.
  if (!isManager && !isFleetHome) {
    return <Chrome fleetRole={null} canEditCash={false}><FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.notFleetMemberHint')} backHref="/portal" backLabel={t('x.backToPortal')} /></Chrome>
  }

  return <Chrome fleetRole={fleetRole} canEditCash={canEditCash}>{children}</Chrome>
}
