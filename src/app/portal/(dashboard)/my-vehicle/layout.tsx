'use client'

// Shared shell for every driver screen, rebuilt to the new "Dhab Pari
// Mobility" design (dhab-pari-mobility.html) — the file's own driver app
// has exactly 4 tabs (Home / Jobs / Earnings / Vehicle, its own
// `nav()` function for `S.role==='driver'`), reached via a header +
// bottom nav identical in spirit to the rider side's MobilityHeader/
// MobilityBottomNav. The old wide tab-rail (one tab per booking type:
// adda/routes/trips/requests/delivery/weekend/catalog/hourly/shadi/
// equipment/deliveries) is gone — those screens still exist at their own
// routes, now reached by tapping a row on the new Jobs tab (or a link
// from Vehicle for the settings-only ones), exactly how the file's own
// order rows open a detail page rather than living on the nav itself.
//
// The vehicle-name/online-toggle/city-presence header that used to be
// persistent chrome on every tab moved into the new Home page's body —
// the file's own driver:home screen owns that card, not its chrome.

import { useEffect, useState } from 'react'
import { usePathname, useRouter, useSearchParams } from 'next/navigation'
import Link from 'next/link'
import { Clock3 } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { MobilityHeader } from '@/components/mobility/MobilityHeader'
import { DriverMobilityNav } from '@/components/mobility/DriverMobilityNav'
import { DriverJobsBadgeProvider, useDriverJobsBadge } from '@/components/mobility/DriverJobsBadgeContext'
import { useVehicleLocationRefresh } from '@/hooks/useVehicleLocationRefresh'
import { DriverShuffleFloatingButton } from '@/components/mobility/DriverShuffleFloatingButton'

interface Vehicle {
  id: string; owner_name: string; vehicle_type: string; commission_mode: string
  delivers: boolean; offers_hourly: boolean; offers_shadi: boolean; is_online: boolean
  offers_equipment: boolean; offers_rental: boolean; fleet_id: string | null
}

function Chrome({ children }: { children: React.ReactNode }) {
  const { isUrdu } = useLocale()
  const { count } = useDriverJobsBadge()
  return (
    // Same desktop-width fix as marketplace/(mobility)/layout.tsx — see
    // its comment (including the 2026-10-17 md:max-w-none change, kept
    // in sync here too). Kept in sync deliberately rather than factored
    // into a shared wrapper, matching this file's own existing precedent
    // of a section owning its full chrome rather than sharing a generic
    // shell.
    <div className="min-h-[calc(100vh-1px)] bg-[#e5e2d0] sm:py-5 -m-4 sm:-m-6 md:-m-10">
      <div dir={isUrdu ? 'rtl' : 'ltr'} className="sm:max-w-[460px] md:max-w-none bg-[#F9F9F6] min-h-[calc(100vh-1px)] sm:min-h-[calc(100vh-40px)] sm:shadow-[0_25px_50px_-12px_rgba(0,0,0,.35)]">
        <MobilityHeader />
        {/* Same real bug as fleet/layout.tsx: the floating WhatsApp
            button sits above the bottom nav, not flush with it — pb-24
            only cleared the nav, leaving the last right-column card
            hidden behind the WhatsApp bubble. */}
        <div className="p-3.5 pb-36">{children}</div>
      </div>
      <DriverShuffleFloatingButton />
      <DriverMobilityNav jobsBadge={count} />
    </div>
  )
}

export default function MyVehicleLayout({ children }: { children: React.ReactNode }) {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const pathname = usePathname()
  const router = useRouter()
  const supabase = createClient()
  // The registration form is its own standalone page — a driver with no
  // vehicle yet lands here deliberately, so it must render on its own
  // (no shared chrome, and none of this layout's own "you need to
  // register" guard, which would otherwise just show the same prompt
  // again instead of the actual form).
  const isRegisterPage = pathname === '/portal/my-vehicle/register'
  // 865/866: "Bus Management" (fleet/vehicles) links a fleet owner/staff
  // member into catalog's ?vehicle=<id> fetch-by-id path, and into
  // routes' own pre-existing fleet-vehicle switcher, even when they have
  // no personal vehicle of their own — the redirect-to-fleet guard below
  // used to fire first and bounce them straight back out before either
  // page ever rendered, both confirmed live dead links.
  const searchParams = useSearchParams()
  const isCatalogPage = pathname === '/portal/my-vehicle/catalog'
  const isRoutesPage = pathname === '/portal/my-vehicle/routes'
  // 983: real bug this exposed — an equipment fleet's own bound employee-
  // driver (not the owner) got bounced to /portal/drive, a bus/route-only
  // screen with nothing equipment-related on it at all, same as every
  // other my-vehicle page below. Unlike those, the equipment pages are
  // already correctly driver-safe server-side (can_manage_vehicle covers
  // the bound driver) and client-side (both show their own "not an
  // operator" copy when there's really no vehicle) — so, same precedent
  // as isRoutesPage/isCatalogPage above, they're exempted from that redirect.
  const isEquipmentPage = pathname.startsWith('/portal/my-vehicle/equipment')
  const catalogByIdVehicleId = isCatalogPage ? searchParams.get('vehicle') : null
  const [fleetOnlyNoOwnVehicle, setFleetOnlyNoOwnVehicle] = useState(false)
  const bypassChrome = !!catalogByIdVehicleId || fleetOnlyNoOwnVehicle

  const [vehicle, setVehicle] = useState<Vehicle | null>(null)
  const [loading, setLoading] = useState(true)
  const [regStatus, setRegStatus] = useState<{ status: string; rejection_reason: string | null } | null>(null)

  const VEHICLE_FIELDS = 'id, owner_name, vehicle_type, commission_mode, delivers, offers_hourly, offers_shadi, offers_rental, is_online, offers_machinery, offers_tractor, offers_loader, fleet_id'
  useEffect(() => {
    if (!user) return
    if (catalogByIdVehicleId) { setLoading(false); return }
    // C1, Dec 27 fix order: a retired (is_active = false) personal vehicle
    // was still picked up here as "the owner's vehicle" -- found live via a
    // real stray QA fixture wired to a fleet owner's own account, which put
    // them on this single-vehicle chrome for a dead vehicle instead of
    // /portal/fleet. A retired vehicle counts as no personal vehicle.
    supabase.from('vehicles').select(VEHICLE_FIELDS).eq('portal_user_id', user.id).eq('is_active', true).maybeSingle().then(async ({ data: own }) => {
      // 860: this used to fall back to "the fleet's first vehicle" for an
      // owner/staff member with no vehicle of their own, which is the bug
      // that got reported — it put the fleet OWNER inside the single-
      // driver shell, badged as that vehicle's driver. A fleet owner/
      // staff member now gets their own separate shell at /portal/fleet
      // (fleet/layout.tsx) instead; this layout only ever renders for
      // someone who actually has a personal vehicle of their own.
      if (!own) {
        const { data: managed } = await supabase.rpc('my_managed_fleet')
        const hasFleet = !!(managed as { fleet_id: string } | null)?.fleet_id
        if (hasFleet && isRoutesPage) {
          setFleetOnlyNoOwnVehicle(true)
          setLoading(false)
          return
        }
        if (hasFleet) {
          router.replace('/portal/fleet')
          return
        }
        supabase.rpc('my_vehicle_registration_status').then(({ data: rs }) => setRegStatus(rs ?? null))
      } else if (own.fleet_id) {
        // 893: a fleet's employee-driver no longer has any admin rights
        // on these owner-oriented pages (route create/edit/close,
        // catalog, documents all now correctly reject them server-
        // side) — so they don't belong on this chrome at all, only the
        // fleet owner who happens to also personally drive their own
        // fleet vehicle does. my_managed_fleet's is_owner distinguishes
        // the two exactly.
        const { data: managed } = await supabase.rpc('my_managed_fleet')
        const isOwner = !!(managed as { is_owner: boolean } | null)?.is_owner
        if (!isOwner && !isEquipmentPage) {
          router.replace('/portal/drive')
          return
        }
      }
      // Shown behind one combined flag — the 3 equipment verticals share
      // a single driver-side screen (my-vehicle/equipment), not a tab
      // each, since most vehicles only ever offer one or two of them.
      setVehicle(own ? { ...own, offers_equipment: !!(own.offers_machinery || own.offers_tractor || own.offers_loader) } : own)
      setLoading(false)
    })
  }, [user]) // eslint-disable-line react-hooks/exhaustive-deps

  // Registration is a one-time, admin-reviewed snapshot (category,
  // color, model, documents) — a driver who already has an approved
  // vehicle has no in-app link to this URL, but could still land on it
  // via a stale bookmark/back-button. Without this redirect they'd see
  // the full blank form again (the backend RPC does reject a resubmit,
  // but only after they fill it in and hit submit — confusing, and
  // looks exactly like "the app lets me re-edit my car's category").
  useEffect(() => {
    if (isRegisterPage && !loading && vehicle) router.replace('/portal/my-vehicle/vehicle')
  }, [isRegisterPage, loading, vehicle]) // eslint-disable-line react-hooks/exhaustive-deps

  if (isRegisterPage) {
    if (loading || vehicle) return <div className="text-center py-12"><LoadingDots /></div>
    return <>{children}</>
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>

  if (bypassChrome) {
    return (
      <div className="min-h-[calc(100vh-1px)] bg-[#e5e2d0] sm:py-5 -m-4 sm:-m-6 md:-m-10">
        <div dir={isUrdu ? 'rtl' : 'ltr'} className="sm:max-w-[460px] md:max-w-none bg-[#F9F9F6] min-h-[calc(100vh-1px)] sm:min-h-[calc(100vh-40px)] sm:shadow-[0_25px_50px_-12px_rgba(0,0,0,.35)]">
          <MobilityHeader />
          <div className="p-3.5 pb-10">{children}</div>
        </div>
      </div>
    )
  }

  if (!vehicle) {
    if (regStatus?.status === 'pending') {
      return (
        <div dir={isUrdu ? 'rtl' : 'ltr'} className="text-center py-12 max-w-md mx-auto">
          <Clock3 size={28} className="text-amber-600 mx-auto mb-2" />
          <p className="font-sans text-[14px] font-bold text-[#1e293b]">{t('vr.pendingTitle')}</p>
          <p className="font-sans text-[13px] text-[#64748b] mt-1">{t('vr.pendingBody')}</p>
        </div>
      )
    }
    return (
      <div dir={isUrdu ? 'rtl' : 'ltr'} className="text-center py-12 max-w-md mx-auto">
        {regStatus?.status === 'rejected' && (
          <p className="font-sans text-[12.5px] text-[#b91c1c] mb-3">{t('vr.previouslyRejectedTitle')}: {regStatus.rejection_reason}</p>
        )}
        <p className="font-sans text-[13.5px] text-[#64748b] mb-3">{t('cm.noVehicleLinked')}</p>
        <Link href="/portal/my-vehicle/register" className="inline-flex items-center gap-1.5 px-4 py-2.5 bg-[#166534] text-white rounded-xl font-sans text-[13.5px] font-semibold">
          {t('vr.registerBtn')}
        </Link>
      </div>
    )
  }

  return (
    <DriverJobsBadgeProvider vehicleId={vehicle.id} vehicle={vehicle}>
      {/* The incoming-request popup itself is now mounted app-wide, at
          the portal dashboard's shared layout (DriverPendingRequestGate),
          so it fires no matter which page the driver is on — not just
          here. Removed from this layout 2026-11-06 to avoid a second,
          duplicate overlay/Realtime channel firing on top of that one
          whenever a driver happens to be on a my-vehicle page.
          useVehicleLocationRefresh stays here, see its own header
          comment — it used to live only on the Home tab and went stale
          the moment the driver navigated away. */}
      <LocationRefresher vehicleId={vehicle.id} isOnline={vehicle.is_online} />
      <Chrome>{children}</Chrome>
    </DriverJobsBadgeProvider>
  )
}

function LocationRefresher({ vehicleId, isOnline }: { vehicleId: string; isOnline: boolean }) {
  useVehicleLocationRefresh(vehicleId, isOnline)
  return null
}
