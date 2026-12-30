'use client'

// Real ask, 2026-10-30: "for the sharing ride I want a tab for the
// riders who can browse these saved sharing routes — like a complete bus
// booking system, where the driver can chat with the bookers and confirm
// when and where the vehicle will leave... with beautiful cards for each
// city's vehicles." Every piece already existed but was scattered: the
// drivers' saved weekly routes (vehicle_routes), one-off shared trips
// (vehicle_trip_offers), seat booking + the route's own group chat and
// live departure status (route/[routeId], RouteGroupPanel), the rider's
// own seats (ride_bookings). This is the one place to browse them all,
// grouped by destination city, as bus-ticket style cards — booking and
// the group chat stay on the route's own page, one tap away.

import { useEffect, useMemo, useState } from 'react'
import Link from 'next/link'
import { useRouter, useSearchParams } from 'next/navigation'
import { toast } from 'sonner'
import { Search, Clock, Users, ArrowRight, CalendarDays, Repeat, MapPinned, MapPin, ArrowRightLeft, X, Minus, Plus, Check, Pencil, Lock, Filter as FilterIcon, ChevronRight, Calendar as CalendarIcon, Users2, BedSingle, Luggage } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { vehicleDisplayName } from '@/lib/vehicleDisplayName'
import { FarePolicyCard } from '@/components/mobility/FarePolicyCard'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { RouteBookingSheet } from '@/components/mobility/RouteBookingSheet'
import { OwnReturnLegSheet } from '@/components/mobility/OwnReturnLegSheet'
import { RideLifecycleSheet } from '@/components/portal/RideLifecycleSheet'
import { friendlyError } from '@/lib/errors'
import { today as pktToday, pktNowTimeHHMM } from '@/lib/dateRangePresets'
import { formatUrduTime12, formatTime12 } from '@/lib/urduFormat'
import { RouteLabel, routeArrowText } from '@/components/transport/RouteLabel'
import { hasDepartedToday as sharedHasDepartedToday } from '@/lib/mobility/routeRunState'

interface VehicleLite {
  id?: string; owner_name: string; vehicle_type: string; model: string | null; color: string | null; total_seats: number | null; has_ac: boolean | null; vehicle_number: string | null
  is_sleeper?: boolean | null
  logo_url: string | null; fleet_id?: string | null
  vehicle_categories?: { name_ur: string | null } | null
  fleets: { name: string; name_ur: string | null; logo_url: string | null; fleet_help_numbers: { phone: string; is_main: boolean }[] | null } | null
}
// Part 1 of the 2026-12-26 relayed order: fleets has RLS enabled with
// zero policies (deny-all), confirmed live -- the client-side
// `fleets(...)` embed above always comes back null for a same-village
// route/trip, so the card fell back to the vehicle owner's own personal
// name instead of the real bus service's brand. fleet_public_trip_card_info
// (1205) is a narrow SECURITY DEFINER RPC returning only public fields
// (name, name_ur, logo_url, a confirmed-only help number, counters) --
// deliberately NOT a grant/RLS change on fleets itself, per the explicit
// instruction after the 1201 incident (migration 1202) that broke
// production by narrowing that table's own grant.
interface FleetPublicInfo { fleet_id: string; name: string; name_ur: string | null; logo_url: string | null; main_help_number: string | null }
interface RouteRow {
  id: string; origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  fare_per_seat_pkr: number | null; departure_time: string | null; return_departure_time: string | null; days_of_week: number[] | null
  return_days_of_week: number[] | null
  is_two_way: boolean | null; is_monthly_fixed: boolean | null; monthly_reference_fee_pkr: number | null; distance_km: number | null; route_duration_min: number | null
  service_class: string | null
  luggage_allowance: string | null
  vehicles: VehicleLite | null
  source_tenant_name?: string | null
  // Real bug reported live, 2026-11-26: the card showed the portal
  // account's own personal name ("QA Driver Bus One") where a real bus
  // service's brand name belongs — vehicle_payment_info (950) already
  // resolves this correctly (fleet name, falling back to the vehicle's
  // own owner_name for a standalone owner-driver) for the payment
  // sheet; computed here the same way for the result card.
  service_name?: string; service_name_ur?: string | null; service_logo_url?: string | null; service_help_number?: string | null; service_profile_blocked?: boolean
}
interface TripRow {
  id: string; origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  travel_date: string; departure_time_estimate: string | null; seats_available: number; listed_fare_per_seat_pkr: number; trip_type: string | null
  vehicles: VehicleLite | null
  source_tenant_name?: string | null
  service_name?: string; service_name_ur?: string | null; service_logo_url?: string | null; service_help_number?: string | null; service_profile_blocked?: boolean
}
interface NearbyTehsilRow {
  kind: 'route' | 'trip'; id: string; origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  fare_per_seat_pkr?: number | null; departure_time?: string | null; return_departure_time?: string | null
  days_of_week?: number[] | null; is_two_way?: boolean | null; distance_km?: number | null; route_duration_min?: number | null
  travel_date?: string | null; departure_time_estimate?: string | null; seats_available?: number | null
  owner_name: string; vehicle_type: string; model: string | null; color: string | null; total_seats: number | null; has_ac: boolean | null; vehicle_number: string | null
  fleet_name?: string | null; fleet_name_ur?: string | null; logo_url?: string | null; main_help_number?: string | null
  source_tenant_id: string; source_tenant_name: string
}
// Same resolution order as vehicle_payment_info (950): the fleet's own
// brand name/logo (a company runs several buses on one shared account)
// falling back to the vehicle's own owner_name/logo (a standalone
// owner-driver's own name IS their service's name). Help number only
// ever comes from a CONFIRMED fleet_help_numbers row (RLS-filtered at
// the embed, or definer-filtered inside nearby_tehsil_rides) — never
// falls back to anything resembling an owner's own mobile.
function resolveService(v: VehicleLite | null | undefined, fleetName?: string | null, fleetLogo?: string | null, fleetNameUr?: string | null, fleetHelpNumber?: string | null) {
  return {
    name: fleetName ?? v?.fleets?.name ?? v?.owner_name ?? '—', nameUr: fleetNameUr ?? v?.fleets?.name_ur ?? null,
    logoUrl: fleetLogo ?? v?.fleets?.logo_url ?? v?.logo_url ?? null,
    helpNumber: fleetHelpNumber ?? v?.fleets?.fleet_help_numbers?.find((h) => h.is_main)?.phone ?? null,
  }
}
const SERVICE_CLASSES = ['economy', 'business', 'executive', 'sleeper', 'luxury'] as const

const PALETTE = [
  ['#065f46', '#10b981'], ['#1e3a8a', '#3b82f6'], ['#7c2d12', '#f97316'], ['#581c87', '#a855f7'], ['#0f766e', '#2dd4bf'], ['#9d174d', '#ec4899'],
]
function hashIdx(s: string) { let h = 0; for (const c of s) h = (h * 31 + c.charCodeAt(0)) >>> 0; return h % PALETTE.length }
type VehicleGroup = 'shared' | 'auto' | 'bike' | 'car'
function vehicleGroupFor(type: string | undefined): VehicleGroup {
  const t = (type ?? '').toLowerCase()
  if (/coaster|bus|hiace|van|wagon|bolan|carry/.test(t)) return 'shared'
  if (/rickshaw|qingqi|loader/.test(t)) return 'auto'
  if (/bike|motor/.test(t)) return 'bike'
  return 'car'
}
function emojiFor(type: string | undefined) {
  const g = vehicleGroupFor(type)
  if (g === 'shared') return '🚐'
  if (g === 'auto') return '🛺'
  if (g === 'bike') return '🏍️'
  return '🚗'
}
function fmt(n: number) { return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

export default function BusesPage() {
  const { t, isUrdu } = useLocale()
  const { user } = usePortalUser()
  const router = useRouter()
  const searchParams = useSearchParams()
  const [crossTenantTarget, setCrossTenantTarget] = useState<{ kind: 'route'; row: RouteRow } | { kind: 'trip'; row: TripRow } | null>(null)
  const [openRouteId, setOpenRouteId] = useState<string | null>(null)

  // The public website's /marketplace page (logged-in click-through) and
  // any other real link that only has a route id to hand, not a reason
  // to land on the full browse-with-filters page first, open straight
  // into the same RouteBookingSheet a normal in-app tap does — real
  // ask, 2026-12-08: "from the portal when I try to book the same bus I
  // get a pop-up... should go to real marketplace" (not the standalone
  // route/[routeId] page this used to deep-link to).
  useEffect(() => {
    const openId = searchParams.get('open')
    if (openId) setOpenRouteId(openId)
    // G5, Dec 27 fix order: the public /transport search page's own
    // "Book" already carries the rider's chosen date this way -- land
    // in the seat panel with it already filled instead of empty.
    const openDate = searchParams.get('date')
    if (openDate) setBookDate(openDate)
  }, [searchParams])
  // Order 1 item 2.5: the public /transport car section's own "Book"
  // deep-links here the same way a route result already does (?open=),
  // just for a trip offer id instead -- needs the full TripRow once
  // `trips` loads, so it's a separate effect keyed off that, not
  // searchParams itself.
  const [openTripIdParam, setOpenTripIdParam] = useState<string | null>(null)
  useEffect(() => { setOpenTripIdParam(searchParams.get('openTrip')) }, [searchParams])
  const [bookSeats, setBookSeats] = useState(1)
  const [bookDate, setBookDate] = useState('')
  const [booking, setBooking] = useState(false)
  // Part A item 2: a car's own pickup point, free text -- no GPS pin,
  // the rider just tells the owner a landmark in words.
  const [bookPickupPoint, setBookPickupPoint] = useState('')
  // Part A item 1/2: "after booking open the floating button sheet" --
  // same RideLifecycleSheet component the floating button itself opens
  // (rideSheetBookingId), rendered directly here right after a car
  // booking succeeds rather than waiting for the hub's own ~20s poll.
  const [openedCarBookingId, setOpenedCarBookingId] = useState<string | null>(null)
  const [routes, setRoutes] = useState<RouteRow[]>([])
  const [trips, setTrips] = useState<TripRow[]>([])
  useEffect(() => {
    if (!openTripIdParam || trips.length === 0) return
    const trip = trips.find((o) => o.id === openTripIdParam)
    if (trip) { openTrip(trip); setOpenTripIdParam(null) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [openTripIdParam, trips])
  const [coverPhotoByVehicleId, setCoverPhotoByVehicleId] = useState<Map<string, string>>(new Map())
  const [loading, setLoading] = useState(true)
  const [query, setQuery] = useState('')
  const [city, setCity] = useState<string | null>(null)
  const [vehicleGroup, setVehicleGroup] = useState<VehicleGroup | null>(null)
  const [view, setView] = useState<'perRide' | 'monthly'>('perRide')
  // 2026-11-22: real ask — "dozens of bus services running from one
  // same city to same destination city... rider can search the buses
  // routes of all services and then filter out the cheapest fare one
  // too." The existing destination-grouped browse below stays exactly
  // as-is for "I don't know where I'm going yet" browsing — this is a
  // real From→To search layered on top of it, matching every operator
  // (same-tenant and cross-tenant alike, already pulled into `routes`/
  // `trips`) for that exact pair, sorted cheapest-first by default.
  //
  // 2026-11-22, same day — real spec from the user, a full step-based
  // search: From/To → one-way or round trip → departure (and return)
  // date → seat count → Search, then departure/return as two separate
  // tabs, each with its own editable date to shop that leg, a service-
  // class filter (economy/business/executive/sleeper/luxury — the
  // existing vehicle_routes.service_class column, already set per
  // route via set_route_service_class and already shown as a badge on
  // RouteDetailPanel), picking a bus from either tab opens the exact
  // same existing RouteBookingSheet (stops/seats/submit unchanged) —
  // this page only adds the search/tabs/filter wrapper around it.
  const [fromCity, setFromCity] = useState('')
  const [toCity, setToCity] = useState('')
  const [sortBy, setSortBy] = useState<'price' | 'time'>('price')
  const [tripType, setTripType] = useState<'oneway' | 'roundtrip'>('oneway')
  const [departDate, setDepartDate] = useState(() => pktToday())
  const [returnDate, setReturnDate] = useState('')
  const [seatsWanted, setSeatsWanted] = useState(1)
  const [serviceClassFilter, setServiceClassFilter] = useState<string | null>(null)
  const [searched, setSearched] = useState(false)
  const [activeTab, setActiveTab] = useState<'departure' | 'return'>('departure')
  const [departureBooked, setDepartureBooked] = useState(false)
  const [returnBooked, setReturnBooked] = useState(false)
  // Real gap found live, 2026-12-22: booking a round trip is two
  // separate transactions (departure, then return) with no combined
  // total shown anywhere -- a rider had no easy way to see what the
  // whole round trip actually cost. No discount applied here -- this
  // is a display-only summary of the two already-charged amounts,
  // not a new fare rule.
  const [legFares, setLegFares] = useState<{ departure?: number; return?: number }>({})
  // A2/A4 of the 2026-12-22 retest: links the outbound and return legs
  // of a round trip so My Bookings can render them as one card and
  // cancelling one can offer to cancel both. Generated fresh whenever
  // the departure leg's booking sheet opens in round-trip mode; the
  // return leg (booked afterward, same search session) reuses it.
  const [roundTripGroupId, setRoundTripGroupId] = useState<string | null>(null)
  const [bookingLegTab, setBookingLegTab] = useState<'departure' | 'return' | null>(null)
  const [ownReturnLegRouteId, setOwnReturnLegRouteId] = useState<string | null>(null)
  // Real bug, 2026-11-27: hardcoded to returnDate, which is always
  // empty in a plain one-way search — now that this sheet is reachable
  // from a one-way search's own departure tab too (see
  // computeReturnLegMatches below), the actual travel date depends on
  // which tab the rider tapped this result from.
  const [ownReturnLegDate, setOwnReturnLegDate] = useState('')

  useEffect(() => {
    if (!user) return
    const supabase = createClient()
    const today = pktToday()
    // Real bug found live, 2026-12-26: a route stays is_active=true on its
    // own flag even after the vehicle running it is retired
    // (vehicles.is_active=false) -- found via QA-922-TEST, a deactivated
    // vehicle whose Multan->Lahore route still showed up for a rider to
    // book here (same bug class fixed for the staff terminal schedule in
    // migration 1203, just never applied to this, the actual public
    // booking page). vehicles!inner + a vehicles.is_active filter so the
    // parent route row drops out entirely instead of just nulling the embed.
    // B5/B12, Dec 29 fix order: vehicle_type rendered raw ("Bus"/
    // "Coaster" even in Urdu mode) -- vehicle_categories.name_ur
    // confirmed grantable to `authenticated` (has_table_privilege,
    // read-only check), joined in for vehicleDisplayName() below.
    const veh = 'vehicles!inner(id, owner_name, vehicle_type, model, color, total_seats, has_ac, is_sleeper, vehicle_number, logo_url, fleet_id, is_active, category_id, vehicle_categories(name_ur), fleets(name, name_ur, logo_url, fleet_help_numbers(phone, is_main)))'
    Promise.all([
      // 2.2, 2026-12-24: fare_per_seat_pkr is the raw column -- stale
      // for terminal_zone/stop_pair routes, which no real booking ever
      // charges off it. Alias in the real end-to-end fare instead.
      supabase.from('vehicle_routes').select(`id, origin, origin_ur, destination, destination_ur, fare_per_seat_pkr:route_headline_fare_per_seat, departure_time, return_departure_time, days_of_week, return_days_of_week, is_two_way, is_monthly_fixed, monthly_reference_fee_pkr, distance_km, route_duration_min, service_class, luggage_allowance, ${veh}`).eq('is_active', true).eq('vehicles.is_active', true).order('departure_time'),
      supabase.from('vehicle_trip_offers').select(`id, origin, origin_ur, destination, destination_ur, travel_date, departure_time_estimate, seats_available, listed_fare_per_seat_pkr, trip_type, ${veh}`).eq('status', 'open').eq('vehicles.is_active', true).gte('travel_date', today).order('travel_date'),
      supabase.rpc('nearby_tehsil_rides'),
    ]).then(async ([r, o, nearby]) => {
      const rawRoutes = (r.data ?? []) as unknown as RouteRow[]
      const rawTrips = (o.data ?? []) as unknown as TripRow[]
      const fleetIds = Array.from(new Set(
        [...rawRoutes, ...rawTrips].map((row) => row.vehicles?.fleet_id).filter((id): id is string => !!id)
      ))
      const fleetInfoById = new Map<string, FleetPublicInfo>()
      if (fleetIds.length > 0) {
        const { data: fleetInfo } = await supabase.rpc('fleet_public_trip_card_info', { p_fleet_ids: fleetIds })
        for (const f of (fleetInfo ?? []) as FleetPublicInfo[]) fleetInfoById.set(f.fleet_id, f)
      }
      // Part 2 of the 2026-12-26 relayed order: cover photo on trip cards.
      const vehicleIds = Array.from(new Set(
        [...rawRoutes, ...rawTrips].map((row) => row.vehicles?.id).filter((id): id is string => !!id)
      ))
      if (vehicleIds.length > 0) {
        const { data: coverPhotos } = await supabase.rpc('vehicle_cover_photos', { p_vehicle_ids: vehicleIds })
        setCoverPhotoByVehicleId(new Map(Object.entries((coverPhotos ?? {}) as Record<string, string>)))
      }
      const serviceFor = (row: { vehicles: VehicleLite | null }) => {
        const info = row.vehicles?.fleet_id ? fleetInfoById.get(row.vehicles.fleet_id) : undefined
        return resolveService(row.vehicles, info?.name, info?.logo_url, info?.name_ur, info?.main_help_number)
      }
      // Dec 29 second retest item 4: route_sale_blocked_by_company_
      // profile (1357/1360) only showed up once a rider tapped through
      // to the route panel. fleet_help_numbers' own RLS already only
      // ever returns a CONFIRMED row to a rider (see resolveService's
      // comment above), so "this fleet has one but helpNumber resolved
      // to null anyway" already means exactly what the backend trigger
      // checks -- no extra RPC needed, this list already has the data.
      const profileBlocked = (row: { vehicles: VehicleLite | null }, helpNumber: string | null) => !!row.vehicles?.fleet_id && !helpNumber
      const ownRoutes = rawRoutes.map((row) => ({ ...row, ...(() => { const s = serviceFor(row); return { service_name: s.name, service_name_ur: s.nameUr, service_logo_url: s.logoUrl, service_help_number: s.helpNumber, service_profile_blocked: profileBlocked(row, s.helpNumber) } })() }))
      const ownTrips = rawTrips.map((row) => ({ ...row, ...(() => { const s = serviceFor(row); return { service_name: s.name, service_name_ur: s.nameUr, service_logo_url: s.logoUrl, service_help_number: s.helpNumber, service_profile_blocked: profileBlocked(row, s.helpNumber) } })() }))
      const nearbyRows = ((nearby.data ?? []) as NearbyTehsilRow[])
      const nearbyRoutes: RouteRow[] = nearbyRows.filter((n) => n.kind === 'route').map((n) => {
        const s = resolveService(null, n.fleet_name, n.logo_url, n.fleet_name_ur, n.main_help_number)
        return {
          id: n.id, origin: n.origin, origin_ur: n.origin_ur, destination: n.destination, destination_ur: n.destination_ur,
          fare_per_seat_pkr: n.fare_per_seat_pkr ?? null, departure_time: n.departure_time ?? null, return_departure_time: n.return_departure_time ?? null,
          days_of_week: n.days_of_week ?? null, return_days_of_week: null, is_two_way: n.is_two_way ?? null, is_monthly_fixed: false, monthly_reference_fee_pkr: null,
          distance_km: n.distance_km ?? null, route_duration_min: n.route_duration_min ?? null, service_class: null, luggage_allowance: null,
          vehicles: { owner_name: n.owner_name, vehicle_type: n.vehicle_type, model: n.model, color: n.color, total_seats: n.total_seats, has_ac: n.has_ac, vehicle_number: n.vehicle_number, logo_url: n.logo_url ?? null, fleets: null },
          source_tenant_name: n.source_tenant_name, service_name: s.name, service_name_ur: s.nameUr, service_logo_url: s.logoUrl, service_help_number: s.helpNumber,
        }
      })
      const nearbyTrips: TripRow[] = nearbyRows.filter((n) => n.kind === 'trip').map((n) => {
        const s = resolveService(null, n.fleet_name, n.logo_url, n.fleet_name_ur, n.main_help_number)
        return {
          id: n.id, origin: n.origin, origin_ur: n.origin_ur, destination: n.destination, destination_ur: n.destination_ur,
          travel_date: n.travel_date ?? '', departure_time_estimate: n.departure_time_estimate ?? null, seats_available: n.seats_available ?? 0,
          listed_fare_per_seat_pkr: n.fare_per_seat_pkr ?? 0, trip_type: null,
          vehicles: { owner_name: n.owner_name, vehicle_type: n.vehicle_type, model: n.model, color: n.color, total_seats: n.total_seats, has_ac: n.has_ac, vehicle_number: n.vehicle_number, logo_url: n.logo_url ?? null, fleets: null },
          source_tenant_name: n.source_tenant_name, service_name: s.name, service_name_ur: s.nameUr, service_logo_url: s.logoUrl, service_help_number: s.helpNumber,
        }
      })
      setRoutes([...ownRoutes, ...nearbyRoutes])
      setTrips([...ownTrips, ...nearbyTrips])
      setLoading(false)
    })
  }, [user])

  // Order 1 item 2.4: a vehicle-owning rider gets a small link to
  // share their own trip, next to the new car section below.
  const [ownsVehicle, setOwnsVehicle] = useState(false)
  useEffect(() => {
    if (!user) return
    const supabase = createClient()
    supabase.from('vehicles').select('id').eq('portal_user_id', user.id).eq('is_active', true).maybeSingle()
      .then(({ data }) => setOwnsVehicle(!!data))
  }, [user])

  // Order 1 item 1: restoring "catch a running bus from a stop ahead"
  // (850/851/935/955) -- A6 (Dec 29, f50ca14c) made a departed card's
  // whole tap target inert the instant its time passed, with no
  // exception for one the driver had actually started. routes_running_
  // now (1370) is the same has_active_run/seats_available signal
  // RouteDetailPanel's own runStatus already fetches per-route,
  // batched over every route on this page in one call.
  const [runningByRouteId, setRunningByRouteId] = useState<Record<string, { has_active_run: boolean; minutes_since_departure: number | null; seats_available: number | null; has_run_today: boolean }>>({})
  useEffect(() => {
    if (routes.length === 0) return
    const ids = Array.from(new Set(routes.map((r) => r.id)))
    const supabase = createClient()
    supabase.rpc('routes_running_now', { p_route_ids: ids }).then(({ data }) => {
      const map: Record<string, { has_active_run: boolean; minutes_since_departure: number | null; seats_available: number | null; has_run_today: boolean }> = {}
      for (const row of (data ?? []) as { route_id: string; has_active_run: boolean; minutes_since_departure: number | null; seats_available: number | null; has_run_today: boolean }[]) map[row.route_id] = row
      setRunningByRouteId(map)
    })
  }, [routes])

  // Real bug found live, 2026-11-25: departureBooked/returnBooked are
  // plain in-memory flags, only ever flipped true right after a booking
  // succeeds in THIS page session — so the return tab's "book your
  // departure first" lock re-locks the instant the page reloads (the
  // tab gets backgrounded and discarded, the rider closes the app and
  // comes back later, anything), even though their departure seat is
  // already real and paid for. Self-heals here by checking for a real,
  // active booking matching each leg whenever the search itself changes,
  // same city-matching rule computeLegResults already uses — this never
  // overrides the immediate post-booking flip (handleLegBooked), it only
  // ever flips false -> true to catch up with reality.
  useEffect(() => {
    if (!user || !searched || !fromCity || !toCity || !departDate) return
    const supabase = createClient()
    const sameCity = (a: string, key: string) => a.trim().toLowerCase() === key
    const dates = tripType === 'roundtrip' && returnDate ? [departDate, returnDate] : [departDate]
    supabase.from('ride_bookings')
      .select('travel_date, direction, total_amount_pkr, vehicle_routes(origin, destination)')
      // H1, overnight order Dec 28: a pay-at-boarding hold
      // (reserved_unpaid) is a real seat on that leg too -- excluding it
      // let a rider get re-prompted to "book your departure first" even
      // though they already held a seat on it.
      .eq('portal_user_id', user.id).in('travel_date', dates).in('status', ['announced', 'confirmed', 'reserved_unpaid'])
      .then(({ data }) => {
        const rows = (data ?? []) as unknown as { travel_date: string; direction: string; total_amount_pkr: number; vehicle_routes: { origin: string; destination: string } | null }[]
        const legRows = (fromKey: string, toKey: string, date: string) => rows.filter((row) =>
          row.travel_date === date && row.vehicle_routes && sameCity(row.vehicle_routes.origin, fromKey) && sameCity(row.vehicle_routes.destination, toKey))
        const hasLeg = (fromKey: string, toKey: string, date: string) => legRows(fromKey, toKey, date).length > 0
        if (hasLeg(fromCity, toCity, departDate)) {
          setDepartureBooked(true)
          setLegFares((f) => ({ ...f, departure: legRows(fromCity, toCity, departDate).reduce((sum, r) => sum + r.total_amount_pkr, 0) }))
        }
        if (tripType === 'roundtrip' && returnDate && hasLeg(toCity, fromCity, returnDate)) {
          setReturnBooked(true)
          setLegFares((f) => ({ ...f, return: legRows(toCity, fromCity, returnDate).reduce((sum, r) => sum + r.total_amount_pkr, 0) }))
        }
      })
  }, [user, searched, fromCity, toCity, departDate, returnDate, tripType])

  const nm = (en: string, ur: string | null) => (isUrdu && ur ? ur : en)
  // B5, Dec 29 fix order: Intl's 'ur-PK' locale still prints a bare
  // English "AM"/"PM" suffix in this environment -- the rest of the
  // app's time strings go through formatUrduTime12's spelled-out
  // period word (صبح/دوپہر/شام/رات) instead; this file reimplemented
  // its own timeLabel via toLocaleTimeString rather than reusing it.
  const timeLabel = (tm: string | null) => {
    if (!tm) return '—'
    return isUrdu ? formatUrduTime12(tm) : formatTime12(new Date(`2000-01-01T${tm}`))
  }
  // Real bug found 2026-12-22: route_duration_min was shown as a raw
  // minute count (e.g. "1440 min" for a 24-hour route) with no
  // hours/minutes conversion anywhere.
  const durationLabel = (min: number) => {
    const total = Math.round(min)
    const h = Math.floor(total / 60)
    const m = total % 60
    // Dec 29 retest 4.2: "24 گھنٹے" -- Urdu's hour word is spelled out
    // in full (unlike English's tight "24h"), so it needs the space
    // English doesn't.
    const hourSep = isUrdu ? ' ' : ''
    if (h <= 0) return `${m} ${t('bus.durationUnit')}`
    if (m === 0) return `${h}${hourSep}${t('mv.hoursShortSuffix')}`
    return `${h}${hourSep}${t('mv.hoursShortSuffix')} ${m} ${t('bus.durationUnit')}`
  }
  // 5.2: the review wants a departure AND an arrival time on each
  // card — route_duration_min is the only arrival signal on file, so
  // the arrival clock time is just departure + duration.
  // B5: the %(24*60) below threw away any day overflow with no trace
  // of it left -- a route whose duration crosses midnight showed a
  // bare arrival clock time with nothing marking it as the next day.
  const arrivalLabel = (departureTime: string | null, durationMin: number | null) => {
    if (!departureTime || durationMin == null) return null
    const [h, m] = departureTime.split(':').map(Number)
    const totalMinutesFromMidnight = h * 60 + m + Math.round(durationMin)
    const dayOffset = Math.floor(totalMinutesFromMidnight / (24 * 60))
    const total = totalMinutesFromMidnight % (24 * 60)
    // Dec 29 retest 4.2: "(+1d)" was a bare English literal regardless
    // of locale.
    const dayBadge = dayOffset > 0 ? (isUrdu ? ` +${dayOffset} دن` : ` (+${dayOffset}d)`) : ''
    return timeLabel(`${String(Math.floor(total / 60)).padStart(2, '0')}:${String(total % 60).padStart(2, '0')}`) + dayBadge
  }
  // Falls back to the bus's total seat count (old behaviour) while the
  // real availability for this route+date hasn't been fetched yet.
  // B6, Dec 29 fix order: "32 برتھ" vs "32 سیٹیں" for the same sleeper
  // bus on different screens -- the owner's own vehicles page already
  // picks berths-vs-seats wording off is_sleeper (mv.berthsSleeperSuffixLabel/
  // mv.seatsSuffixLabel); this rider-facing count never checked it at all.
  const seatsLeftLabel = (routeId: string, date: string, totalSeats: number | null | undefined, isSleeper?: boolean | null) => {
    const known = availByKey[`${routeId}|${date}`]
    if (known != null) return <span className="flex items-center gap-1"><Users size={11} /> {known} {t(isSleeper ? 'bus.berthsLeft' : 'bus.seatsLeft')}</span>
    if (totalSeats != null) return <span className="flex items-center gap-1"><Users size={11} /> {totalSeats} {t(isSleeper ? 'bus.berthsShort' : 'bus.seatsShort')}</span>
    return null
  }

  // Group every route and trip by destination city.
  const groups = useMemo(() => {
    const q = query.trim().toLowerCase()
    const match = (a: string, b: string | null, c: string, d: string | null) =>
      !q || [a, b, c, d].some((x) => x && x.toLowerCase().includes(q))
    const groupOk = (type: string | undefined) => !vehicleGroup || vehicleGroupFor(type) === vehicleGroup
    const map = new Map<string, { key: string; label: string; routes: RouteRow[]; trips: TripRow[] }>()
    const add = (dest: string, destUr: string | null) => {
      const key = dest.trim().toLowerCase()
      if (!map.has(key)) map.set(key, { key, label: nm(dest, destUr), routes: [], trips: [] })
      return map.get(key)!
    }
    const wantMonthly = view === 'monthly'
    for (const r of routes) if (!!r.is_monthly_fixed === wantMonthly && match(r.origin, r.origin_ur, r.destination, r.destination_ur) && groupOk(r.vehicles?.vehicle_type)) add(r.destination, r.destination_ur).routes.push(r)
    if (!wantMonthly) for (const o of trips) if (match(o.origin, o.origin_ur, o.destination, o.destination_ur) && groupOk(o.vehicles?.vehicle_type)) add(o.destination, o.destination_ur).trips.push(o)
    return Array.from(map.values()).sort((a, b) => (b.routes.length + b.trips.length) - (a.routes.length + a.trips.length))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routes, trips, query, vehicleGroup, view, isUrdu])
  const shown = city ? groups.filter((g) => g.key === city) : groups

  // Real cities actually served, derived from the data itself (same
  // source groups/destination tabs already use) rather than a fixed
  // list — a new fleet's route shows up here the moment it's created.
  const cityOptions = useMemo(() => {
    const seen = new Map<string, string>()
    for (const r of routes) { seen.set(r.origin.trim().toLowerCase(), nm(r.origin, r.origin_ur)); seen.set(r.destination.trim().toLowerCase(), nm(r.destination, r.destination_ur)) }
    for (const o of trips) { seen.set(o.origin.trim().toLowerCase(), nm(o.origin, o.origin_ur)); seen.set(o.destination.trim().toLowerCase(), nm(o.destination, o.destination_ur)) }
    return Array.from(seen.entries()).map(([key, label]) => ({ key, label })).sort((a, b) => a.label.localeCompare(b.label))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [routes, trips, isUrdu])

  const canSearch = !!fromCity && !!toCity && fromCity !== toCity && !!departDate && (tripType === 'oneway' || !!returnDate)

  const computeLegResults = (fromKey: string, toKey: string, date: string) => {
    if (!fromKey || !toKey) return { routes: [] as RouteRow[], trips: [] as TripRow[] }
    const sameCity = (a: string, key: string) => a.trim().toLowerCase() === key
    const groupOk = (type: string | undefined) => !vehicleGroup || vehicleGroupFor(type) === vehicleGroup
    const classOk = (sc: string | null) => !serviceClassFilter || sc === serviceClassFilter
    const wantMonthly = view === 'monthly'
    const dow = date ? new Date(`${date}T00:00:00`).getDay() : null
    const r = routes.filter((r) => !!r.is_monthly_fixed === wantMonthly && sameCity(r.origin, fromKey) && sameCity(r.destination, toKey) && groupOk(r.vehicles?.vehicle_type) && classOk(r.service_class) && (dow === null || (r.days_of_week ?? []).includes(dow)))
    const o = !wantMonthly && !serviceClassFilter ? trips.filter((o) => sameCity(o.origin, fromKey) && sameCity(o.destination, toKey) && groupOk(o.vehicles?.vehicle_type) && (!date || o.travel_date === date)) : []
    const routeFare = (x: RouteRow) => x.is_monthly_fixed ? (x.monthly_reference_fee_pkr ?? Infinity) : (x.fare_per_seat_pkr ?? Infinity)
    r.sort((a, b) => sortBy === 'price' ? routeFare(a) - routeFare(b) : (a.departure_time ?? '99:99').localeCompare(b.departure_time ?? '99:99'))
    o.sort((a, b) => sortBy === 'price' ? (a.listed_fare_per_seat_pkr ?? Infinity) - (b.listed_fare_per_seat_pkr ?? Infinity) : (a.departure_time_estimate ?? '99:99').localeCompare(b.departure_time_estimate ?? '99:99'))
    return { routes: r, trips: o }
  }
  const departureResults = useMemo(() => computeLegResults(fromCity, toCity, departDate),
    [routes, trips, fromCity, toCity, departDate, vehicleGroup, view, sortBy, serviceClassFilter])
  const returnResults = useMemo(() => computeLegResults(toCity, fromCity, returnDate),
    [routes, trips, fromCity, toCity, returnDate, vehicleGroup, view, sortBy, serviceClassFilter])
  const legResults = activeTab === 'return' ? returnResults : departureResults

  // Real bug found live, 2026-11-23, then found AGAIN live 2026-11-27 in
  // a wider shape: "booking one way seat from Karachi to Peshawar...
  // no bus was found but there are many buses having route to Karachi
  // from Peshawar and return." A two-way route's return leg is the SAME
  // route row (return_departure_time/return_days_of_week), not a
  // separate route going toCity→fromCity — computeLegResults above only
  // ever finds a genuinely separate company's route in that direction.
  // The 2026-11-23 fix only ever checked this for the dedicated
  // round-trip Return tab; a PLAIN ONE-WAY search in the "wrong"
  // direction for a two-way route (the real, common case: one company
  // runs Peshawar→Karachi, and that's the only row in the database —
  // searching Karachi→Peshawar one-way is just as real a request) hit
  // the exact same gap and was never covered. Generalized to whichever
  // direction is actually on screen (the departure tab in a one-way
  // search is included, not just the return tab of a round trip) —
  // same booking path either way: book_standalone_return_seat
  // (OwnReturnLegSheet), a different RPC/shape than place_ride_booking.
  const computeReturnLegMatches = (fromKey: string, toKey: string, date: string) => {
    if (!fromKey || !toKey || !date) return [] as RouteRow[]
    const sameCity = (a: string, key: string) => a.trim().toLowerCase() === key
    const groupOk = (type: string | undefined) => !vehicleGroup || vehicleGroupFor(type) === vehicleGroup
    const classOk = (sc: string | null) => !serviceClassFilter || sc === serviceClassFilter
    const dow = new Date(`${date}T00:00:00`).getDay()
    // The real route is stored toKey→fromKey (e.g. Peshawar→Karachi) —
    // fromKey/toKey here are the user's OWN desired direction, so the
    // match is against the route's stored origin/destination swapped.
    return routes.filter((r) => r.is_two_way && !r.is_monthly_fixed && sameCity(r.origin, toKey) && sameCity(r.destination, fromKey) && groupOk(r.vehicles?.vehicle_type) && classOk(r.service_class) && (r.return_days_of_week ?? r.days_of_week ?? []).includes(dow))
  }
  const legReturnMatches = useMemo(
    () => activeTab === 'return' ? computeReturnLegMatches(toCity, fromCity, returnDate) : computeReturnLegMatches(fromCity, toCity, departDate),
    [routes, fromCity, toCity, departDate, returnDate, activeTab, vehicleGroup, serviceClassFilter])

  const cheapestLegFare = useMemo(() => {
    const fares = [
      ...legResults.routes.map((r) => r.is_monthly_fixed ? null : r.fare_per_seat_pkr),
      ...legResults.trips.map((o) => o.listed_fare_per_seat_pkr),
      ...legReturnMatches.map((r) => r.fare_per_seat_pkr),
    ].filter((f): f is number => f != null)
    return fares.length ? Math.min(...fares) : null
  }, [legResults, legReturnMatches])

  // Real bug found 2026-12-25: "best choice" was given to every card
  // tied at the cheapest fare, not one — on a route where most buses
  // charge the same standard fare, almost every card showed the
  // ribbon. Picks exactly one winner (the first at the cheapest fare,
  // in the same order the cards already render) regardless of ties.
  // B5, Dec 29 fix order: with only one comparable result on screen,
  // "best choice" has nothing to be better than -- it was still
  // trivially "the cheapest of one" and showed the ribbon anyway.
  const legBestChoiceId = useMemo(() => {
    if (cheapestLegFare == null) return null
    const candidateCount = legResults.routes.filter((r) => !r.is_monthly_fixed).length + legResults.trips.length + legReturnMatches.length
    if (candidateCount <= 1) return null
    const found = legResults.routes.find((r) => !r.is_monthly_fixed && r.fare_per_seat_pkr === cheapestLegFare)
      ?? legResults.trips.find((o) => o.listed_fare_per_seat_pkr === cheapestLegFare)
      ?? legReturnMatches.find((r) => r.fare_per_seat_pkr === cheapestLegFare)
    return found?.id ?? null
  }, [legResults, legReturnMatches])

  // Real bug found 2026-12-22: scheduled-route cards showed the bus's
  // total seat count, not seats actually left — unlike one-off trips
  // (which already carry seats_available). route_seats_available already
  // does this exact math server-side (effective seats minus booked minus
  // manual minus monthly-riding); fetched per visible route+date rather
  // than adding a schema change.
  const [availByKey, setAvailByKey] = useState<Record<string, number>>({})
  const legDate = activeTab === 'return' ? returnDate : departDate
  useEffect(() => {
    const candidates = [...legResults.routes.filter((r) => !r.is_monthly_fixed), ...legReturnMatches]
    const keys = Array.from(new Set(candidates.map((r) => `${r.id}|${legDate}`)))
    const missing = keys.filter((k) => !(k in availByKey))
    if (missing.length === 0) return
    let cancelled = false
    const supabase = createClient()
    Promise.all(missing.map(async (k) => {
      const [routeId, date] = k.split('|')
      const { data } = await supabase.rpc('route_seats_available', { p_route_id: routeId, p_travel_date: date })
      return [k, typeof data === 'number' ? data : null] as const
    })).then((results) => {
      if (cancelled) return
      setAvailByKey((prev) => {
        const next = { ...prev }
        for (const [k, v] of results) if (v != null) next[k] = v
        return next
      })
    })
    return () => { cancelled = true }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [legResults.routes, legReturnMatches, legDate])

  const resetSearch = () => {
    setFromCity(''); setToCity(''); setTripType('oneway'); setDepartDate(pktToday()); setReturnDate('')
    setSeatsWanted(1); setServiceClassFilter(null); setSearched(false); setActiveTab('departure')
    setDepartureBooked(false); setReturnBooked(false); setLegFares({}); setRoundTripGroupId(null)
  }

  const handleLegBooked = () => {
    if (bookingLegTab === 'departure') {
      setDepartureBooked(true)
      if (tripType === 'roundtrip') { toast.success(t('bus.nowPickReturnToast')); setActiveTab('return') }
    } else if (bookingLegTab === 'return') {
      setReturnBooked(true)
    }
  }

  const openRoute = (r: RouteRow, legTab?: 'departure' | 'return') => {
    setBookingLegTab(legTab ?? null)
    if (tripType === 'roundtrip' && legTab === 'departure') setRoundTripGroupId(crypto.randomUUID())
    const legDate = legTab === 'return' ? returnDate : legTab === 'departure' ? departDate : ''
    if (r.source_tenant_name) { setBookSeats(legTab ? seatsWanted : 1); setBookDate(legDate); setCrossTenantTarget({ kind: 'route', row: r }) }
    else setOpenRouteId(r.id)
  }
  // Order 1 item 2.3: an own-village car trip used to jump straight to
  // /shared, losing whatever From/To search the rider was in the middle
  // of -- the same in-place seat sheet a cross-tenant trip already uses
  // (confirmCrossTenantBooking already calls book_trip_offer either way)
  // now opens for BOTH, keeping the search behind it either way.
  //
  // Part A item 2: a car has no round-trip concept at all (book_trip_
  // offer is always a plain oneway booking, no tripGroupId linking two
  // legs together the way a bus's ride_bookings pair does) -- this
  // used to copy openRoute's setRoundTripGroupId call verbatim even
  // though nothing ever read it back for a car booking, and
  // bookingLegTab's departure->return tab flip (handleLegBooked) fired
  // for cars too even while the rider was mid round-trip bus search.
  // Neither applies here now.
  const openTrip = (o: TripRow) => {
    setBookPickupPoint('')
    setBookSeats(1)
    setCrossTenantTarget({ kind: 'trip', row: o })
  }

  const confirmCrossTenantBooking = async () => {
    if (!crossTenantTarget) return
    const supabase = createClient()
    setBooking(true)
    // 845/846: a van-kind route (bus/coaster/hiace) now requires seat
    // numbers. This cross-tenant fallback sheet is a deliberately
    // simplified secondary path (no map, no stop picker) — rather than
    // building a full seat picker here too, the lowest free seat
    // numbers are auto-assigned from route_seat_status, same real
    // collision protection server-side either way. The primary route
    // page (RouteDetailPanel) is where a rider picks their own seat.
    let seatNumbers: number[] | null = null
    if (crossTenantTarget.kind === 'route') {
      const { data: routeRow } = await supabase.from('vehicle_routes').select('vehicle_id').eq('id', crossTenantTarget.row.id).single()
      const { data: veh } = routeRow ? await supabase.from('vehicles').select('total_seats, category_id').eq('id', routeRow.vehicle_id).single() : { data: null }
      const { data: vc } = veh?.category_id ? await supabase.from('vehicle_categories').select('vehicle_kind').eq('id', veh.category_id).single() : { data: null }
      if (vc?.vehicle_kind === 'van' && veh) {
        const { data: taken } = await supabase.rpc('route_seat_status', { p_route_id: crossTenantTarget.row.id, p_travel_date: bookDate, p_direction: 'outbound' })
        const takenSet = new Set((taken as number[]) ?? [])
        const free: number[] = []
        for (let n = 1; n <= veh.total_seats && free.length < bookSeats; n++) if (!takenSet.has(n)) free.push(n)
        if (free.length < bookSeats) { toast.error(t('bus.notEnoughSeatsError')); setBooking(false); return }
        seatNumbers = free
      }
    }
    const { data, error } = crossTenantTarget.kind === 'route'
      ? await supabase.rpc('place_ride_booking', { p_route_id: crossTenantTarget.row.id, p_travel_date: bookDate, p_seats: bookSeats, p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: seatNumbers })
      // p_leg must be passed explicitly: book_trip_offer has a 2-arg
      // and a 3-arg (p_leg default 'oneway') overload, and PostgREST
      // can't resolve a 2-key call between them (PGRST203) -- this
      // was already broken for the existing cross-tenant trip flow,
      // confirmed live, not just for the car-share booking this adds.
      : await supabase.rpc('book_trip_offer', { p_trip_offer_id: crossTenantTarget.row.id, p_seats_requested: bookSeats, p_leg: 'oneway', p_pickup_point: bookPickupPoint.trim() || null })
    setBooking(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('bus.crossTenantBookedToast'))
    setCrossTenantTarget(null)
    // Part A item 2: a car booking never ran bus round-trip tab logic
    // (handleLegBooked) -- it has no departure/return legs to flip
    // between. Opens the same lifecycle sheet the floating button
    // itself uses instead, with the fresh booking_id book_trip_offer
    // just returned.
    if (crossTenantTarget.kind === 'trip') {
      const bookingId = (data as { booking_id?: string } | null)?.booking_id
      if (bookingId) setOpenedCarBookingId(bookingId)
    } else {
      handleLegBooked()
    }
  }

  if (loading) return <div className="text-center py-12"><LoadingDots /></div>

  // 2026-11-23 — real ask, matching a reference design file: swapped the
  // old vertical gradient-hero card for a flatter, single-row card
  // (icon box · route + stats · price + book) with a "best choice"
  // ribbon on the single cheapest result in a results set — same data,
  // same tap target, just the reference's layout. Extracted so the same
  // card renders in the destination-grouped browse below and in the new
  // From→To search results.
  const bestChoiceRibbon = (
    <span className="absolute -top-2.5 start-3 inline-flex items-center gap-1 bg-[#eab308] text-[#422006] text-[10px] font-bold px-2.5 py-1 rounded-full shadow-sm">
      ⭐ {t('bus.bestChoiceBadge')}
    </span>
  )
  // Real ask, 2026-11-26: "how will the admin add the bus images which
  // are displaying under the list?" — they already can, through the
  // existing bus-service logo upload (ImageUpload on /portal/fleet/cash
  // or /portal/my-vehicle/vehicle for a standalone owner, built in 950)
  // — this card just never showed it. Falls back to the plain vehicle-
  // type emoji only when no photo has been uploaded yet.
  // Part 2 of the 2026-12-26 relayed order: a bus's own cover photo (if
  // the owner uploaded one) takes priority over the fleet logo, and the
  // thumbnail becomes a tap target to the bus's public profile page --
  // separate from the card's own tap target (which opens booking), so
  // stopPropagation keeps the two from fighting each other.
  const thumbnail = (logoUrl: string | null | undefined, vehicleType: string | undefined, vehicleId?: string) => {
    const coverUrl = vehicleId ? coverPhotoByVehicleId.get(vehicleId) : undefined
    const img = coverUrl ?? logoUrl
    const body = (
      <span className="shrink-0 w-14 h-14 rounded-2xl bg-white border border-[#e5e7eb] flex items-center justify-center text-[28px] overflow-hidden">
        {img ? <img src={img} alt="" className="w-full h-full object-cover" /> : emojiFor(vehicleType)}
      </span>
    )
    if (!vehicleId) return body
    return (
      <Link href={`/portal/marketplace/buses/${vehicleId}`} onClick={(e) => e.stopPropagation()} className="shrink-0">
        {body}
      </Link>
    )
  }
  // Real bug reported live, 2026-11-26: browsing a recurring weekly
  // route (no single travel date yet — that's what the search form is
  // for) showed no schedule information at all after the day-of-week
  // dots were trimmed out of the card in the design pass. A date only
  // exists once a leg is actually being searched (departDate/
  // returnDate); before that, which days it runs IS the real fact to
  // show, just condensed to one line instead of 7 circles.
  // Real bug reported live, 2026-11-27: a result whose scheduled
  // departure for TODAY has already passed still rendered as a plain,
  // normal, bookable listing — no visual difference from one departing
  // in two hours. (Whether it's genuinely safe to still book a route
  // whose time passed with no run ever started is the separate ghost-
  // departure detector's job, server-side, once a seat is actually
  // placed — this is purely "don't present a stale time slot as if
  // it were a fresh one.") Deliberately only applies to a real picked
  // date (legTab set) matching today — a recurring weekly route being
  // browsed with no date chosen yet isn't "departed," it just hasn't
  // been asked about for a specific day.
  // A6, Dec 29 fix order: this only ever flagged "today, past departure
  // time" -- a date strictly in the past (e.g. a stale ?date= from an
  // old notification/share link, or a tab left open since before
  // midnight) fell through its own `date !== pktToday()` guard and
  // read as a perfectly normal, bookable, same-as-tomorrow result.
  // Keep the name (both call sites already read it as "is this result
  // stale"), widen what it covers.
  const hasDepartedToday = (date: string | undefined, timeStr: string | null) => sharedHasDepartedToday(pktToday, pktNowTimeHHMM, date, timeStr)
  const scheduleOrDateLine = (r: RouteRow, legTab?: 'departure' | 'return') => {
    if (legTab) {
      const d = legTab === 'return' ? returnDate : departDate
      return d ? <span className="flex items-center gap-1"><CalendarDays size={11} /> <span className="ltr-num">{d}</span></span> : null
    }
    const days = legTab === 'return' ? (r.return_days_of_week ?? r.days_of_week) : r.days_of_week
    if (!days || days.length === 0) return null
    if (days.length === 7) return <span className="flex items-center gap-1"><CalendarDays size={11} /> {t('bus.runsDaily')}</span>
    const short = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
    return <span className="flex items-center gap-1"><CalendarDays size={11} /> {days.map((d) => t(`bus.dayShort.${short[d]}`)).join(', ')}</span>
  }
  const renderRoute = (r: RouteRow, legTab?: 'departure' | 'return', isBestChoice?: boolean) => {
    const rowDate = legTab === 'return' ? returnDate : departDate
    // B1, Dec 27 deep retest: the browse-all list (no legTab -- a
    // rider hasn't picked a date yet) used to skip this check
    // entirely, so today's already-departed trips still showed a live
    // "Book" button. departDate already defaults to today, so this is
    // safe without a legTab.
    const departed = hasDepartedToday(rowDate, legTab === 'return' ? r.return_departure_time : r.departure_time)
    // Dec 29 second retest item 4: same route_sale_blocked_by_company_
    // profile block the route panel already enforces (1357/1360),
    // shown here on the card itself -- same treatment as departed.
    const profileBlocked = !!r.service_profile_blocked
    // Order 1 item 1.2-1.3: a departed-today route the driver actually
    // started, with seats still open, stays bookable -- RouteDetailPanel's
    // own catch section (850/851) already renders unconditionally once
    // it sees has_active_run, no further plumbing needed past opening it.
    const running = runningByRouteId[r.id]
    const catchable = departed && !r.is_monthly_fixed && rowDate === pktToday() && (legTab ?? 'departure') === 'departure'
      && !!running?.has_active_run && (running.seats_available ?? 0) > 0
    const blocked = (departed && !catchable) || profileBlocked
    return (
      <div key={r.id} role="button" tabIndex={0} onClick={() => { if (blocked) return; openRoute(r, legTab) }} className={`relative rounded-2xl border shadow-[0_6px_18px_-12px_rgba(15,23,42,0.35)] p-3 pt-4 flex items-center gap-3 transition-transform ${blocked ? 'bg-[#f1f5f9] border-[#e2e8f0] grayscale-[0.6] opacity-70 cursor-not-allowed' : catchable ? 'bg-amber-50 border-amber-200 active:scale-[0.99] cursor-pointer' : 'bg-white border-[#e5e7eb] active:scale-[0.99] cursor-pointer'}`}>
        {isBestChoice && !blocked && !catchable && bestChoiceRibbon}
        {catchable ? (
          <span className="absolute -top-2.5 start-3 inline-flex items-center gap-1 bg-amber-600 text-white text-[10px] font-bold px-2.5 py-1 rounded-full shadow-sm ltr-num">
            {t('bus.liveNowChip').replace('{n}', String(running?.minutes_since_departure ?? 0)).replace('{m}', String(running?.seats_available ?? 0))}
          </span>
        ) : departed && (
          // Round 6 live check, item 4 (Round 5 item B not fully
          // fixed): "departed" used to mean only "scheduled time
          // passed" -- a bus whose time passed with no run ever
          // started (routes_running_now's has_run_today, mig 1382)
          // showed the same "روانہ ہو چکی" the departures board,
          // owner overview and driver page all correctly call "دیر —
          // روانہ نہیں ہوا" instead. Same shared wording here now.
          <span className={`absolute -top-2.5 start-3 inline-flex items-center gap-1 text-white text-[10px] font-bold px-2.5 py-1 rounded-full shadow-sm ${running?.has_run_today ? 'bg-[#94a3b8]' : 'bg-rose-600'}`}>
            {running?.has_run_today ? t('bus.departedBadge') : t('mv.scheduleGhostDelayed')}
          </span>
        )}
        {thumbnail(r.service_logo_url, r.vehicles?.vehicle_type, r.vehicles?.id)}
        <div className="min-w-0 flex-1">
          <p className="font-sans text-[14px] font-bold text-[#0f172a] flex items-center gap-1.5">
            <bdi className="truncate">{nm(r.origin, r.origin_ur)}</bdi>
            <ArrowRight size={13} className="shrink-0 rtl:rotate-180 text-[#94a3b8]" />
            <bdi className="truncate">{nm(r.destination, r.destination_ur)}</bdi>
          </p>
          <p className="font-sans text-[11.5px] text-[#64748b] truncate mt-0.5">{r.vehicles ? vehicleDisplayName(r.vehicles.vehicle_type, r.vehicles.model, isUrdu ? r.vehicles.vehicle_categories?.name_ur : null) : '—'} · <bdi>{nm(r.service_name ?? '', r.service_name_ur ?? null)}</bdi>{r.vehicles?.vehicle_number ? ` · ${r.vehicles.vehicle_number}` : ''}{r.service_help_number ? <> · <span className="ltr-num">{r.service_help_number}</span></> : ''}</p>
          <div className="mt-1.5 flex items-center gap-2.5 flex-wrap font-sans text-[10.5px] text-[#64748b]">
            {!r.is_monthly_fixed ? seatsLeftLabel(r.id, rowDate, r.vehicles?.total_seats, r.vehicles?.is_sleeper) : (r.vehicles?.total_seats != null && <span className="flex items-center gap-1"><Users size={11} /> {r.vehicles.total_seats} {t(r.vehicles?.is_sleeper ? 'bus.berthsShort' : 'bus.seatsShort')}</span>)}
            <span className="flex items-center gap-1"><Clock size={11} /> <span className="ltr-num">{timeLabel(r.departure_time)}</span></span>
            {r.route_duration_min != null && <span className="ltr-num">{durationLabel(r.route_duration_min)}</span>}
            {arrivalLabel(r.departure_time, r.route_duration_min) && <span className="ltr-num">{t('vp.arrivesLabel')} {arrivalLabel(r.departure_time, r.route_duration_min)}</span>}
            {scheduleOrDateLine(r, legTab)}
          </div>
          {(r.service_class || r.vehicles?.is_sleeper || r.luggage_allowance) && (
            <div className="mt-1 flex items-center gap-1.5 flex-wrap">
              {r.service_class && <span className="px-1.5 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[9.5px] font-bold whitespace-nowrap">{t(`mv.serviceClass.${r.service_class}`)}</span>}
              {r.vehicles?.is_sleeper && <span className="inline-flex items-center gap-0.5 px-1.5 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[9.5px] font-bold whitespace-nowrap"><BedSingle size={9} /> {t('bd.sleeperLabel')}</span>}
              {r.luggage_allowance && <span className="inline-flex items-center gap-0.5 font-sans text-[9.5px] text-[#64748b] whitespace-nowrap"><Luggage size={10} /> <bdi>{r.luggage_allowance}</bdi></span>}
            </div>
          )}
          {departed && !catchable && <p className="font-sans text-[10.5px] font-semibold text-[#b91c1c] mt-1">{t('bus.departedHint')}</p>}
          {!departed && profileBlocked && <p className="font-sans text-[10.5px] font-semibold text-dp-error mt-1">{t('mv.companyProfileBlockedHint')}</p>}
        </div>
        <div className="text-end shrink-0 flex flex-col items-end gap-1.5">
          {r.is_monthly_fixed ? (
            <>
              <p className="font-sans text-[16px] font-black text-[#6b21a8] ltr-num">₨{fmt(r.monthly_reference_fee_pkr ?? 0)}</p>
              <span className="inline-flex items-center gap-0.5 h-8 px-3 rounded-full bg-[#6b21a8] text-white font-sans text-[11.5px] font-bold">{t('bus.applyMonthlyBtn')} <ChevronRight size={12} className="rtl:rotate-180" /></span>
            </>
          ) : (
            <>
              {r.fare_per_seat_pkr != null && <p className="font-sans text-[16px] font-black text-[#14532d] ltr-num">₨{fmt(r.fare_per_seat_pkr)}</p>}
              {catchable ? (
                <span className="inline-flex items-center gap-0.5 h-8 px-3 rounded-full font-sans text-[11.5px] font-bold bg-amber-600 text-white">{t('bus.catchFromStopBtn')} <ChevronRight size={12} className="rtl:rotate-180" /></span>
              ) : !departed && !profileBlocked && (
                <span className="inline-flex items-center gap-0.5 h-8 px-3 rounded-full font-sans text-[11.5px] font-bold bg-[#15803d] text-white">{t('bus.book')} <ChevronRight size={12} className="rtl:rotate-180" /></span>
              )}
            </>
          )}
        </div>
      </div>
    )
  }
  // Real ask, 2026-11-23 — "the return selection bus booking card is
  // simple and not matching with the original bus booking card design."
  // Same flat card as renderRoute, mirrored for the return leg:
  // return_departure_time instead of departure_time, destination→origin
  // instead of origin→destination, return_days_of_week instead of
  // days_of_week, and a "Same vehicle" badge in place of the two-way
  // badge (there's nothing to compare against here — this IS the
  // two-way badge's own other half).
  const renderOwnReturnLeg = (r: RouteRow, isBestChoice?: boolean, legTab?: 'departure' | 'return') => {
    const effDate = (legTab ?? 'return') === 'return' ? returnDate : departDate
    const isToday = effDate === pktToday()
    // Real bug reported live, 2026-11-27 — this route's own
    // return_departure_time was never set, so hasDepartedToday (which
    // needs a real time to compare against) could never flag it, no
    // matter how late at night it got; a real booking went through
    // completely unblocked. A fixed two-way route with no return time
    // on file is a data gap, not a legitimate "book anytime" route —
    // same-day booking is blocked server-side now (973) regardless, so
    // the card must show this as unavailable too, not just "passed."
    const noTimeToday = isToday && !r.return_departure_time
    const departed = hasDepartedToday(effDate, r.return_departure_time) || noTimeToday
    const running = runningByRouteId[r.id]
    return (
      <div key={r.id} role="button" tabIndex={0}
        onClick={() => { if (departed) return; if (tripType === 'roundtrip' && (legTab ?? 'return') === 'departure') setRoundTripGroupId(crypto.randomUUID()); setOwnReturnLegRouteId(r.id); setOwnReturnLegDate(effDate); setBookingLegTab(legTab ?? 'return') }}
        className={`relative rounded-2xl border shadow-[0_6px_18px_-12px_rgba(15,23,42,0.35)] p-3 pt-4 flex items-center gap-3 transition-transform ${departed ? 'bg-[#f1f5f9] border-[#e2e8f0] grayscale-[0.6] opacity-70 cursor-not-allowed' : 'bg-white border-[#e5e7eb] active:scale-[0.99] cursor-pointer'}`}>
        {isBestChoice && !departed && bestChoiceRibbon}
        {departed && (
          // Round 6 live check, item 4: same has_run_today distinction
          // as renderRoute's own badge above.
          <span className={`absolute -top-2.5 start-3 inline-flex items-center gap-1 text-white text-[10px] font-bold px-2.5 py-1 rounded-full shadow-sm ${noTimeToday || running?.has_run_today ? 'bg-[#94a3b8]' : 'bg-rose-600'}`}>
            {noTimeToday ? t('bus.noTimeTodayBadge') : running?.has_run_today ? t('bus.departedBadge') : t('mv.scheduleGhostDelayed')}
          </span>
        )}
        {thumbnail(r.service_logo_url, r.vehicles?.vehicle_type, r.vehicles?.id)}
        <div className="min-w-0 flex-1">
          <p className="font-sans text-[14px] font-bold text-[#0f172a] flex items-center gap-1.5">
            <bdi className="truncate">{nm(r.destination, r.destination_ur)}</bdi>
            <ArrowRight size={13} className="shrink-0 rtl:rotate-180 text-[#94a3b8]" />
            <bdi className="truncate">{nm(r.origin, r.origin_ur)}</bdi>
          </p>
          <p className="font-sans text-[11.5px] text-[#64748b] truncate mt-0.5">{r.vehicles ? vehicleDisplayName(r.vehicles.vehicle_type, r.vehicles.model, isUrdu ? r.vehicles.vehicle_categories?.name_ur : null) : '—'} · <bdi>{nm(r.service_name ?? '', r.service_name_ur ?? null)}</bdi>{r.vehicles?.vehicle_number ? ` · ${r.vehicles.vehicle_number}` : ''}{r.service_help_number ? <> · <span className="ltr-num">{r.service_help_number}</span></> : ''}</p>
          <div className="mt-1.5 flex items-center gap-2.5 flex-wrap font-sans text-[10.5px] text-[#64748b]">
            {seatsLeftLabel(r.id, effDate, r.vehicles?.total_seats, r.vehicles?.is_sleeper)}
            <span className="flex items-center gap-1"><Clock size={11} /> <span className="ltr-num">{timeLabel(r.return_departure_time)}</span></span>
            {r.route_duration_min != null && <span className="ltr-num">{durationLabel(r.route_duration_min)}</span>}
            {arrivalLabel(r.return_departure_time, r.route_duration_min) && <span className="ltr-num">{t('vp.arrivesLabel')} {arrivalLabel(r.return_departure_time, r.route_duration_min)}</span>}
            {scheduleOrDateLine(r, legTab ?? 'return')}
          </div>
          {(r.service_class || r.vehicles?.is_sleeper || r.luggage_allowance) && (
            <div className="mt-1 flex items-center gap-1.5 flex-wrap">
              {r.service_class && <span className="px-1.5 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[9.5px] font-bold whitespace-nowrap">{t(`mv.serviceClass.${r.service_class}`)}</span>}
              {r.vehicles?.is_sleeper && <span className="inline-flex items-center gap-0.5 px-1.5 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[9.5px] font-bold whitespace-nowrap"><BedSingle size={9} /> {t('bd.sleeperLabel')}</span>}
              {r.luggage_allowance && <span className="inline-flex items-center gap-0.5 font-sans text-[9.5px] text-[#64748b] whitespace-nowrap"><Luggage size={10} /> <bdi>{r.luggage_allowance}</bdi></span>}
            </div>
          )}
          {departed && <p className="font-sans text-[10.5px] font-semibold text-[#b91c1c] mt-1">{noTimeToday ? t('bus.noTimeTodayHint') : t('bus.departedHint')}</p>}
        </div>
        <div className="text-end shrink-0 flex flex-col items-end gap-1.5">
          {r.fare_per_seat_pkr != null && <p className="font-sans text-[16px] font-black text-[#14532d] ltr-num">₨{fmt(r.fare_per_seat_pkr)}</p>}
          {!departed && <span className="inline-flex items-center gap-0.5 h-8 px-3 rounded-full font-sans text-[11.5px] font-bold bg-[#15803d] text-white">{t('bus.book')} <ChevronRight size={12} className="rtl:rotate-180" /></span>}
        </div>
      </div>
    )
  }
  const renderTrip = (o: TripRow, legTab?: 'departure' | 'return', isBestChoice?: boolean) => (
    <div key={o.id} role="button" tabIndex={0} onClick={() => openTrip(o)} className="relative rounded-2xl bg-white border border-dashed border-[#94a3b8] p-3 pt-4 flex items-center gap-3 active:scale-[0.99] transition-transform cursor-pointer">
      {isBestChoice && bestChoiceRibbon}
      {thumbnail(o.service_logo_url, o.vehicles?.vehicle_type, o.vehicles?.id)}
      <div className="min-w-0 flex-1">
        <p className="font-sans text-[10.5px] font-bold text-[#7c3aed] flex items-center gap-1"><CalendarDays size={11} /> {t('bus.oneOffTrip')} · <span className="ltr-num">{o.travel_date}</span> · {timeLabel(o.departure_time_estimate)}</p>
        <p className="font-sans text-[14px] font-bold text-[#0f172a] truncate mt-0.5"><bdi>{nm(o.origin, o.origin_ur)}</bdi> <ArrowRight size={13} className="inline shrink-0 rtl:rotate-180 text-[#94a3b8]" /> <bdi>{nm(o.destination, o.destination_ur)}</bdi></p>
        <p className="font-sans text-[11.5px] text-[#64748b] truncate mt-1.5 flex items-center gap-1"><Users size={11} /> {o.seats_available} {t(o.vehicles?.is_sleeper ? 'bus.berthsLeft' : 'bus.seatsLeft')} · <bdi>{nm(o.service_name ?? '', o.service_name_ur ?? null)}</bdi>{o.service_help_number ? <> · <span className="ltr-num">{o.service_help_number}</span></> : ''}{o.source_tenant_name ? <> · <MapPinned size={10} className="inline shrink-0" /> {o.source_tenant_name}</> : ''}</p>
      </div>
      <div className="text-end shrink-0 flex flex-col items-end gap-1.5">
        <p className="font-sans text-[16px] font-black text-[#14532d] ltr-num">₨{fmt(o.listed_fare_per_seat_pkr)}</p>
        <span className="inline-flex items-center gap-0.5 h-8 px-3 rounded-full bg-[#15803d] text-white font-sans text-[11.5px] font-bold">{t('bus.book')} <ChevronRight size={12} className="rtl:rotate-180" /></span>
      </div>
    </div>
  )

  return (
    // 5.7, Dec 24 review: this page's own trip/route cards sit at the
    // same z-level as the portal's global FloatingBookingsHub (z-70,
    // fixed bottom-right whenever the rider has any pending/active
    // booking) — same collision already confirmed live and fixed with
    // pb-40 on /portal/marketplace/route/[routeId]. The hub's pill can
    // sit directly on top of (and swallow taps on) a card's own bottom
    // action when it scrolls into the hub's fixed bottom band.
    <div className="flex flex-col gap-4 pb-40">
      {/* 2026-11-23 — real ask, matching a reference design file: the
          plain text hero (title/subtitle/keyword search) is replaced by
          an actual banner — headline + a decorative bus "sticker" + a
          carousel-dot strip, same spirit as the reference's photo
          banner (no real photo asset to drop in, so a large flat bus
          emoji stands in — same emoji vocabulary emojiFor() already
          uses everywhere else on this very page). The keyword search
          box moved down into the destination-grouped browse section
          below (it only ever filtered that list), freeing this banner
          to be purely the visual header the reference shows. */}
      <div className="relative overflow-hidden rounded-[24px] text-white" style={{ backgroundImage: 'linear-gradient(140deg,#0f3d2e,#166534 55%,#15803d)' }}>
        <div className="relative z-10 px-4 pt-4 pb-4 max-w-[68%]">
          <p className="font-sans text-[19px] font-black leading-snug">{t('bus.bannerHeadline')}</p>
          <p className="font-sans text-[12px] text-white/80 mt-1.5 leading-snug">{t('bus.bannerSubline')}</p>
        </div>
        <span className="absolute -bottom-4 end-0 text-[92px] leading-none opacity-90 select-none pointer-events-none" aria-hidden="true">🚌</span>
        <div className="relative z-10 flex justify-center gap-1.5 pb-3">
          <span className="w-1.5 h-1.5 rounded-full bg-white" />
          <span className="w-1.5 h-1.5 rounded-full bg-white/35" />
          <span className="w-1.5 h-1.5 rounded-full bg-white/35" />
        </div>
      </div>

      {/* Order 1 item 2.4: a vehicle owner gets a small way back to their
          own trip-sharing screen right from the page they'd otherwise
          only ever browse other people's buses/cars on. */}
      {ownsVehicle && (
        <Link href="/portal/my-vehicle/trips" className="self-start font-sans text-[12px] font-bold text-[#7c3aed] underline">
          {t('bus.shareOwnVehicleTripLink')}
        </Link>
      )}

      {/* 2026-11-22: real ask — a proper step-based search, matching how
          an air-ticket round trip actually works: From/To → one-way or
          round trip → departure (and return) date → seat count → one
          deliberate Search tap. Only after that does the results area
          (two tabs for a round trip) appear — nothing auto-filters
          while the rider is still filling the form in. */}
      {!searched ? (
        <div className="flex flex-col gap-3">
          {/* 2026-11-27 — real ask, matching a reference design file
              exactly: Monthly Fixed vs General (per-ride) sharing as two
              prominent cards, ABOVE the from/to fields — not a small
              pill tucked inside the form. Same `view` state as before,
              just restyled and repositioned. */}
          <div className="flex items-center gap-2">
            <button onClick={() => setView('perRide')}
              className={`flex-1 min-w-0 rounded-2xl p-3 text-start cursor-pointer border ${view === 'perRide' ? 'bg-[#166534] border-[#166534] text-white' : 'bg-white border-[#e5e7eb] text-[#0f172a]'}`}>
              <span className="flex items-center gap-1.5 font-sans text-[13px] font-bold"><Users2 size={14} /> {t('bus.tabPerRide')}</span>
              <span className={`block font-sans text-[10.5px] mt-0.5 ${view === 'perRide' ? 'text-white/75' : 'text-[#64748b]'}`}>{t('bus.perRideSubline')}</span>
            </button>
            <button onClick={() => { setView('monthly'); setTripType('oneway') }}
              className={`flex-1 min-w-0 rounded-2xl p-3 text-start cursor-pointer border ${view === 'monthly' ? 'bg-[#166534] border-[#166534] text-white' : 'bg-white border-[#e5e7eb] text-[#0f172a]'}`}>
              <span className="flex items-center gap-1.5 font-sans text-[13px] font-bold"><CalendarIcon size={14} /> {t('bus.tabMonthly')}</span>
              <span className={`block font-sans text-[10.5px] mt-0.5 ${view === 'monthly' ? 'text-white/75' : 'text-[#64748b]'}`}>{t('bus.monthlySubline')}</span>
            </button>
          </div>

          <div className="bg-white border border-[#e5e7eb] rounded-[20px] p-3.5 flex flex-col gap-3 shadow-[0_8px_24px_-14px_rgba(15,23,42,0.35)]">
            <div className="flex items-center gap-2">
              <div className="flex-1 min-w-0 bg-[#f8fafc] border border-[#e5e7eb] rounded-xl px-3 py-2">
                <label className="flex items-center gap-1 font-sans text-[9.5px] font-bold uppercase tracking-[0.06em] text-[#94a3b8] mb-1"><MapPin size={10} /> {t('bus.fromLabel')}</label>
                <select value={fromCity} onChange={(e) => setFromCity(e.target.value)} className="w-full font-sans text-[13.5px] font-bold text-[#0f172a] bg-transparent outline-none">
                  <option value="">{t('bus.anyCityOption')}</option>
                  {cityOptions.map((c) => <option key={c.key} value={c.key}>{c.label}</option>)}
                </select>
              </div>
              <button type="button" aria-label={t('bus.swapCitiesAlt')} onClick={() => { const a = fromCity; setFromCity(toCity); setToCity(a) }}
                className="shrink-0 w-9 h-9 rounded-full border border-[#e5e7eb] flex items-center justify-center text-[#166534] cursor-pointer">
                <ArrowRightLeft size={15} />
              </button>
              <div className="flex-1 min-w-0 bg-[#f8fafc] border border-[#e5e7eb] rounded-xl px-3 py-2">
                <label className="flex items-center gap-1 font-sans text-[9.5px] font-bold uppercase tracking-[0.06em] text-[#94a3b8] mb-1"><MapPin size={10} /> {t('bus.toLabel')}</label>
                <select value={toCity} onChange={(e) => setToCity(e.target.value)} className="w-full font-sans text-[13.5px] font-bold text-[#0f172a] bg-transparent outline-none">
                  <option value="">{t('bus.anyCityOption')}</option>
                  {cityOptions.map((c) => <option key={c.key} value={c.key}>{c.label}</option>)}
                </select>
              </div>
            </div>

            {view === 'perRide' && (
              <div className="flex items-center gap-2">
                <button onClick={() => setTripType('oneway')}
                  className={`flex-1 h-10 rounded-xl font-sans text-[12.5px] font-bold cursor-pointer flex items-center justify-center gap-1.5 border ${tripType === 'oneway' ? 'bg-[#166534] text-white border-[#166534]' : 'bg-white text-[#334155] border-[#e5e7eb]'}`}>
                  {t('bus.oneWayOption')} <ArrowRight size={13} className="rtl:rotate-180" />
                </button>
                <button onClick={() => setTripType('roundtrip')}
                  className={`flex-1 h-10 rounded-xl font-sans text-[12.5px] font-bold cursor-pointer flex items-center justify-center gap-1.5 border ${tripType === 'roundtrip' ? 'bg-[#166534] text-white border-[#166534]' : 'bg-white text-[#334155] border-[#e5e7eb]'}`}>
                  <Repeat size={13} /> {t('bus.roundTripOption')}
                </button>
              </div>
            )}

            <div className="flex items-center gap-2">
              <div className="flex-1 min-w-0">
                <label className="flex items-center gap-1 font-sans text-[9.5px] font-bold uppercase tracking-[0.06em] text-[#94a3b8] mb-1"><Users size={10} /> {t('bus.seatsCountLabel')}</label>
                <div className="flex items-center gap-2 bg-[#f8fafc] border border-[#e5e7eb] rounded-lg px-1.5 py-1 h-[34px]">
                  <button type="button" onClick={() => setSeatsWanted((s) => Math.max(1, s - 1))} className="shrink-0 w-6 h-6 rounded-full bg-white border border-[#e5e7eb] flex items-center justify-center cursor-pointer"><Minus size={12} /></button>
                  <span className="flex-1 font-sans text-[14px] font-bold ltr-num text-center">{seatsWanted}</span>
                  <button type="button" onClick={() => setSeatsWanted((s) => Math.min(20, s + 1))} className="shrink-0 w-6 h-6 rounded-full bg-[#166534] text-white flex items-center justify-center cursor-pointer"><Plus size={12} /></button>
                </div>
              </div>
              <div className="flex-1 min-w-0">
                <label className="flex items-center gap-1 font-sans text-[9.5px] font-bold uppercase tracking-[0.06em] text-[#94a3b8] mb-1"><CalendarDays size={10} /> {t('bus.departDateLabel')}</label>
                <input type="date" value={departDate} min={pktToday()} onChange={(e) => setDepartDate(e.target.value)} className="w-full font-sans text-[13px] font-bold text-[#0f172a] bg-[#f8fafc] border border-[#e5e7eb] rounded-lg px-2 h-[34px]" />
              </div>
            </div>

            {/* Always visible once in per-ride mode (matching the
                reference's collapsed hint row), active only once
                round-trip is actually picked — same canSearch gating as
                before, just no longer hidden entirely for one-way. */}
            {view === 'perRide' && (
              tripType === 'roundtrip' ? (
                <div className="flex-1 min-w-0">
                  <label className="block font-sans text-[9.5px] font-bold uppercase tracking-[0.06em] text-[#94a3b8] mb-1">{t('bus.returnDateLabel')}</label>
                  <input type="date" value={returnDate} min={departDate || pktToday()} onChange={(e) => setReturnDate(e.target.value)} className="w-full font-sans text-[13px] font-bold text-[#0f172a] bg-[#f8fafc] border border-[#e5e7eb] rounded-lg px-2 py-1.5" />
                </div>
              ) : (
                <p className="flex items-center gap-1.5 font-sans text-[11px] text-[#94a3b8] bg-[#f8fafc] border border-[#e5e7eb] rounded-lg px-2.5 py-2">
                  <CalendarIcon size={12} /> {t('bus.returnDateCollapsedHint')}
                </p>
              )
            )}

            <button onClick={() => { setSearched(true); setActiveTab('departure'); setDepartureBooked(false); setReturnBooked(false); setLegFares({}); setRoundTripGroupId(null) }} disabled={!canSearch}
              className="w-full h-11 rounded-xl bg-[#166534] text-white font-sans text-[14px] font-bold cursor-pointer disabled:opacity-40 flex items-center justify-center gap-2">
              <Search size={16} /> {t('bus.searchBtn')}
            </button>
          </div>
        </div>
      ) : (
        <div className="bg-white border border-[#e5e7eb] rounded-[20px] p-3.5 flex items-center justify-between gap-3 shadow-[0_8px_24px_-14px_rgba(15,23,42,0.35)]">
          <div className="min-w-0">
            <p className="font-sans text-[13.5px] font-bold text-[#0f172a] truncate">
              <RouteLabel from={cityOptions.find((c) => c.key === fromCity)?.label ?? ''} to={cityOptions.find((c) => c.key === toCity)?.label ?? ''} />
            </p>
            <p className="font-sans text-[11px] text-[#64748b] mt-0.5 ltr-num">
              {departDate}{tripType === 'roundtrip' ? ` ⇄ ${returnDate}` : ''} · {t('rw.seats').replace('{n}', String(seatsWanted))}
            </p>
          </div>
          <div className="flex items-center gap-2 shrink-0">
            <button onClick={() => setSearched(false)} className="flex items-center gap-1 h-8 px-3 rounded-full bg-[#f1f5f9] font-sans text-[11.5px] font-bold text-[#334155] cursor-pointer">
              <Pencil size={11} /> {t('bus.editSearchBtn')}
            </button>
            <button onClick={resetSearch} aria-label={t('bus.clearSearchBtn')} className="w-8 h-8 rounded-full bg-[#fef2f2] flex items-center justify-center text-[#b91c1c] cursor-pointer">
              <X size={14} />
            </button>
          </div>
        </div>
      )}


      {/* 2026-11-23 — real ask, matching a reference design file: each
          filter row gets its own labeled heading (funnel/pin icon + text)
          instead of a bare pill row, same pattern for vehicle and city. */}
      <p className="flex items-center gap-1.5 font-sans text-[12px] font-bold text-[#334155]"><FilterIcon size={13} className="text-[#166534]" /> {t('bus.filterByVehicleHeading')}</p>
      <div className="flex gap-2 overflow-x-auto hide-scrollbar -mt-1.5">
        {/* Dec 29 retest 4.2: car/rickshaw/bike never actually post a
            bus-style scheduled route, so these 3 pills only ever
            filtered down to an empty, confusing result. "All"/"Shared
            (bus/van)" are the only two states that ever meant anything
            different here. */}
        {([null, 'shared'] as const).map((g) => (
          <button key={g ?? 'all'} onClick={() => setVehicleGroup(g)}
            className={`shrink-0 h-9 px-3.5 rounded-full font-sans text-[12.5px] font-bold border flex items-center gap-1 ${vehicleGroup === g ? 'bg-[#166534] text-white border-[#166534]' : 'bg-white text-[#334155] border-[#e5e7eb]'}`}>
            {g === null ? t('bus.filterAll') : t('bus.filterShared')}
            {vehicleGroup === g && <Check size={11} />}
          </button>
        ))}
      </div>

      <FarePolicyCard service="seat" defaultOpen={false} />

      {searched ? (
        <section className="flex flex-col gap-2.5">
          {/* 2026-11-22: real ask — "two tabs will appear, one for
              departure and 2nd for return... user will keep changing
              the dates while in the tabs to search the cheapest bus."
              Each tab keeps its own editable date (prefilled from the
              search form) and runs the exact same cheapest-first
              filtering against that date — picking a bus from the
              Departure tab auto-switches here to Return once booked
              (handleLegBooked), same as two independent one-way
              searches, any operator either side. */}
          {tripType === 'roundtrip' && (
            <>
              {/* Real ask, 2026-11-23 — "we can't go back to choose the
                  return ride because the rider needs to book the
                  departure first in case he wants a return seat too."
                  The Return tab stays locked (not just unstyled — a
                  real disabled button) until departureBooked flips
                  true, which only happens from a real successful
                  booking (handleLegBooked), which also auto-switches
                  here for the rider — so this lock is normally never
                  even seen, just a safety rail if they try to skip
                  ahead. */}
              <div className="flex gap-1 bg-[#f1f5f9] rounded-full p-1">
                {(['departure', 'return'] as const).map((tb) => {
                  const locked = tb === 'return' && !departureBooked
                  return (
                    <button key={tb} onClick={() => !locked && setActiveTab(tb)} disabled={locked}
                      className={`flex-1 h-9 rounded-full font-sans text-[12.5px] font-bold cursor-pointer flex items-center justify-center gap-1.5 disabled:cursor-not-allowed disabled:opacity-50 ${activeTab === tb ? 'bg-white text-[#166534] shadow-sm' : 'text-[#64748b]'}`}>
                      {locked ? <Lock size={11} /> : (tb === 'departure' ? departureBooked : returnBooked) && <Check size={12} className="text-[#16a34a]" />}
                      {tb === 'departure' ? t('bus.departureTabLabel') : t('bus.returnTabLabel2')}
                    </button>
                  )
                })}
              </div>
              {activeTab === 'departure' && !departureBooked && (
                <p className="font-sans text-[11px] text-[#64748b] -mt-1.5">{t('bus.bookDepartureFirstHint')}</p>
              )}
              {departureBooked && returnBooked && legFares.departure != null && legFares.return != null && (
                <p className="font-sans text-[12px] font-semibold text-[#166534] bg-[#F0FDF4] rounded-lg px-3 py-2 -mt-1.5">
                  {t('bus.roundTripTotalLabel')} ₨{fmt(legFares.departure + legFares.return)}
                  <span className="font-normal text-[#4a564e]"> ({t('bus.departureTabLabel')} ₨{fmt(legFares.departure)} + {t('bus.returnTabLabel2')} ₨{fmt(legFares.return)})</span>
                </p>
              )}
            </>
          )}

          <div className="flex items-center gap-2 flex-wrap">
            <input type="date" value={activeTab === 'return' ? returnDate : departDate}
              min={activeTab === 'return' ? (departDate || pktToday()) : pktToday()}
              onChange={(e) => (activeTab === 'return' ? setReturnDate(e.target.value) : setDepartDate(e.target.value))}
              className="font-sans text-[12.5px] font-bold text-[#0f172a] bg-[#f8fafc] border border-[#e5e7eb] rounded-lg px-2 py-1.5" />
            <div className="flex gap-1 bg-[#f1f5f9] rounded-full p-0.5 shrink-0">
              {(['price', 'time'] as const).map((s) => (
                <button key={s} onClick={() => setSortBy(s)} className={`h-7 px-2.5 rounded-full font-sans text-[11px] font-bold cursor-pointer ${sortBy === s ? 'bg-white text-[#166534] shadow-sm' : 'text-[#64748b]'}`}>
                  {s === 'price' ? t('bus.sortCheapest') : t('bus.sortEarliest')}
                </button>
              ))}
            </div>
          </div>

          {/* Real ask, same day — "also there will be option inside the
              tabs for service type like sleeper, business class,
              economy etc." Reuses vehicle_routes.service_class, the
              same column RouteDetailPanel already shows as a badge. */}
          <div className="flex gap-1.5 overflow-x-auto hide-scrollbar">
            <button onClick={() => setServiceClassFilter(null)} className={`shrink-0 h-8 px-3 rounded-full font-sans text-[11.5px] font-bold border ${!serviceClassFilter ? 'bg-[#166534] text-white border-[#166534]' : 'bg-white text-[#334155] border-[#e5e7eb]'}`}>{t('bus.anyServiceClassOption')}</button>
            {SERVICE_CLASSES.map((sc) => (
              <button key={sc} onClick={() => setServiceClassFilter(sc)} className={`shrink-0 h-8 px-3 rounded-full font-sans text-[11.5px] font-bold border ${serviceClassFilter === sc ? 'bg-[#166534] text-white border-[#166534]' : 'bg-white text-[#334155] border-[#e5e7eb]'}`}>{t(`mv.serviceClass.${sc}`)}</button>
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="font-sans text-[13px] font-bold text-[#0f172a]">
              {t(legResults.routes.length + legResults.trips.length + legReturnMatches.length === 1 ? 'bus.searchResultsHeadingSingular' : 'bus.searchResultsHeading')
                .replace('{n}', String(legResults.routes.length + legResults.trips.length + legReturnMatches.length))
                .replace('{route}', routeArrowText(
                  cityOptions.find((c) => c.key === (activeTab === 'return' ? toCity : fromCity))?.label ?? '',
                  cityOptions.find((c) => c.key === (activeTab === 'return' ? fromCity : toCity))?.label ?? ''
                ))}
            </p>
            {cheapestLegFare != null && <p className="font-sans text-[11.5px] font-bold text-[#166534] shrink-0">{t('bus.cheapestFareLabel')} ₨{fmt(cheapestLegFare)}</p>}
          </div>
          {legResults.routes.length === 0 && legResults.trips.length === 0 && legReturnMatches.length === 0 && (
            <p className="text-center font-sans text-[13px] text-[#64748b] py-10">{t('bus.noResultsForPairHint')}</p>
          )}
          {/* Order 1 item 2: cars sharing this exact route, as their own
              section rather than silently mixed into the bus list (the
              only thing distinguishing a renderTrip card before this was
              its dashed border) -- shown first, with its own hint, when
              no bus matched at all. */}
          {(() => {
            const hasBuses = legResults.routes.length > 0 || legReturnMatches.length > 0
            const busSection = (
              <>
                {legResults.routes.map((r) => renderRoute(r, activeTab, r.id === legBestChoiceId))}
                {legReturnMatches.map((r) => renderOwnReturnLeg(r, r.id === legBestChoiceId, activeTab))}
              </>
            )
            const carSection = legResults.trips.length > 0 && (
              <div className="flex flex-col gap-2.5">
                {!hasBuses && <p className="font-sans text-[12.5px] font-semibold text-[#7c3aed]">{t('bus.noBusesCarsHint')}</p>}
                <p className="font-sans text-[12.5px] font-bold text-[#0f172a]">{t('bus.carsSectionHeading')}</p>
                {legResults.trips.map((o) => renderTrip(o, activeTab, o.id === legBestChoiceId))}
              </div>
            )
            return hasBuses ? <>{busSection}{carSection}</> : <>{carSection}{busSection}</>
          })()}
        </section>
      ) : (
      <>
      {shown.length === 0 && <p className="text-center font-sans text-[13px] text-[#64748b] py-10">{t('bus.empty')}</p>}

      {shown.map((g) => {
        const groupFares = [
          ...g.routes.map((r) => r.is_monthly_fixed ? null : r.fare_per_seat_pkr),
          ...g.trips.map((o) => o.listed_fare_per_seat_pkr),
        ].filter((f): f is number => f != null)
        const groupCheapest = groupFares.length ? Math.min(...groupFares) : null
        // B5: same "nothing to compare against" guard as legBestChoiceId above.
        const groupBestChoiceId = groupCheapest == null || groupFares.length <= 1 ? null
          : (g.routes.find((r) => !r.is_monthly_fixed && r.fare_per_seat_pkr === groupCheapest)
            ?? g.trips.find((o) => o.listed_fare_per_seat_pkr === groupCheapest))?.id ?? null
        return (
          <section key={g.key} className="flex flex-col gap-2.5">
            <p className="flex items-center gap-2 font-sans text-[16px] font-extrabold text-[#0f172a]"><span className="w-1.5 h-5 rounded-full bg-[#16a34a]" /> <bdi>{g.label}</bdi></p>
            {g.routes.map((r) => renderRoute(r, undefined, r.id === groupBestChoiceId))}
            {g.trips.map((o) => renderTrip(o, undefined, o.id === groupBestChoiceId))}
          </section>
        )
      })}
      </>
      )}

      {crossTenantTarget && (
        <MobilityBottomSheet
          title={crossTenantTarget.kind === 'trip' ? t('bus.carSeatSheetTitle') : (crossTenantTarget.row.source_tenant_name ? t('bus.crossTenantSheetTitle') : t('bus.confirmBookingBtn'))}
          onClose={() => setCrossTenantTarget(null)}>
          <div className="flex flex-col gap-3">
            {crossTenantTarget.row.source_tenant_name && (
              <p className="font-sans text-[11.5px] font-bold text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-2.5 py-1.5 inline-flex items-center gap-1 self-start">
                <MapPinned size={12} /> {crossTenantTarget.row.source_tenant_name}
              </p>
            )}
            <p className="font-sans text-[15px] font-bold text-[#0f172a]">
              <bdi>{nm(crossTenantTarget.row.origin, crossTenantTarget.row.origin_ur)}</bdi> → <bdi>{nm(crossTenantTarget.row.destination, crossTenantTarget.row.destination_ur)}</bdi>
            </p>
            <p className="font-sans text-[12.5px] text-[#64748b]">
              {crossTenantTarget.row.vehicles ? vehicleDisplayName(crossTenantTarget.row.vehicles.vehicle_type, crossTenantTarget.row.vehicles.model, isUrdu ? crossTenantTarget.row.vehicles.vehicle_categories?.name_ur : null) : '—'} · {crossTenantTarget.row.vehicles?.owner_name}
            </p>
            {crossTenantTarget.kind === 'route' && (
              bookingLegTab ? (
                <p className="font-sans text-[13px] font-semibold text-[#0f172a] ltr-num">{t('bus.travelDateLabel')}: {bookDate}</p>
              ) : (
                <div>
                  <label className="block font-sans text-[11.5px] font-bold text-[#64748b] mb-1">{t('bus.travelDateLabel')}</label>
                  <input type="date" value={bookDate} min={pktToday()} onChange={(e) => setBookDate(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
                </div>
              )
            )}
            <div>
              <label className="block font-sans text-[11.5px] font-bold text-[#64748b] mb-1">{t('bus.seatsLabel')}</label>
              {crossTenantTarget.kind === 'trip' ? (
                <div className="flex items-center gap-3">
                  <button type="button" onClick={() => setBookSeats((n) => Math.max(1, n - 1))}
                    className="w-9 h-9 rounded-lg border border-[#e5e2d0] flex items-center justify-center cursor-pointer text-[#166534] disabled:opacity-40" disabled={bookSeats <= 1}>
                    <Minus size={15} />
                  </button>
                  <span className="font-sans text-[16px] font-bold text-[#0f172a] ltr-num w-6 text-center">{bookSeats}</span>
                  <button type="button" onClick={() => setBookSeats((n) => Math.min(crossTenantTarget.row.seats_available, n + 1))}
                    className="w-9 h-9 rounded-lg border border-[#e5e2d0] flex items-center justify-center cursor-pointer text-[#166534] disabled:opacity-40" disabled={bookSeats >= crossTenantTarget.row.seats_available}>
                    <Plus size={15} />
                  </button>
                </div>
              ) : (
                <input type="number" min={1} value={bookSeats} onChange={(e) => setBookSeats(Math.max(1, Number(e.target.value)))} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
              )}
            </div>
            {crossTenantTarget.kind === 'trip' && (
              <div>
                <label className="block font-sans text-[11.5px] font-bold text-[#64748b] mb-1">{t('bus.pickupPointLabel')}</label>
                <input value={bookPickupPoint} onChange={(e) => setBookPickupPoint(e.target.value)} placeholder={t('bus.pickupPointPlaceholder')}
                  className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
              </div>
            )}
            <p className="font-sans text-[16px] font-black text-[#14532d]">
              <span className="ltr-num">₨{fmt((crossTenantTarget.kind === 'route' ? crossTenantTarget.row.fare_per_seat_pkr ?? 0 : crossTenantTarget.row.listed_fare_per_seat_pkr) * bookSeats)}</span>
            </p>
            <button onClick={confirmCrossTenantBooking} disabled={booking || (crossTenantTarget.kind === 'route' && !bookDate)}
              className="w-full py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
              {booking ? t('action.saving') : t('bus.confirmBookingBtn')}
            </button>
          </div>
        </MobilityBottomSheet>
      )}
      {openRouteId && (
        <RouteBookingSheet routeId={openRouteId} onClose={() => setOpenRouteId(null)}
          // H7, overnight order Dec 28: a plain one-way tap (bookingLegTab
          // stays null, not 'departure') fell through this ternary to
          // undefined, silently discarding the date the rider actually
          // searched for and reopening the date box empty.
          // Retest 1.5, Dec 28: that same null-bookingLegTab case is
          // also how the public /transport page's own "Book" link
          // lands here (?open=routeId&date=...) -- departDate is this
          // page's own From/To search widget state, always defaulting
          // to today, so a future-dated search still opened on today.
          // bookDate (set from the URL's date param, above) is the
          // one that actually carries what the rider searched for.
          initialDate={bookingLegTab === 'return' ? returnDate : bookingLegTab === 'departure' ? departDate : (bookDate || departDate)}
          initialSeats={bookingLegTab ? seatsWanted : undefined}
          onBooked={handleLegBooked}
          compact={!!bookingLegTab}
          tripGroupId={tripType === 'roundtrip' ? roundTripGroupId : null} />
      )}
      {ownReturnLegRouteId && (
        <OwnReturnLegSheet routeId={ownReturnLegRouteId} travelDate={ownReturnLegDate} seatsWanted={seatsWanted}
          isGenuineReturn={tripType === 'roundtrip' && bookingLegTab === 'return'}
          isRoundTripReturn={tripType === 'roundtrip' && bookingLegTab === 'return'}
          availableOverride={availByKey[`${ownReturnLegRouteId}|${ownReturnLegDate}`] ?? null}
          tripGroupId={tripType === 'roundtrip' ? roundTripGroupId : null}
          outboundSummary={tripType === 'roundtrip' && bookingLegTab === 'return' && legFares.departure != null ? {
            routeLabel: `${cityOptions.find((c) => c.key === fromCity)?.label ?? fromCity} → ${cityOptions.find((c) => c.key === toCity)?.label ?? toCity}`,
            date: departDate, seats: seatsWanted, farePkr: legFares.departure,
          } : null}
          onClose={() => setOwnReturnLegRouteId(null)} onBooked={handleLegBooked} />
      )}
      {openedCarBookingId && (
        <RideLifecycleSheet bookingId={openedCarBookingId} onClose={() => setOpenedCarBookingId(null)} />
      )}
    </div>
  )
}
