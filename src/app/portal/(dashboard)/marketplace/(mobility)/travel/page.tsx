'use client'

// Home screen of the new "Dhab Pari Mobility" design — rebuilt here
// (replacing the old marketplace/travel tile-list hub, not the
// top-level /marketplace two-pillar page, which stays untouched so
// Shops access isn't dropped).
//
// Real ask, 2026-10-21: "for the rider on the home page it will be a
// full map on which you will display all the features like start and
// destination, select go home, and then categories at the top, there
// is no need anything else on the home page." Rebuilt around that: a
// large, full-bleed map with the service-category belt floating over
// its top edge and the from/to search card floating over its bottom
// edge (the from/to picker sheets still expand inline inside that same
// card, unchanged) — the adda departure board and the routes list that
// used to fill the rest of this page are gone; both already have a
// real home of their own (the adda tile's own board, the route cards
// already reachable from results/shared).
//
// "Go Home" — confirmed with the user: find a ride BACK to the village
// today, reusing the standalone return-leg booking work (727/728/729)
// rather than inventing a second booking system. The rider says which
// city they're currently in; find_rides_home(city) returns today's
// routes/trip-offers whose return leg goes to this village with a free
// seat, booked at the full one-way fare (board_stop_id omitted —
// they're at the route's own far endpoint, not partway down a
// configured stop).

import { useEffect, useRef, useState } from 'react'
import Link from 'next/link'
import { useRouter, useSearchParams } from 'next/navigation'
import dynamic from 'next/dynamic'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { Search, Home as HomeIcon, Loader2, Pencil, MapPinned } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { usePortalUser } from '@/hooks/usePortalUser'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { MobilityServiceTile } from '@/components/mobility/MobilityServiceTile'
import { LocationPickerSheet, type PickedLocation } from '@/components/mobility/LocationPickerSheet'
import { TravelResultsPanel } from '@/components/mobility/TravelResultsPanel'
import type { MapPin as LeafletPin } from '@/components/shared/LeafletMap'
import { SITE } from '@/lib/constants'
import { RouteLabel } from '@/components/transport/RouteLabel'

function haversineKm(a: { lat: number; lng: number }, b: { lat: number; lng: number }) {
  const R = 6371, dLat = (b.lat - a.lat) * Math.PI / 180, dLng = (b.lng - a.lng) * Math.PI / 180
  const x = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * Math.PI / 180) * Math.cos(b.lat * Math.PI / 180) * Math.sin(dLng / 2) ** 2
  return R * 2 * Math.atan2(Math.sqrt(x), Math.sqrt(1 - x))
}

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

interface City { id: string; name: string; name_ur: string | null; lat: number | null; lng: number | null }
interface Adda { id: string; name: string; name_ur: string | null; lat: number | null; lng: number | null }
interface GoHomeResult {
  kind: 'route' | 'trip' | 'rental_return'; id: string; owner_name: string; vehicle_type: string; vehicle_number: string | null
  origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  approx_fare_pkr: number; seats_available: number; departure_time: string | null; travel_date: string
}
interface StandingRequest {
  id: string; city_id: string; city_name: string; city_name_ur: string | null
  origin_label: string; desired_time: string | null; expires_at: string
  status: 'open' | 'matched'; matched_kind: string | null; matched_id: string | null
}

function fmt(n: number) { return Number(n).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

// Real ask, 2026-10-21: "catagories must be displaying above the map not
// on the map and must be running like news belt" — moved out of the
// absolute overlay on the map's top edge into its own row above it, and
// made it auto-scroll continuously. Driven by `scrollLeft` in a rAF loop
// rather than a CSS transform/keyframe animation — the exact same choice
// AnnouncementBar's own ticker made (see its header comment) after a
// transform marquee confirmed invisible on a real production Android
// WebView for a wide track; this belt is shorter, but there's no reason
// to risk the same class of bug twice when the proven approach is right
// here to reuse. Paused on touchstart/mouseenter so a rider can actually
// tap a tile instead of it sliding out from under their finger — plain
// text tickers elsewhere never needed that since nothing in them is
// clickable.
function useAutoScrollBelt(rtl: boolean) {
  // A plain useRef here would only ever get checked inside a mount-only
  // effect — and this page gates its whole return behind `if (loading)
  // return <LoadingDots/>` until the cities/addas fetch resolves, so the
  // belt's own div doesn't exist in the tree on that first render. The
  // effect would run once, see a null ref forever, and never start the
  // loop (confirmed live: the belt rendered correctly but sat
  // completely still). A callback ref + state re-runs the effect the
  // instant the real node mounts, whenever that actually happens.
  const [node, setNode] = useState<HTMLDivElement | null>(null)
  const pausedRef = useRef(false)

  // Same RTL gotcha AnnouncementBar's own ticker already chased down:
  // Chromium clamps scrollLeft to <= 0 on an RTL-direction container, so
  // the sign of the per-frame write has to match that — and the `dir`
  // this depends on is set explicitly on the container in the JSX below
  // (never left to ambient context), so `rtl` here is always right.
  useEffect(() => {
    if (!node) return
    const contentWidth = node.scrollWidth / 2
    if (contentWidth <= 0) return
    const negative = rtl
    const PIXELS_PER_SECOND = 28
    let pos = 0
    let raf = 0
    let last = performance.now()
    function step(now: number) {
      const dt = (now - last) / 1000
      last = now
      if (!pausedRef.current) {
        pos = (pos + PIXELS_PER_SECOND * dt) % contentWidth
        node!.scrollLeft = negative ? -pos : pos
      }
      raf = requestAnimationFrame(step)
    }
    raf = requestAnimationFrame(step)
    return () => cancelAnimationFrame(raf)
  }, [node, rtl])

  // Real finding, 2026-10-28 (confirmed the hard way: dozens of scripted
  // taps on a real device kept missing tiles): resuming the instant
  // touchend fires put the belt moving again right as a tap's click
  // event was about to land, and even for a real thumb, "paused only
  // while your finger is literally down" doesn't leave enough room to
  // register what you're looking at and tap it. Resume now waits for a
  // few seconds of no further touches, reset on every new one, instead
  // of snapping back to motion the moment contact ends.
  useEffect(() => {
    if (!node) return
    let resumeTimer: ReturnType<typeof setTimeout> | null = null
    const clearResumeTimer = () => { if (resumeTimer) { clearTimeout(resumeTimer); resumeTimer = null } }
    const pause = () => { pausedRef.current = true; clearResumeTimer() }
    const scheduleResume = () => { clearResumeTimer(); resumeTimer = setTimeout(() => { pausedRef.current = false }, 3000) }
    node.addEventListener('mouseenter', pause)
    node.addEventListener('mouseleave', scheduleResume)
    node.addEventListener('touchstart', pause, { passive: true })
    node.addEventListener('touchend', scheduleResume)
    return () => {
      node.removeEventListener('mouseenter', pause)
      node.removeEventListener('mouseleave', scheduleResume)
      node.removeEventListener('touchstart', pause)
      node.removeEventListener('touchend', scheduleResume)
      clearResumeTimer()
    }
  }, [node])

  return setNode
}

const SERVICES = [
  // 4.1, Dec 24 review (R4): intercity bus routes had no tile anywhere
  // on this screen at all -- the existing buses/page.tsx browse+book
  // screen was only ever reachable via the bottom nav.
  { key: 'bus', emoji: '🚌', tint: '#fee2e2', href: '/portal/marketplace/buses' },
  { key: 'adda', emoji: '🚐', tint: '#dcfce7', href: '/portal/marketplace/adda' },
  { key: 'shared', emoji: '👥', tint: '#e0f2fe', href: '/portal/marketplace/shared' },
  { key: 'rental', emoji: '🚗', tint: '#f3e8ff', href: '/portal/marketplace/rental' },
  { key: 'purchase', emoji: '🛍️', tint: '#ffe4e6', href: '/portal/marketplace/city-purchase' },
  { key: 'parcel', emoji: '📦', tint: '#fef3c7', href: '/portal/marketplace/parcel' },
  { key: 'hourly', emoji: '⏱️', tint: '#e0e7ff', href: '/portal/marketplace/hourly' },
  { key: 'tractor', emoji: '🚜', tint: '#d1fae5', href: '/portal/marketplace/tractor' },
  { key: 'machine', emoji: '🏗️', tint: '#fde68a', href: '/portal/marketplace/machinery' },
  { key: 'wedding', emoji: '💍', tint: '#fce7f3', href: '/portal/marketplace/shadi' },
  { key: 'loading', emoji: '🚚', tint: '#ffedd5', href: '/portal/marketplace/loader' },
] as const

export default function MobilityHomePage() {
  const { t, isUrdu } = useLocale()
  const router = useRouter()
  const searchParams = useSearchParams()
  const supabase = createClient()
  const beltRef = useAutoScrollBelt(isUrdu)
  const { user, refresh: refreshUser } = usePortalUser()

  const [cities, setCities] = useState<City[]>([])
  const [origin, setOrigin] = useState<{ lat: number; lng: number; name: string; id: string } | null>(null)
  const [toCity, setToCity] = useState<City | null>(null)
  const [loading, setLoading] = useState(true)
  const [destPin, setDestPin] = useState<PickedLocation | null>(null)
  const [destFarFromCity, setDestFarFromCity] = useState(false)
  const [showOriginPicker, setShowOriginPicker] = useState(false)
  const [showDestPicker, setShowDestPicker] = useState(false)
  const [showHomePicker, setShowHomePicker] = useState(false)

  // "Go Home" — a separate small flow inside the same card: pick which
  // city you're currently in, see today's return-leg seats going back
  // to the village, book one directly from here.
  const [showGoHome, setShowGoHome] = useState(false)
  const [goHomeCity, setGoHomeCity] = useState<City | null>(null)
  const [goHomeLoading, setGoHomeLoading] = useState(false)
  const [goHomeResults, setGoHomeResults] = useState<GoHomeResult[] | null>(null)
  const [bookingId, setBookingId] = useState<string | null>(null)

  // Real ask, 2026-11-11: when nothing's going home right now, save the
  // request instead of showing a dead end — notify the rider the
  // moment a match appears (843's cron matcher + the existing push
  // pipeline), rather than making them keep checking back themselves.
  const [standingRequest, setStandingRequest] = useState<StandingRequest | null>(null)
  const [standingLoading, setStandingLoading] = useState(false)
  const [notifyOriginLabel, setNotifyOriginLabel] = useState('')
  const [notifyTime, setNotifyTime] = useState('')
  const [creatingStanding, setCreatingStanding] = useState(false)

  // Real ask, 2026-11-02: "find a ride" used to navigate to a separate
  // results screen — the list now appears on this same first screen
  // instead, by mounting TravelResultsPanel in place of the search card
  // rather than pushing a new route.
  const [results, setResults] = useState<{ toId: string; fromLat: string | null; fromLng: string | null; fromName: string | null } | null>(null)

  // Order 1 item 2.4: same small link buses/page.tsx now shows a
  // vehicle-owning rider, here too.
  const [ownsVehicle, setOwnsVehicle] = useState(false)
  useEffect(() => {
    if (!user) return
    supabase.from('vehicles').select('id').eq('portal_user_id', user.id).eq('is_active', true).maybeSingle()
      .then(({ data }) => setOwnsVehicle(!!data))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  useEffect(() => {
    supabase.from('cities').select('id, name, name_ur, lat, lng').eq('is_active', true).order('display_order').then(({ data }) => setCities(data ?? []))
    supabase.from('addas').select('id, name, name_ur, lat, lng').eq('is_active', true).order('name').then(({ data }) => {
      const main: Adda | null = data?.[0] ?? null
      if (main?.lat && main?.lng) setOrigin({ lat: main.lat, lng: main.lng, name: isUrdu && main.name_ur ? main.name_ur : main.name, id: main.id })
      setLoading(false)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  const findVehicles = () => {
    if (!toCity) return
    setResults({ toId: toCity.id, fromLat: origin ? String(origin.lat) : null, fromLng: origin ? String(origin.lng) : null, fromName: origin?.name ?? null })
  }

  const pins: LeafletPin[] = []
  if (origin) pins.push({ lat: origin.lat, lng: origin.lng, label: origin.name, color: '#005A36' })
  for (const c of cities) if (c.lat != null && c.lng != null) pins.push({ lat: c.lat, lng: c.lng, label: isUrdu && c.name_ur ? c.name_ur : c.name, color: c.id === toCity?.id ? '#D4AF37' : '#166534' })
  if (destPin) pins.push({ lat: destPin.lat, lng: destPin.lng, label: destPin.label, color: '#D4AF37' })

  // Real ask, 2026-11-03: "how will the rider know which system to
  // choose between Travel and Rental?" — Travel quietly snaps any pin
  // to the nearest configured city for pricing, which is honest for a
  // trip that really is "to that city" but silently wrong for a
  // specific venue (a wedding hall, a hospital) that just happens to be
  // near one. Catch that case right where the rider expresses it —
  // picking a destination that is genuinely far from every known city —
  // and point them at Rental (door-to-door, can wait for them) instead
  // of letting them book a city-level ride to the wrong effective
  // address and be confused later.
  const FAR_FROM_CITY_KM = 8
  const confirmDestPin = (loc: PickedLocation) => {
    setDestPin(loc)
    setShowDestPicker(false)
    const withCoords = cities.filter((c) => c.lat != null && c.lng != null)
    if (withCoords.length === 0) { setDestFarFromCity(false); return }
    const nearest = withCoords.reduce((best, c) => haversineKm(loc, { lat: c.lat!, lng: c.lng! }) < haversineKm(loc, { lat: best.lat!, lng: best.lng! }) ? c : best)
    setToCity(nearest)
    setDestFarFromCity(haversineKm(loc, { lat: nearest.lat!, lng: nearest.lng! }) > FAR_FROM_CITY_KM)
  }

  // Real ask, 2026-11-02: "ghar" in the destination belt — a personal
  // saved pin (this rider's own house), separate from the existing
  // "Go Home" flow (which asks which CITY you're in and finds an
  // existing return-leg seat; this instead books a direct ride straight
  // to a specific point, same as picking any other destination).
  const saveHome = async (loc: PickedLocation) => {
    setShowHomePicker(false)
    const { error } = await supabase.from('portal_users').update({ home_lat: loc.lat, home_lng: loc.lng, home_label: loc.label }).eq('id', user!.id)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    await refreshUser()
    confirmDestPin(loc)
  }
  const selectHome = () => {
    if (user?.home_lat == null || user?.home_lng == null) { setShowHomePicker(true); return }
    confirmDestPin({ lat: user.home_lat, lng: user.home_lng, label: user.home_label ?? t('mb.gharLabel') })
  }

  const openGoHome = async () => {
    setShowGoHome(true)
    setGoHomeCity(null)
    setGoHomeResults(null)
    setStandingLoading(true)
    const { data } = await supabase.rpc('my_open_ride_home_request')
    setStandingLoading(false)
    setStandingRequest((data as StandingRequest | null) ?? null)
  }

  const createStandingRequest = async () => {
    if (!goHomeCity) return
    if (notifyOriginLabel.trim() === '') { toast.error(t('mb.rideHomeOriginRequiredError')); return }
    setCreatingStanding(true)
    const desiredIso = notifyTime ? new Date(`${new Date().toISOString().slice(0, 10)}T${notifyTime}:00`).toISOString() : null
    const { error } = await supabase.rpc('create_ride_home_request', {
      p_city_id: goHomeCity.id, p_origin_label: notifyOriginLabel, p_desired_time: desiredIso,
    })
    setCreatingStanding(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mb.rideHomeNotifyMeSavedToast'))
    const { data: fresh } = await supabase.rpc('my_open_ride_home_request')
    setStandingRequest((fresh as StandingRequest | null) ?? null)
  }

  const cancelStandingRequest = async () => {
    if (!standingRequest) return
    setStandingLoading(true)
    const { error } = await supabase.rpc('cancel_ride_home_request', { p_id: standingRequest.id })
    setStandingLoading(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    setStandingRequest(null)
  }

  // Real ask, 2026-11-04: "when the one-way ride is finished in the
  // destination city, on the rate-the-driver screen show a link to go
  // back home" — that screen deep-links here with ?openGoHome=1 instead
  // of making the rider find this flow themselves. Fires once; the
  // param is stripped right after so a back/refresh doesn't reopen it.
  useEffect(() => {
    if (searchParams.get('openGoHome') !== '1') return
    openGoHome()
    router.replace('/portal/marketplace/travel')
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [searchParams])
  const pickGoHomeCity = async (c: City) => {
    setGoHomeCity(c)
    setGoHomeLoading(true)
    setNotifyOriginLabel(user?.home_label ?? '')
    setNotifyTime('')
    const { data, error } = await supabase.rpc('find_rides_home', { p_city_key: c.name })
    setGoHomeLoading(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    setGoHomeResults((data as GoHomeResult[]) ?? [])
  }
  const bookRideHome = async (r: GoHomeResult) => {
    setBookingId(r.id)
    const { data, error } = r.kind === 'route'
      ? await supabase.rpc('book_standalone_return_seat', { p_route_id: r.id, p_travel_date: r.travel_date, p_method: 'pay_at_boarding' })
      : r.kind === 'trip'
      ? await supabase.rpc('book_trip_return_only_seat', { p_trip_offer_id: r.id })
      : await supabase.rpc('book_rental_return_seat', { p_offer_id: r.id })
    setBookingId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    const total = (data as { total?: number; fare_per_seat?: number })?.total ?? (data as { fare_per_seat?: number })?.fare_per_seat ?? r.approx_fare_pkr
    setShowGoHome(false)
    // Real ask, 2026-11-03: a rental return seat is pre-booked — the
    // driver may still be hours away, and the same confirmation (with
    // the PIN and where to meet) can't yet surface on My Trips the way
    // a route/trip booking does, so it's shown right here instead of
    // redirecting somewhere that would look empty.
    if (r.kind === 'rental_return') {
      const d = data as { pin?: string; from_address?: string }
      toast.success(t('mv.returnSeatBookedToast').replace('{amount}', fmt(total)), { duration: 8000,
        description: d.from_address ? `${t('rq.pickup')}: ${d.from_address} · PIN ${d.pin}` : `PIN ${d.pin}` })
      return
    }
    toast.success(t('mv.returnSeatBookedToast').replace('{amount}', fmt(total)))
    router.push('/portal/marketplace/trips')
  }

  if (loading) return <div className="text-center py-12"><LoadingDots /></div>

  if (results) {
    return (
      <TravelResultsPanel toId={results.toId} fromLat={results.fromLat} fromLng={results.fromLng} fromName={results.fromName}
        onBack={() => setResults(null)} />
    )
  }

  return (
    <div className="flex flex-col gap-0">
      {/* Real ask, 2026-10-21: "catagories must be displaying above the
          map not on the map and must be running like news belt" — its
          own row above the map now, in normal flow, not an overlay on
          top of it, and auto-scrolling continuously (useAutoScrollBelt
          above) instead of a manually-swiped static row. Two back-to-
          back copies of the tile list give the loop a seamless wrap,
          same trick the text tickers elsewhere already use. */}
      <div ref={beltRef} dir={isUrdu ? 'rtl' : 'ltr'} className="-mx-3.5 px-3.5 pb-2.5 overflow-hidden whitespace-nowrap">
        <div className="inline-flex gap-1.5">
          {SERVICES.map((s) => (
            <MobilityServiceTile key={`a-${s.key}`} href={s.href} emoji={s.emoji} tint={s.tint} name={t(`mb.svc.${s.key}`)} />
          ))}
          {SERVICES.map((s) => (
            <MobilityServiceTile key={`b-${s.key}`} href={s.href} emoji={s.emoji} tint={s.tint} name={t(`mb.svc.${s.key}`)} />
          ))}
        </div>
      </div>

      {ownsVehicle && (
        <Link href="/portal/my-vehicle/trips" className="font-sans text-[12px] font-bold text-[#7c3aed] underline mb-2 -mt-1">
          {t('bus.shareOwnVehicleTripLink')}
        </Link>
      )}

      {/* Full-bleed map — breaks out of this layout's own p-3.5 padding
          (see marketplace/(mobility)/layout.tsx) so it genuinely reaches
          the frame's edges instead of sitting as a small inset card. */}
      <div className="-mx-3.5 relative">
        <LeafletMap pins={pins} height="28vh" className="rounded-b-[28px]" />
      </div>

      {/* Search card, pulled up to float over the map's bottom edge —
          real complaint fixed earlier this session: a map popup used to
          open ON TOP of this card; both pickers now expand inline here
          instead. */}
      <div className="relative z-10 -mt-7 bg-white rounded-2xl shadow-[0_-6px_20px_rgba(0,0,0,.1)] p-3.5 flex flex-col gap-2.5">
        {showOriginPicker ? (
          <LocationPickerSheet
            title={t('mb.fromPlaceholder')}
            initial={origin ? { lat: origin.lat, lng: origin.lng, label: origin.name } : null}
            defaultCenter={origin ? [origin.lat, origin.lng] : [SITE.lat, SITE.lng]}
            inline
            onClose={() => setShowOriginPicker(false)}
            onConfirm={(loc) => { setOrigin({ lat: loc.lat, lng: loc.lng, name: loc.label, id: 'custom' }); setShowOriginPicker(false) }}
          />
        ) : showDestPicker ? (
          <LocationPickerSheet
            title={t('mb.toPlaceholder')}
            initial={destPin}
            defaultCenter={origin ? [origin.lat, origin.lng] : [SITE.lat, SITE.lng]}
            inline
            onClose={() => setShowDestPicker(false)}
            onConfirm={confirmDestPin}
          />
        ) : showHomePicker ? (
          <LocationPickerSheet
            title={t('mb.chooseYourHomeHeading')}
            initial={user?.home_lat != null && user?.home_lng != null ? { lat: user.home_lat, lng: user.home_lng, label: user.home_label ?? t('mb.gharLabel') } : null}
            defaultCenter={origin ? [origin.lat, origin.lng] : [SITE.lat, SITE.lng]}
            inline
            onClose={() => setShowHomePicker(false)}
            onConfirm={saveHome}
          />
        ) : showGoHome ? (
          <>
            <div className="flex items-center justify-between">
              <p className="font-bold text-[15px] text-[#005A36] flex items-center gap-1.5"><HomeIcon size={16} /> {t('mb.goHomeHeading')}</p>
              <button onClick={() => setShowGoHome(false)} className="font-sans text-[12px] font-semibold text-[#64748b] cursor-pointer">{t('action.cancel')}</button>
            </div>
            {/* Real ask, 2026-11-11: riders should be able to read what
                this button actually does before using it, not just
                guess from the name. */}
            <p className="font-sans text-[11.5px] text-[#64748b] leading-[1.5] bg-[#f8fafc] border border-[#e5e2d0] rounded-lg p-2">{t('mb.goHomeInfoText')}</p>

            {standingLoading && !standingRequest ? (
              <div className="py-6 text-center"><Loader2 size={20} className="animate-spin text-[#166534] mx-auto" /></div>
            ) : standingRequest ? (
              <div className="border border-[#D4AF37] bg-[#FFFBEB] rounded-xl p-3 flex flex-col gap-1.5">
                <p className="font-sans text-[12.5px] font-bold text-[#92400e]">
                  {standingRequest.status === 'matched' ? t('mb.rideHomeMatchedText') : t('mb.rideHomeWaitingText')}
                </p>
                <p className="font-sans text-[11.5px] text-[#92400e]">
                  <RouteLabel from={standingRequest.origin_label} to={isUrdu && standingRequest.city_name_ur ? standingRequest.city_name_ur : standingRequest.city_name} />
                </p>
                <p className="font-sans text-[10.5px] text-[#92400e]/70">
                  {t('mb.rideHomeExpiresLabel')}: <bdi dir="ltr" className="ltr-num">{new Date(standingRequest.expires_at).toLocaleString(undefined, { hour: 'numeric', minute: '2-digit', month: 'short', day: 'numeric' })}</bdi>
                </p>
                {standingRequest.status === 'matched' && (
                  <button onClick={() => router.push('/portal/marketplace/trips')} className="mt-1 px-3 py-1.5 rounded-lg text-[11.5px] font-bold text-white cursor-pointer bg-[#166534]">
                    {t('mb.rideHomeViewMatchBtn')}
                  </button>
                )}
                <button onClick={cancelStandingRequest} className="font-sans text-[11px] font-semibold text-[#b91c1c] cursor-pointer text-start mt-0.5">{t('mb.rideHomeCancelBtn')}</button>
              </div>
            ) : !goHomeCity ? (
              <>
                <p className="font-sans text-[12.5px] text-[#64748b]">{t('mb.pickYourCityHint')}</p>
                <div className="flex gap-1.5 flex-wrap">
                  {cities.map((c) => (
                    <button key={c.id} onClick={() => pickGoHomeCity(c)} className="px-3 py-1.5 rounded-full text-[12px] font-semibold cursor-pointer border border-[#e5e2d0] text-[#334155] bg-white">
                      📍 {isUrdu && c.name_ur ? c.name_ur : c.name}
                    </button>
                  ))}
                </div>
              </>
            ) : goHomeLoading ? (
              <div className="py-6 text-center"><Loader2 size={20} className="animate-spin text-[#166534] mx-auto" /></div>
            ) : (
              <>
                <button onClick={() => setGoHomeCity(null)} className="font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer text-start">← {isUrdu && goHomeCity.name_ur ? goHomeCity.name_ur : goHomeCity.name}</button>
                {(goHomeResults?.length ?? 0) === 0 ? (
                  <div className="flex flex-col gap-2 py-1">
                    <p className="font-sans text-[13px] text-[#94a3b8] text-center py-2">{t('mb.noRidesHomeFound')}</p>
                    {/* Real gap found live, 2026-12-05: "going home" had a
                        second, map-first live-GPS discovery screen
                        (marketplace/nearby — nearby adda queues + nearby
                        freeform vehicles) that was effectively orphaned:
                        no rider-facing link anywhere pointed at it. This
                        is the one moment a rider is already explicitly
                        stuck looking for a ride home, so it's the right
                        place to offer it as a real fallback instead of
                        only the "notify me" option below. */}
                    <Link href="/portal/marketplace/nearby" className="flex items-center justify-center gap-1.5 font-sans text-[12px] font-semibold text-[#166534] py-1.5">
                      <MapPinned size={13} /> {t('mb.seeNearbyOnMapBtn')}
                    </Link>
                    <div className="border border-[#e5e2d0] rounded-xl p-2.5 flex flex-col gap-2">
                      <p className="font-sans text-[11.5px] font-bold text-[#1e293b]">{t('mb.rideHomeNotifyMeHeading')}</p>
                      <input value={notifyOriginLabel} onChange={(e) => setNotifyOriginLabel(e.target.value)} placeholder={t('mb.rideHomeOriginLabelPlaceholder')}
                        className="border border-[#e5e2d0] rounded-lg px-2.5 py-1.5 text-[12.5px]" />
                      <div className="flex items-center gap-2">
                        <input type="time" value={notifyTime} onChange={(e) => setNotifyTime(e.target.value)} className="border border-[#e5e2d0] rounded-lg px-2.5 py-1.5 text-[12.5px] flex-1" />
                        <span className="font-sans text-[10.5px] text-[#94a3b8]">{t('mb.rideHomeAsapHint')}</span>
                      </div>
                      <button onClick={createStandingRequest} disabled={creatingStanding} className="px-3 py-2 rounded-lg text-[12.5px] font-bold text-white cursor-pointer bg-[#166534] disabled:opacity-50">
                        {creatingStanding ? t('action.saving') : t('mb.rideHomeNotifyMeBtn')}
                      </button>
                    </div>
                  </div>
                ) : (
                  <div className="flex flex-col gap-2">
                    {goHomeResults!.map((r) => (
                      <div key={`${r.kind}-${r.id}`} className="border border-[#e5e2d0] rounded-xl p-2.5 flex items-center justify-between gap-2">
                        <div className="min-w-0">
                          <p className="font-sans text-[12.5px] font-bold text-[#1e293b] truncate">{r.owner_name} · {r.vehicle_type}</p>
                          <p className="font-sans text-[11px] text-[#64748b]">{fmt(r.approx_fare_pkr)} {t('mk.perSeat')} · {r.seats_available} {t('mk.seatsLabel')}</p>
                        </div>
                        <button onClick={() => bookRideHome(r)} disabled={bookingId === r.id} className="shrink-0 px-3 py-1.5 rounded-lg text-[11.5px] font-bold text-white cursor-pointer bg-[#166534] disabled:opacity-50">
                          {bookingId === r.id ? t('action.saving') : t('mv.bookReturnSeatBtn')}
                        </button>
                      </div>
                    ))}
                  </div>
                )}
              </>
            )}
          </>
        ) : (
          <>
            <p className="font-bold text-[15px] text-[#005A36]">{t('mb.whereToHeading')}</p>
            <div className="flex flex-col border border-[#e5e2d0] rounded-2xl overflow-hidden">
              <button onClick={() => setShowOriginPicker(true)} className="flex items-center gap-2.5 px-3 py-2 cursor-pointer text-start">
                <span className="shrink-0 w-2.5 h-2.5 rounded-full border-2 border-[#166534]" />
                <span className="flex-1 min-w-0 text-[13px] font-semibold text-[#334155] truncate">{origin?.name ?? t('mb.fromPlaceholder')}</span>
              </button>
              <div className="h-px bg-[#f1f5f9] ms-8" />
              <button onClick={() => setShowDestPicker(true)} className="flex items-center gap-2.5 px-3 py-2 cursor-pointer text-start">
                <span className="shrink-0 w-2.5 h-2.5 rounded-sm bg-[#D4AF37]" />
                <span className={`flex-1 min-w-0 text-[13px] truncate ${(toCity || destPin) ? 'font-bold text-[#1e293b]' : 'text-[#94a3b8]'}`}>{destPin ? destPin.label : toCity ? (isUrdu && toCity.name_ur ? toCity.name_ur : toCity.name) : t('mb.toPlaceholder')}</span>
                <Search size={13} className="shrink-0 text-[#94a3b8]" />
              </button>
            </div>

            <div className="-mx-3.5 px-3.5 overflow-x-auto">
              <div className="flex gap-1.5 w-max">
                {/* Real ask, 2026-11-02: the separate "Ghar" button folded
                    into this same belt as its first chip — unset shows
                    "Choose your home" and opens the picker; once set it
                    shows "Ghar" and selects it as the destination like any
                    other chip, with its own small edit icon to re-pick it
                    without leaving this screen. */}
                {(() => {
                  const hasHome = user?.home_lat != null && user?.home_lng != null
                  const on = hasHome && destPin?.lat === user!.home_lat && destPin?.lng === user!.home_lng
                  return (
                    <button onClick={selectHome}
                      className="shrink-0 pl-2.5 pr-1.5 py-1 rounded-full text-[9.5px] font-semibold whitespace-nowrap cursor-pointer border flex items-center gap-1"
                      style={{ background: on ? '#166534' : '#fff', color: on ? '#fff' : '#334155', borderColor: on ? '#166534' : '#D4AF37' }}>
                      <HomeIcon size={10} /> {hasHome ? t('mb.gharLabel') : t('mb.chooseYourHomeLabel')}
                      {hasHome && (
                        <span onClick={(e) => { e.stopPropagation(); setShowHomePicker(true) }}
                          className="w-4 h-4 rounded-full flex items-center justify-center shrink-0" style={{ background: on ? 'rgba(255,255,255,0.25)' : '#f1f5f9' }}>
                          <Pencil size={8} />
                        </span>
                      )}
                    </button>
                  )
                })()}
                {cities.map((c) => {
                  const on = toCity?.id === c.id
                  return (
                    <button key={c.id} onClick={() => { setToCity(c); setDestPin(null); setDestFarFromCity(false) }}
                      className="shrink-0 px-2.5 py-1 rounded-full text-[9.5px] font-semibold whitespace-nowrap cursor-pointer border"
                      style={{ background: on ? '#166534' : '#fff', color: on ? '#fff' : '#334155', borderColor: on ? '#166534' : '#e2e8f0' }}>
                      📍 {isUrdu && c.name_ur ? c.name_ur : c.name}
                    </button>
                  )
                })}
              </div>
            </div>

            {destFarFromCity && (
              <button onClick={() => router.push('/portal/marketplace/rental')}
                className="w-full text-start bg-[#FFFBEB] border border-[#D4AF37]/50 rounded-xl p-2.5 text-[11.5px] text-[#92400e] leading-[1.5] cursor-pointer">
                {t('mb.farDestinationNudge')}
              </button>
            )}

            {/* Real ask, 2026-11-02: three competing buttons down to one —
                "find a ride near a stop" removed (shared-ride search
                already covers it); weekly commute moved to Account.
                Real ask, 2026-11-11: Go Home was a second full-width
                button stacked below — "too much big", moved to a 25%-
                width button sitting to the left of Find Vehicles in
                one row instead. */}
            <div className="flex gap-2 items-stretch">
              <button onClick={openGoHome} className="w-1/4 shrink-0 border border-[#D4AF37] text-[#0f172a] bg-[#FFFBEB] rounded-xl font-bold text-[10.5px] cursor-pointer flex flex-col items-center justify-center gap-0.5 px-1">
                <HomeIcon size={14} /> {t('mb.goHomeBtn')}
              </button>
              <button onClick={findVehicles} disabled={!toCity} className="flex-1 bg-[#166534] disabled:bg-[#166534]/40 text-white rounded-xl py-2.5 font-bold text-[13px] cursor-pointer disabled:cursor-not-allowed">
                {t('mb.findVehiclesBtn')}
              </button>
            </div>
          </>
        )}
      </div>
    </div>
  )
}
