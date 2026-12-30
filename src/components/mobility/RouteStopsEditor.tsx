'use client'

// Village stops along a posted route. Real gap found live, 2026-10-20:
// "neither any village stop appear on that route automatically" —
// villages_near_path only ever matches villages that already have
// lat/lng, and in practice almost none do yet (most committees have
// never recorded a village's coordinates at all, only its name and
// flat delivery fee). Relying on that alone left "automatic" suggesting
// nothing for anyone. Fixed by sampling real points along the driver's
// own chosen road path and reverse-geocoding each one via Photon (the
// same free geocoder LocationPickerSheet already uses) — this needs no
// pre-existing village data at all, so a real automatic suggestion
// shows up the very first time, for every committee. villages_near_path
// still runs alongside it and wins when it has a real match (so
// confirming a stop against a known village still backfills that
// village's coordinates, same as before) — Photon fills the gap, it
// doesn't replace that path.
//
// Each stop — added or still-suggested — now also shows its approx.
// arrival time, same calculation the rider's own stop board uses
// (estimateArrivalTime, src/lib/roadRoute.ts), so a driver can see
// before confirming a stop whether its timing actually makes sense.
//
// 2026-11-19: real terminal model (918) — a long-distance route's real
// stops are terminals (fleet_counters: city + optional name, already
// built "for when a city has more than one counter"), with a real
// scheduled arrival/departure, not just a free-text label + pin. A
// vehicle inside a fleet can now link a stop to one of that fleet's
// own terminals and set its schedule; a solo vehicle with no fleet
// keeps exactly the village/Photon flow above, unchanged.

import { useEffect, useState } from 'react'
import dynamic from 'next/dynamic'
import { MapPin, Plus, Building2, Clock, X, Pencil } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LocationPickerSheet, type PickedLocation, geocodeReverse } from '@/components/mobility/LocationPickerSheet'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { haversineKm, estimateArrivalTime, estimateReturnArrivalTime, type EtaEstimate } from '@/lib/roadRoute'
import { RouteLabel } from '@/components/transport/RouteLabel'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

interface Stop {
  id: string; label: string; label_ur: string | null; lat: number; lng: number; stop_order: number
  counter_id: string | null; arrival_time: string | null; departure_time: string | null
}
interface NearbyVillage { village_id: string; name: string; name_ur: string | null; lat: number; lng: number; distance_km: number }
interface Suggestion { key: string; label: string; lat: number; lng: number; villageId: string | null; nameUr: string | null }
interface Terminal { id: string; city: string; name: string | null; lat: number | null; lng: number | null }
interface FareZone { from_city: string; to_city: string; fare_pkr: number; is_auto_calculated: boolean }
interface StopFare { from_stop_id: string; to_stop_id: string; fare_pkr: number }
interface RefundTier { min_hours_before_departure: number; refund_pct: number }

function fmt(n: number) { return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

const DEDUPE_KM = 0.6
const NEARBY_COUNTER_KM = 0.5

export function RouteStopsEditor({ routeId, vehicleId, origin, destination, routePath, departureTime, durationMin, returnDepartureTime, fareMode, farePerSeatPkr, farePerKmMinPkr, farePerKmMaxPkr, roundTripDiscountPct, onFareChanged, onClose }: {
  routeId: string; vehicleId?: string | null; origin?: string | null; destination?: string | null; routePath: { lat: number; lng: number }[] | null; departureTime?: string | null; durationMin?: number | null; returnDepartureTime?: string | null
  fareMode?: string | null; farePerSeatPkr?: number | null
  farePerKmMinPkr?: number | null; farePerKmMaxPkr?: number | null; roundTripDiscountPct?: number | null
  onFareChanged?: () => void; onClose: () => void
}) {
  const { t, isUrdu } = useLocale()
  const supabase = createClient()
  const [stops, setStops] = useState<Stop[]>([])
  const [suggestions, setSuggestions] = useState<Suggestion[]>([])
  const [suggestionsLoading, setSuggestionsLoading] = useState(false)
  const [loading, setLoading] = useState(true)
  const [adding, setAdding] = useState(false)
  const [removingId, setRemovingId] = useState<string | null>(null)
  const [showPicker, setShowPicker] = useState(false)
  const [terminals, setTerminals] = useState<Terminal[]>([])
  const [schedulingStop, setSchedulingStop] = useState<Stop | 'new' | null>(null)
  const [scheduleTerminalId, setScheduleTerminalId] = useState('')
  const [scheduleArrival, setScheduleArrival] = useState('')
  const [scheduleDeparture, setScheduleDeparture] = useState('')
  const [savingSchedule, setSavingSchedule] = useState(false)
  // 922: the SAFAR mockup's "Route editor" treats a fleet route's stops
  // as terminals-only, with distance and fare derived automatically —
  // this is the bus-system path, gated on the route actually being in
  // terminal_zone mode (never shown for a solo/village route, which
  // keeps the village/Photon flow below completely unchanged).
  const isTerminalZone = fareMode === 'terminal_zone'
  const [fareZones, setFareZones] = useState<FareZone[]>([])
  const [totalDistanceKm, setTotalDistanceKm] = useState<number | null>(null)
  const [zonesLoading, setZonesLoading] = useState(false)
  const [editingBaseFare, setEditingBaseFare] = useState(false)
  const [baseFareInput, setBaseFareInput] = useState(String(farePerSeatPkr ?? ''))
  const [vehicleSeats, setVehicleSeats] = useState<number | null>(null)
  const [savingBaseFare, setSavingBaseFare] = useState(false)
  const [overridePair, setOverridePair] = useState<{ from: string; to: string } | null>(null)
  const [overrideInput, setOverrideInput] = useState('')
  const [savingOverride, setSavingOverride] = useState(false)

  // Stop-pair fare policy (job 2, migration 1153): a finer-grained
  // alternative to the terminal_zone city-pair system above, available
  // on any non-terminal-zone route (village/Photon stops or a solo
  // vehicle's own terminals) — saving a per-km range here is what
  // switches the route into fare_mode = 'stop_pair' server-side.
  const [perKmMin, setPerKmMin] = useState(String(farePerKmMinPkr ?? ''))
  const [perKmMax, setPerKmMax] = useState(String(farePerKmMaxPkr ?? ''))
  const [roundTripDiscount, setRoundTripDiscount] = useState(String(roundTripDiscountPct ?? 0))
  const [savingPolicy, setSavingPolicy] = useState(false)
  // Dec 29 retest item 3: QA-COA-03 Peshawar→Karachi's own per-km range
  // (10-20/km) produced a ~₨16,617 full-route estimate over the real
  // ~1,108km haversine distance between its first and last stop -- way
  // above any real bus's fare for the identical city pair. A cheap,
  // non-blocking sanity check: once the route is "long" (>300km stop-
  // to-stop) and a real standard-bus route exists for the same city
  // pair, flag an estimate at the saved per-km max that comes out
  // above ~2x that bus's own headline fare.
  const [fareSanityWarning, setFareSanityWarning] = useState<string | null>(null)
  const [stopFares, setStopFares] = useState<StopFare[]>([])
  const [stopFaresLoading, setStopFaresLoading] = useState(false)
  const [newPairFrom, setNewPairFrom] = useState('')
  const [newPairTo, setNewPairTo] = useState('')
  const [newPairFareInput, setNewPairFareInput] = useState('')
  const [editingPairFare, setEditingPairFare] = useState<{ from: string; to: string } | null>(null)
  const [editPairFareInput, setEditPairFareInput] = useState('')
  const [savingPairFare, setSavingPairFare] = useState(false)
  const [refundTiers, setRefundTiers] = useState<RefundTier[]>([])
  const [refundTiersLoading, setRefundTiersLoading] = useState(false)
  const [newTierHours, setNewTierHours] = useState('')
  const [newTierPct, setNewTierPct] = useState('')
  const [savingTiers, setSavingTiers] = useState(false)

  const loadStopFares = async () => {
    setStopFaresLoading(true)
    const { data } = await supabase.from('route_stop_fares').select('from_stop_id, to_stop_id, fare_pkr').eq('route_id', routeId)
    setStopFares((data ?? []) as StopFare[])
    setStopFaresLoading(false)
  }
  const loadRefundTiers = async () => {
    setRefundTiersLoading(true)
    const { data } = await supabase.from('route_refund_tiers').select('min_hours_before_departure, refund_pct').eq('route_id', routeId).order('min_hours_before_departure', { ascending: false })
    setRefundTiers((data ?? []) as RefundTier[])
    setRefundTiersLoading(false)
  }

  const savePolicy = async () => {
    const min = perKmMin ? Number(perKmMin) : null
    const max = perKmMax ? Number(perKmMax) : null
    const discount = Number(roundTripDiscount) || 0
    setSavingPolicy(true)
    const { error } = await supabase.rpc('set_route_fare_policy', { p_route_id: routeId, p_fare_per_km_min_pkr: min, p_fare_per_km_max_pkr: max, p_round_trip_discount_pct: discount })
    setSavingPolicy(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.policySavedToast'))
    onFareChanged?.()
  }

  const saveStopFare = async (fromId: string, toId: string, fareInput: string, onDone: () => void) => {
    const val = Number(fareInput)
    if (!val || val <= 0) { toast.error(t('mv.enterTotalFareError')); return }
    setSavingPairFare(true)
    const { error } = await supabase.rpc('set_route_stop_fare', { p_route_id: routeId, p_from_stop_id: fromId, p_to_stop_id: toId, p_fare_pkr: val })
    setSavingPairFare(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('action.saved', 'Saved'))
    onDone()
    loadStopFares()
    onFareChanged?.()
  }

  const addRefundTierRow = () => {
    const hours = Number(newTierHours); const pct = Number(newTierPct)
    if (newTierHours === '' || hours < 0 || newTierPct === '' || pct < 0 || pct > 100) { toast.error(t('mv.refundTierInvalidError')); return }
    setRefundTiers((prev) => [...prev.filter((x) => x.min_hours_before_departure !== hours), { min_hours_before_departure: hours, refund_pct: pct }].sort((a, b) => b.min_hours_before_departure - a.min_hours_before_departure))
    setNewTierHours(''); setNewTierPct('')
  }
  const removeRefundTierRow = (hours: number) => setRefundTiers((prev) => prev.filter((x) => x.min_hours_before_departure !== hours))
  const saveRefundTiers = async () => {
    setSavingTiers(true)
    const { error } = await supabase.rpc('set_route_refund_tiers', { p_route_id: routeId, p_tiers: refundTiers })
    setSavingTiers(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.scheduleSavedToast'))
    loadRefundTiers()
  }

  const loadZones = async () => {
    if (!isTerminalZone) return
    setZonesLoading(true)
    const { data } = await supabase.rpc('fleet_route_fare_zones', { p_route_id: routeId })
    const result = data as { zones: FareZone[]; total_distance_km: number | null } | null
    setFareZones(result?.zones ?? [])
    setTotalDistanceKm(result?.total_distance_km ?? null)
    setZonesLoading(false)
  }

  const buildSuggestions = async (currentStops: Stop[]) => {
    if (!routePath || routePath.length < 2) { setSuggestions([]); return }
    setSuggestionsLoading(true)

    const { data: v } = await supabase.rpc('villages_near_path', { p_path: routePath, p_max_km: 2 })
    const fromVillages: Suggestion[] = ((v as NearbyVillage[] | null) ?? []).map((row) => ({
      key: `village:${row.village_id}`, label: row.name, nameUr: row.name_ur, lat: row.lat, lng: row.lng, villageId: row.village_id,
    }))

    // Sample points along the path (skip the very start/end — those
    // are the route's own origin/destination already) and reverse-
    // geocode each via Photon for a real place name. Real gap found
    // live: rural Pakistan has very sparse OSM coverage — Photon
    // genuinely returns zero features for a real point in the middle
    // of farmland (confirmed directly), which left the whole
    // suggestion list empty for exactly the routes most likely to need
    // it. A point with no nearby named feature still becomes a
    // suggestion — just with a generic "Stop N" label instead of a
    // real place name — so there is always something to tap and
    // confirm, never a dead end; the driver can still rename it (the
    // label field stays editable everywhere else in this app too).
    const cum: number[] = [0]
    for (let i = 1; i < routePath.length; i++) cum.push(cum[i - 1] + haversineKm(routePath[i - 1], routePath[i]))
    const total = cum[cum.length - 1] || 1
    const fractions = [0.2, 0.4, 0.6, 0.8]
    const samplePoints = fractions.map((f) => {
      const targetDist = f * total
      let idx = 0
      for (; idx < cum.length; idx++) if (cum[idx] >= targetDist) break
      return routePath[Math.min(idx, routePath.length - 1)]
    })
    const geocoded = await Promise.all(samplePoints.map((p) => geocodeReverse(p.lat, p.lng, isUrdu).then((label) => ({ label, p }))))
    const fromPhoton: Suggestion[] = geocoded.map((g, i) => ({
      key: `photon:${i}`, label: g.label || t('mv.genericStopLabel').replace('{n}', String(i + 1)), nameUr: null, lat: g.p.lat, lng: g.p.lng, villageId: null,
    }))

    // De-dupe by real proximity (not exact label text) against both
    // already-added stops and each other — a village match and a
    // Photon-geocoded point for the same spot shouldn't both show up.
    const seen: { lat: number; lng: number }[] = currentStops.map((s) => ({ lat: s.lat, lng: s.lng }))
    const result: Suggestion[] = []
    for (const s of [...fromVillages, ...fromPhoton]) {
      const isDupe = seen.some((p) => haversineKm(p, s) < DEDUPE_KM)
      if (!isDupe) { result.push(s); seen.push({ lat: s.lat, lng: s.lng }) }
    }
    setSuggestions(result)
    setSuggestionsLoading(false)
  }

  const load = async () => {
    const { data } = await supabase.from('route_stops').select('id, label, label_ur, lat, lng, stop_order, counter_id, arrival_time, departure_time').eq('route_id', routeId).order('stop_order')
    const rows = (data ?? []) as Stop[]
    setStops(rows)
    setLoading(false)
    if (isTerminalZone) loadZones()
    else { buildSuggestions(rows); loadStopFares(); loadRefundTiers() }
  }

  useEffect(() => { load() }, [routeId]) // eslint-disable-line react-hooks/exhaustive-deps

  const removeStop = async (stop: Stop) => {
    if (!confirm(t('mv.removeStopConfirm'))) return
    setRemovingId(stop.id)
    const { error } = await supabase.rpc('delete_route_stop', { p_stop_id: stop.id })
    setRemovingId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.stopRemovedToast'))
    if (isTerminalZone) await supabase.rpc('recompute_route_fare_zones', { p_route_id: routeId })
    load()
    onFareChanged?.()
  }

  const saveBaseFare = async () => {
    const val = Number(baseFareInput)
    if (!val || val <= 0) { toast.error(t('mv.enterTotalFareError')); return }
    setSavingBaseFare(true)
    const { error } = await supabase.rpc('set_route_base_fare', { p_route_id: routeId, p_fare_per_seat_pkr: val })
    setSavingBaseFare(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.baseFareUpdatedToast'))
    setEditingBaseFare(false)
    loadZones()
    onFareChanged?.()
  }

  const openOverride = (z: FareZone) => { setOverridePair({ from: z.from_city, to: z.to_city }); setOverrideInput(String(z.fare_pkr)) }
  const saveOverride = async () => {
    if (!overridePair) return
    const val = Number(overrideInput)
    if (!val || val <= 0) { toast.error(t('mv.enterTotalFareError')); return }
    setSavingOverride(true)
    const { error } = await supabase.rpc('set_route_fare_zone_fare', { p_route_id: routeId, p_from_city: overridePair.from, p_to_city: overridePair.to, p_fare_pkr: val })
    setSavingOverride(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.zoneOverrideSavedToast'))
    setOverridePair(null)
    loadZones()
  }
  const resetOverride = async (z: FareZone) => {
    const { error } = await supabase.rpc('clear_route_fare_zone_override', { p_route_id: routeId, p_from_city: z.from_city, p_to_city: z.to_city })
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.zoneOverrideResetToast'))
    loadZones()
  }

  // Terminal picking only applies when this vehicle actually belongs
  // to a fleet (fleet_counters.fleet_id) — a solo vehicle has no
  // terminal network to pick from, and keeps the village/Photon flow
  // above exactly as it already works.
  useEffect(() => {
    if (!vehicleId) return
    supabase.from('vehicles').select('fleet_id, total_seats').eq('id', vehicleId).single().then(({ data }) => {
      const row = data as { fleet_id: string | null; total_seats: number | null } | null
      setVehicleSeats(row?.total_seats ?? null)
      if (!row?.fleet_id) return
      supabase.rpc('my_fleet_counters', { p_fleet_id: row.fleet_id }).then(({ data: c }) =>
        setTerminals(((c ?? []) as Terminal[])))
    })
  }, [vehicleId]) // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    setFareSanityWarning(null)
    const max = Number(perKmMax)
    if (!max || max <= 0 || stops.length < 2 || !origin || !destination) return
    const first = stops[0]; const last = stops[stops.length - 1]
    const distanceKm = haversineKm({ lat: first.lat, lng: first.lng }, { lat: last.lat, lng: last.lng })
    if (distanceKm < 300) return
    const estimate = distanceKm * max
    let cancelled = false
    supabase.from('vehicle_routes').select('route_headline_fare_per_seat, vehicles!inner(vehicle_type)')
      .ilike('origin', origin).ilike('destination', destination).eq('is_active', true).eq('vehicles.vehicle_type', 'bus').neq('id', routeId)
      .then(({ data }) => {
        if (cancelled) return
        const busFares = ((data ?? []) as { route_headline_fare_per_seat: number | null }[]).map((r) => r.route_headline_fare_per_seat).filter((f): f is number => !!f && f > 0)
        if (busFares.length === 0) return
        const busFare = Math.min(...busFares)
        if (estimate > busFare * 2) setFareSanityWarning(t('mv.fareSanityWarning').replace('{estimate}', fmt(estimate)).replace('{busFare}', fmt(busFare)))
      })
    return () => { cancelled = true }
  }, [perKmMax, stops, origin, destination, routeId]) // eslint-disable-line react-hooks/exhaustive-deps

  // 2026-12-24 review, 4.8: a stop dropped right next to one of this
  // fleet's own terminals used to stay completely unlinked unless the
  // owner separately opened "Add a terminal stop" and picked it by name
  // from a dropdown — the terminal-incharge gating on counter_id
  // (is_terminal_incharge_or_admin) never actually applied to a stop
  // added this way. Auto-link it instead whenever the picked point is
  // genuinely close to one of this fleet's terminals, same radius as
  // the de-dupe check above.
  const nearbyTerminal = (p: { lat: number; lng: number }) =>
    terminals.find((term) => term.lat != null && term.lng != null && haversineKm({ lat: term.lat, lng: term.lng }, p) < NEARBY_COUNTER_KM)

  const addSuggestion = async (s: Suggestion) => {
    setAdding(true)
    const terminal = nearbyTerminal(s)
    const { error } = await supabase.rpc('create_route_stop', {
      p_route_id: routeId, p_label: s.label, p_label_ur: s.nameUr, p_lat: s.lat, p_lng: s.lng, p_village_id: s.villageId, p_stop_order: stops.length + 1,
      ...(terminal ? { p_counter_id: terminal.id, p_arrival_time: null, p_departure_time: null } : {}),
    })
    setAdding(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(terminal ? t('mv.stopLinkedToTerminalToast').replace('{terminal}', terminal.name ? `${terminal.city} · ${terminal.name}` : terminal.city) : t('mv.stopAddedToast'))
    load()
  }

  const addManualStop = async (loc: PickedLocation) => {
    setShowPicker(false)
    setAdding(true)
    const terminal = nearbyTerminal(loc)
    const { error } = await supabase.rpc('create_route_stop', {
      p_route_id: routeId, p_label: loc.label, p_label_ur: null, p_lat: loc.lat, p_lng: loc.lng, p_village_id: null, p_stop_order: stops.length + 1,
      ...(terminal ? { p_counter_id: terminal.id, p_arrival_time: null, p_departure_time: null } : {}),
    })
    setAdding(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(terminal ? t('mv.stopLinkedToTerminalToast').replace('{terminal}', terminal.name ? `${terminal.city} · ${terminal.name}` : terminal.city) : t('mv.stopAddedToast'))
    load()
  }

  const openNewTerminalStop = () => { setSchedulingStop('new'); setScheduleTerminalId(''); setScheduleArrival(''); setScheduleDeparture('') }
  const openEditStopSchedule = (s: Stop) => { setSchedulingStop(s); setScheduleTerminalId(s.counter_id ?? ''); setScheduleArrival(s.arrival_time?.slice(0, 5) ?? ''); setScheduleDeparture(s.departure_time?.slice(0, 5) ?? '') }

  const saveSchedule = async () => {
    if (schedulingStop === 'new') {
      const terminal = terminals.find((x) => x.id === scheduleTerminalId)
      if (!terminal) { toast.error(t('mv.pickTerminalError')); return }
      setSavingSchedule(true)
      const { error } = await supabase.rpc('create_route_stop', {
        p_route_id: routeId, p_label: terminal.name ? `${terminal.city} · ${terminal.name}` : terminal.city, p_label_ur: null,
        p_lat: terminal.lat, p_lng: terminal.lng, p_village_id: null, p_stop_order: stops.length + 1,
        p_counter_id: terminal.id, p_arrival_time: scheduleArrival || null, p_departure_time: scheduleDeparture || null,
      })
      setSavingSchedule(false)
      if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
      toast.success(t('mv.stopAddedToast'))
      setSchedulingStop(null)
      if (isTerminalZone) await supabase.rpc('recompute_route_fare_zones', { p_route_id: routeId })
      load(); onFareChanged?.()
    } else if (schedulingStop) {
      setSavingSchedule(true)
      const { error } = await supabase.rpc('update_route_stop_schedule', {
        p_stop_id: schedulingStop.id, p_counter_id: scheduleTerminalId || null, p_arrival_time: scheduleArrival || null, p_departure_time: scheduleDeparture || null,
      })
      setSavingSchedule(false)
      if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
      toast.success(t('action.saved', 'Saved'))
      setSchedulingStop(null)
      if (isTerminalZone) await supabase.rpc('recompute_route_fare_zones', { p_route_id: routeId })
      load(); onFareChanged?.()
    }
  }

  const stopLabel = (id: string) => { const s = stops.find((x) => x.id === id); return s ? (isUrdu && s.label_ur ? s.label_ur : s.label) : '?' }
  const etaFor = (p: { lat: number; lng: number }) => routePath ? estimateArrivalTime(routePath, durationMin ?? null, departureTime ?? null, p) : null
  const returnEtaFor = (p: { lat: number; lng: number }) => routePath ? estimateReturnArrivalTime(routePath, durationMin ?? null, returnDepartureTime ?? null, p) : null
  // 2.3, Dec 24 review: "next day" is a date-like fact and stays
  // English even in Urdu, same rule as RouteDetailPanel's fmtEta.
  const fmtEta = (eta: EtaEstimate) => eta.hhmm + (eta.dayOffset > 0 ? ` (+${eta.dayOffset}d)` : '')

  if (schedulingStop) {
    return (
      <MobilityBottomSheet title={schedulingStop === 'new' ? t('mv.addTerminalStopBtn') : t('mv.editStopScheduleHeading')} onClose={() => setSchedulingStop(null)}>
        <div className="flex flex-col gap-2.5">
          <label className="block font-sans text-[11.5px] font-bold text-[#64748b]">{t('mv.terminalLabel')}</label>
          <select value={scheduleTerminalId} onChange={(e) => setScheduleTerminalId(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
            <option value="">{schedulingStop === 'new' ? t('mv.selectTerminalPlaceholder') : t('mv.noTerminalLinkOption')}</option>
            {terminals.map((term) => <option key={term.id} value={term.id}>{term.city}{term.name ? ` · ${term.name}` : ''}</option>)}
          </select>
          <div className="flex gap-2">
            <div className="flex-1">
              <label className="block font-sans text-[11px] font-bold text-[#64748b] mb-1">{t('mv.stopArrivesLabel')}</label>
              <input type="time" value={scheduleArrival} onChange={(e) => setScheduleArrival(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </div>
            <div className="flex-1">
              <label className="block font-sans text-[11px] font-bold text-[#64748b] mb-1">{t('mv.stopDepartsLabel')}</label>
              <input type="time" value={scheduleDeparture} onChange={(e) => setScheduleDeparture(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </div>
          </div>
          <button onClick={saveSchedule} disabled={savingSchedule} className="w-full px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
            {savingSchedule ? t('action.loading') : t('action.save')}
          </button>
        </div>
      </MobilityBottomSheet>
    )
  }

  if (isTerminalZone) {
    return (
      <MobilityBottomSheet title={t('mv.manageTerminalStopsHeading')} onClose={onClose}>
        {loading ? (
          <div className="text-center py-8"><LoadingDots /></div>
        ) : (
          <div className="flex flex-col gap-2.5">
            <p className="font-sans text-[11.5px] text-[#64748b]">{t('mv.manageTerminalStopsHint')}</p>

            {stops.length > 0 && (
              <LeafletMap
                pins={stops.map((s) => ({ lat: s.lat, lng: s.lng, label: isUrdu && s.label_ur ? s.label_ur : s.label, color: '#166534', emoji: '📍' }))}
                height={150} className="rounded-xl"
              />
            )}

            <div className="flex items-center justify-between rounded-lg bg-[#F9F9F6] border border-[#e5e2d0] px-2.5 py-2">
              <span className="font-sans text-[11.5px] font-bold text-[#64748b]">{t('mv.autoDistanceLabel')}</span>
              <span className="font-sans text-[13px] font-bold text-[#1e293b]">
                {totalDistanceKm != null ? <bdi dir="ltr" className="ltr-num">{fmt(totalDistanceKm)} km</bdi> : t('mv.autoDistanceUnknown')}
              </span>
            </div>

            {stops.length > 0 && (
              <div className="flex flex-col gap-1.5">
                {stops.map((s, i) => {
                  const terminal = terminals.find((x) => x.id === s.counter_id)
                  return (
                    <div key={s.id} className="flex items-center gap-2 rounded-lg bg-[#f0fdf4] px-2.5 py-1.5">
                      <span className="shrink-0 w-5 h-5 rounded-full bg-[#166534] text-white text-[10px] font-bold flex items-center justify-center">{i + 1}</span>
                      <div className="flex-1 min-w-0">
                        <span className="block font-sans text-[12px] font-semibold text-[#166534] truncate">{isUrdu && s.label_ur ? s.label_ur : s.label}</span>
                        {(terminal || s.arrival_time || s.departure_time) && (
                          <span className="block font-sans text-[9.5px] text-[#64748b] truncate ltr-num">
                            {terminal ? `${terminal.city}${terminal.name ? ` · ${terminal.name}` : ''} · ` : ''}
                            {s.arrival_time ? `${t('mv.stopArrivesLabel')} ${s.arrival_time.slice(0, 5)}` : ''}
                            {s.arrival_time && s.departure_time ? ' · ' : ''}
                            {s.departure_time ? `${t('mv.stopDepartsLabel')} ${s.departure_time.slice(0, 5)}` : ''}
                          </span>
                        )}
                      </div>
                      <button type="button" onClick={() => openEditStopSchedule(s)} className="shrink-0 p-1 text-[#64748b] cursor-pointer"><Clock size={13} /></button>
                      <button type="button" onClick={() => removeStop(s)} disabled={removingId === s.id} className="shrink-0 p-1 text-[#b91c1c] cursor-pointer disabled:opacity-50"><X size={14} /></button>
                    </div>
                  )
                })}
              </div>
            )}

            <button onClick={openNewTerminalStop} className="flex items-center justify-center gap-1.5 w-full border border-[#166534] rounded-xl py-2.5 font-sans text-[12.5px] font-semibold text-[#166534] cursor-pointer">
              <Building2 size={14} /> {t('mv.addTerminalStopBtn')}
            </button>

            <div className="mt-1 pt-2.5 border-t border-[#e5e2d0] flex flex-col gap-2">
              <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-[#64748b]">{t('mv.zoneFareConfigHeading')}</p>
              <p className="font-sans text-[10.5px] text-[#64748b] -mt-1">{t('mv.zoneFareConfigHint')}</p>

              <div className="flex items-center justify-between rounded-lg border border-[#e5e2d0] px-2.5 py-2">
                <div>
                  <p className="font-sans text-[10.5px] text-[#64748b]">{t('mv.baseFareLabel')}</p>
                  {editingBaseFare ? (
                    <div className="flex flex-col gap-1 mt-1">
                      <div className="flex items-center gap-1.5">
                        <input type="number" value={baseFareInput} onChange={(e) => setBaseFareInput(e.target.value)} className="w-24 px-2 py-1 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
                        <button onClick={saveBaseFare} disabled={savingBaseFare} className="px-2.5 py-1 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold cursor-pointer disabled:opacity-50">{t('action.save')}</button>
                      </div>
                      {/* Real bug found live, 2026-11-25: the route-creation
                          form's own field right above this one (same
                          mv.baseFareLabel text) asks for the WHOLE
                          vehicle's fare and divides it by seat count — this
                          field, despite the identical label, saves whatever
                          is typed here directly as the per-seat fare with
                          no division. A fleet owner editing a fare here
                          could easily re-type the whole-vehicle figure out
                          of habit, the exact mistake this is meant to
                          prevent. */}
                      {vehicleSeats != null && (
                        <p className="font-sans text-[10px] text-[#94a3b8]">{t('mv.editBaseFareIsPerSeatHint').replace('{n}', String(vehicleSeats))}</p>
                      )}
                    </div>
                  ) : (
                    <p className="font-sans text-[14px] font-bold text-[#1e293b] ltr-num">₨{fmt(farePerSeatPkr ?? 0)}</p>
                  )}
                </div>
                {!editingBaseFare && (
                  <button onClick={() => { setBaseFareInput(String(farePerSeatPkr ?? '')); setEditingBaseFare(true) }} className="shrink-0 p-1.5 text-[#64748b] cursor-pointer"><Pencil size={14} /></button>
                )}
              </div>

              {zonesLoading ? (
                <p className="font-sans text-[11.5px] text-[#94a3b8]">{t('action.loading')}</p>
              ) : fareZones.length === 0 ? (
                <p className="font-sans text-[11.5px] text-[#94a3b8]">{t('mv.noFareZonesYet')}</p>
              ) : (
                <div className="flex flex-col gap-1">
                  {fareZones.map((z) => (
                    <div key={`${z.from_city}-${z.to_city}`} className="flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-lg bg-[#F9F9F6]">
                      <span className="font-sans text-[11.5px] font-semibold text-[#1e293b] truncate"><RouteLabel from={z.from_city} to={z.to_city} /></span>
                      {overridePair?.from === z.from_city && overridePair?.to === z.to_city ? (
                        <div className="flex items-center gap-1 shrink-0">
                          <input type="number" value={overrideInput} onChange={(e) => setOverrideInput(e.target.value)} className="w-20 px-1.5 py-0.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                          <button onClick={saveOverride} disabled={savingOverride} className="px-2 py-0.5 rounded-lg bg-[#166534] text-white font-sans text-[10.5px] font-bold cursor-pointer disabled:opacity-50">{t('action.save')}</button>
                        </div>
                      ) : (
                        <div className="flex items-center gap-1.5 shrink-0">
                          <span className="font-sans text-[11.5px] font-bold text-[#1e293b] ltr-num">₨{fmt(z.fare_pkr)}</span>
                          <span className={`font-sans text-[9px] font-bold uppercase px-1.5 py-0.5 rounded-full ${z.is_auto_calculated ? 'bg-[#F0FDF4] text-[#166534]' : 'bg-amber-50 text-amber-700'}`}>
                            {z.is_auto_calculated ? t('mv.zoneAutoTag') : t('mv.zoneManualTag')}
                          </span>
                          <button onClick={() => (z.is_auto_calculated ? openOverride(z) : resetOverride(z))} className="font-sans text-[10px] font-bold text-[#166534] cursor-pointer underline">
                            {z.is_auto_calculated ? t('mv.zoneOverrideBtn') : t('mv.zoneResetBtn')}
                          </button>
                        </div>
                      )}
                    </div>
                  ))}
                </div>
              )}
            </div>
          </div>
        )}
      </MobilityBottomSheet>
    )
  }

  return (
    <MobilityBottomSheet title={t('mv.manageStopsHeading')} onClose={onClose}>
      {loading ? (
        <div className="text-center py-8"><LoadingDots /></div>
      ) : showPicker ? (
        <LocationPickerSheet title={t('mv.addStopManuallyBtn')} inline onClose={() => setShowPicker(false)} onConfirm={addManualStop} />
      ) : (
        <div className="flex flex-col gap-2.5">
          <p className="font-sans text-[11.5px] text-[#64748b]">{t('mv.manageStopsHint')}</p>

          {(stops.length > 0 || (routePath && routePath.length > 0)) && (
            <LeafletMap
              pins={stops.map((s) => ({ lat: s.lat, lng: s.lng, label: isUrdu && s.label_ur ? s.label_ur : s.label, color: '#166534', emoji: '📍' }))}
              route={routePath ?? undefined}
              height={150} className="rounded-xl"
            />
          )}

          {stops.length > 0 && (
            <div className="flex flex-col gap-1.5">
              {stops.map((s, i) => {
                const eta = etaFor(s)
                const returnEta = returnEtaFor(s)
                const terminal = terminals.find((x) => x.id === s.counter_id)
                return (
                  <div key={s.id} className="flex items-center gap-2 rounded-lg bg-[#f0fdf4] px-2.5 py-1.5">
                    <span className="shrink-0 w-5 h-5 rounded-full bg-[#166534] text-white text-[10px] font-bold flex items-center justify-center">{i + 1}</span>
                    <div className="flex-1 min-w-0">
                      <span className="block font-sans text-[12px] font-semibold text-[#166534] truncate">{isUrdu && s.label_ur ? s.label_ur : s.label}</span>
                      {(terminal || s.arrival_time || s.departure_time) && (
                        <span className="block font-sans text-[9.5px] text-[#64748b] truncate ltr-num">
                          {terminal ? `${terminal.city}${terminal.name ? ` · ${terminal.name}` : ''} · ` : ''}
                          {s.arrival_time ? `${t('mv.stopArrivesLabel')} ${s.arrival_time.slice(0, 5)}` : ''}
                          {s.arrival_time && s.departure_time ? ' · ' : ''}
                          {s.departure_time ? `${t('mv.stopDepartsLabel')} ${s.departure_time.slice(0, 5)}` : ''}
                        </span>
                      )}
                    </div>
                    <button type="button" onClick={() => openEditStopSchedule(s)} className="shrink-0 p-1 text-[#64748b] cursor-pointer"><Clock size={13} /></button>
                    <span className="shrink-0 flex flex-col items-end font-sans text-[10px] font-bold text-[#64748b] ltr-num">
                      {eta && <span>🕒 {fmtEta(eta)}</span>}
                      {returnEta && <span>↩️ {fmtEta(returnEta)}</span>}
                    </span>
                  </div>
                )
              })}
            </div>
          )}

          <div>
            <p className="font-sans text-[11px] font-bold uppercase tracking-[0.05em] text-[#64748b] mb-1.5">{t('mv.suggestedStopsLabel')}</p>
            {suggestionsLoading ? (
              <p className="font-sans text-[11.5px] text-[#94a3b8]">{t('action.loading')}</p>
            ) : suggestions.length === 0 ? (
              <p className="font-sans text-[11.5px] text-[#94a3b8]">{t('mv.noSuggestedStops')}</p>
            ) : (
              <div className="flex flex-col gap-1.5">
                {suggestions.map((s) => {
                  const eta = etaFor(s)
                  return (
                    <button key={s.key} onClick={() => addSuggestion(s)} disabled={adding}
                      className="flex items-center gap-2 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#166534] cursor-pointer disabled:opacity-50 text-start">
                      <Plus size={12} className="shrink-0" />
                      <span className="flex-1 min-w-0 truncate">{s.label}</span>
                      {eta && <span className="shrink-0 text-[#64748b]">{t('mp.approxTimePrefix')} <bdi dir="ltr" className="ltr-num">{fmtEta(eta)}</bdi></span>}
                    </button>
                  )
                })}
              </div>
            )}
          </div>

          {terminals.length > 0 && (
            <button onClick={openNewTerminalStop} className="flex items-center justify-center gap-1.5 w-full border border-[#166534] rounded-xl py-2.5 font-sans text-[12.5px] font-semibold text-[#166534] cursor-pointer">
              <Building2 size={14} /> {t('mv.addTerminalStopBtn')}
            </button>
          )}
          <button onClick={() => setShowPicker(true)} className="flex items-center justify-center gap-1.5 w-full border border-[#e5e2d0] rounded-xl py-2.5 font-sans text-[12.5px] font-semibold text-[#166534] cursor-pointer">
            <MapPin size={14} /> {t('mv.addStopManuallyBtn')}
          </button>

          <div className="mt-1 pt-2.5 border-t border-[#e5e2d0] flex flex-col gap-2">
            <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-[#64748b]">{t('mv.farePolicyHeading')}</p>
            <p className="font-sans text-[10.5px] text-[#64748b] -mt-1">{t('mv.farePolicyHint')}</p>

            <div className="flex gap-1.5">
              <div className="flex-1">
                <label className="block font-sans text-[10px] font-bold text-[#64748b] mb-1">{t('mv.perKmMinLabel')}</label>
                <input type="number" value={perKmMin} onChange={(e) => setPerKmMin(e.target.value)} className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
              </div>
              <div className="flex-1">
                <label className="block font-sans text-[10px] font-bold text-[#64748b] mb-1">{t('mv.perKmMaxLabel')}</label>
                <input type="number" value={perKmMax} onChange={(e) => setPerKmMax(e.target.value)} className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
              </div>
              <div className="flex-1">
                <label className="block font-sans text-[10px] font-bold text-[#64748b] mb-1">{t('mv.roundTripDiscountLabel')}</label>
                <input type="number" value={roundTripDiscount} onChange={(e) => setRoundTripDiscount(e.target.value)} className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px] ltr-num" />
              </div>
            </div>
            {fareSanityWarning && (
              <p className="font-sans text-[11px] font-semibold text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-2.5 py-2">{fareSanityWarning}</p>
            )}
            <button onClick={savePolicy} disabled={savingPolicy} className="self-start px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
              {savingPolicy ? t('action.loading') : t('mv.savePolicyBtn')}
            </button>

            <div className="mt-1 flex flex-col gap-1.5">
              <p className="font-sans text-[10.5px] font-bold text-[#1e293b]">{t('mv.stopFaresHeading')}</p>
              <p className="font-sans text-[10px] text-[#64748b] -mt-1">{t('mv.stopFaresHint')}</p>
              {stops.length < 2 ? (
                <p className="font-sans text-[11.5px] text-[#94a3b8]">{t('mv.needTwoStopsHint')}</p>
              ) : (
                <>
                  {stopFaresLoading ? (
                    <p className="font-sans text-[11.5px] text-[#94a3b8]">{t('action.loading')}</p>
                  ) : stopFares.length === 0 ? (
                    <p className="font-sans text-[11.5px] text-[#94a3b8]">{t('mv.noStopFaresYet')}</p>
                  ) : (
                    <div className="flex flex-col gap-1">
                      {stopFares.map((sf) => {
                        const isEditing = editingPairFare?.from === sf.from_stop_id && editingPairFare?.to === sf.to_stop_id
                        return (
                          <div key={`${sf.from_stop_id}-${sf.to_stop_id}`} className="flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-lg bg-[#F9F9F6]">
                            <span className="font-sans text-[11.5px] font-semibold text-[#1e293b] truncate"><RouteLabel from={stopLabel(sf.from_stop_id)} to={stopLabel(sf.to_stop_id)} /></span>
                            {isEditing ? (
                              <div className="flex items-center gap-1 shrink-0">
                                <input type="number" value={editPairFareInput} onChange={(e) => setEditPairFareInput(e.target.value)} className="w-20 px-1.5 py-0.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                                <button onClick={() => saveStopFare(sf.from_stop_id, sf.to_stop_id, editPairFareInput, () => setEditingPairFare(null))} disabled={savingPairFare} className="px-2 py-0.5 rounded-lg bg-[#166534] text-white font-sans text-[10.5px] font-bold cursor-pointer disabled:opacity-50">{t('action.save')}</button>
                              </div>
                            ) : (
                              <div className="flex items-center gap-1.5 shrink-0">
                                <span className="font-sans text-[11.5px] font-bold text-[#1e293b] ltr-num">₨{fmt(sf.fare_pkr)}</span>
                                <button onClick={() => { setEditingPairFare({ from: sf.from_stop_id, to: sf.to_stop_id }); setEditPairFareInput(String(sf.fare_pkr)) }} className="shrink-0 p-1 text-[#64748b] cursor-pointer"><Pencil size={12} /></button>
                              </div>
                            )}
                          </div>
                        )
                      })}
                    </div>
                  )}
                  <div className="flex items-end gap-1.5">
                    <div className="flex-1 min-w-0">
                      <label className="block font-sans text-[9.5px] font-bold text-[#64748b] mb-0.5">{t('mv.fromStopLabel')}</label>
                      <select value={newPairFrom} onChange={(e) => setNewPairFrom(e.target.value)} className="w-full px-1.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px]">
                        <option value="">{t('mv.selectStopPlaceholder')}</option>
                        {stops.map((s) => <option key={s.id} value={s.id}>{isUrdu && s.label_ur ? s.label_ur : s.label}</option>)}
                      </select>
                    </div>
                    <div className="flex-1 min-w-0">
                      <label className="block font-sans text-[9.5px] font-bold text-[#64748b] mb-0.5">{t('mv.toStopLabel')}</label>
                      <select value={newPairTo} onChange={(e) => setNewPairTo(e.target.value)} className="w-full px-1.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px]">
                        <option value="">{t('mv.selectStopPlaceholder')}</option>
                        {stops.map((s) => <option key={s.id} value={s.id}>{isUrdu && s.label_ur ? s.label_ur : s.label}</option>)}
                      </select>
                    </div>
                    <input type="number" value={newPairFareInput} onChange={(e) => setNewPairFareInput(e.target.value)} placeholder="₨" className="w-16 px-1.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                    <button
                      onClick={() => saveStopFare(newPairFrom, newPairTo, newPairFareInput, () => { setNewPairFrom(''); setNewPairTo(''); setNewPairFareInput('') })}
                      disabled={savingPairFare || !newPairFrom || !newPairTo || newPairFrom === newPairTo || !newPairFareInput}
                      className="shrink-0 px-2.5 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold cursor-pointer disabled:opacity-50">
                      {t('mv.addStopFareBtn')}
                    </button>
                  </div>
                </>
              )}
            </div>

            <div className="mt-1 flex flex-col gap-1.5">
              <p className="font-sans text-[10.5px] font-bold text-[#1e293b]">{t('mv.refundScheduleHeading')}</p>
              <p className="font-sans text-[10px] text-[#64748b] -mt-1">{t('mv.refundScheduleHint')}</p>
              {refundTiersLoading ? (
                <p className="font-sans text-[11.5px] text-[#94a3b8]">{t('action.loading')}</p>
              ) : refundTiers.length === 0 ? (
                <p className="font-sans text-[11.5px] text-[#94a3b8]">{t('mv.noRefundTiersYet')}</p>
              ) : (
                <div className="flex flex-col gap-1">
                  {refundTiers.map((tier) => (
                    <div key={tier.min_hours_before_departure} className="flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-lg bg-[#F9F9F6]">
                      <span className="font-sans text-[11.5px] font-semibold text-[#1e293b]"><bdi dir="ltr" className="ltr-num">{tier.min_hours_before_departure}+</bdi> {t('mv.hoursBeforeLabel')}</span>
                      <div className="flex items-center gap-1.5 shrink-0">
                        <span className="font-sans text-[11.5px] font-bold text-[#1e293b] ltr-num">{tier.refund_pct}%</span>
                        <button onClick={() => removeRefundTierRow(tier.min_hours_before_departure)} className="shrink-0 p-1 text-[#b91c1c] cursor-pointer"><X size={12} /></button>
                      </div>
                    </div>
                  ))}
                </div>
              )}
              <div className="flex items-end gap-1.5">
                <div className="flex-1">
                  <label className="block font-sans text-[9.5px] font-bold text-[#64748b] mb-0.5">{t('mv.hoursBeforeLabel')}</label>
                  <input type="number" value={newTierHours} onChange={(e) => setNewTierHours(e.target.value)} className="w-full px-1.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                </div>
                <div className="flex-1">
                  <label className="block font-sans text-[9.5px] font-bold text-[#64748b] mb-0.5">{t('mv.refundPctLabel')}</label>
                  <input type="number" value={newTierPct} onChange={(e) => setNewTierPct(e.target.value)} className="w-full px-1.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                </div>
                <button onClick={addRefundTierRow} className="shrink-0 px-2.5 py-1.5 rounded-lg border border-[#166534] text-[#166534] font-sans text-[11px] font-bold cursor-pointer">{t('mv.addTierBtn')}</button>
              </div>
              <button onClick={saveRefundTiers} disabled={savingTiers} className="self-start px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                {savingTiers ? t('action.loading') : t('mv.saveScheduleBtn')}
              </button>
            </div>
          </div>
        </div>
      )}
    </MobilityBottomSheet>
  )
}
