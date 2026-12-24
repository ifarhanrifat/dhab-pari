// Real road routing — OSRM's free public demo server (router.project-
// osrm.org, no API key, same no-billing OSM ecosystem as the map tiles
// and Photon geocoding). Confirmed working live, 2026-10-20.
//
// Real gap this fixes: every distance this app ever showed a driver or
// fed into the backend fare ceiling was a straight-line haversine guess
// (times a flat 1.3 fudge factor for road sinuosity) — there was no
// actual route anywhere, which is what "not finding the route, not
// calculating the exact kms" meant. This calls OSRM for the real
// driven-road distance and the real road geometry to draw on the map,
// falling back to the old haversine*1.3 guess only if OSRM itself is
// unreachable — never a hard failure of the booking flow over a map API.

interface LatLng { lat: number; lng: number }

export interface RoadRoute { distanceKm: number; durationMin: number; path: LatLng[]; isRealRoute: boolean }

export function haversineKm(a: LatLng, b: LatLng): number {
  const R = 6371, rad = (x: number) => (x * Math.PI) / 180
  const dLat = rad(b.lat - a.lat), dLng = rad(b.lng - a.lng)
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(dLng / 2) ** 2
  return 2 * R * Math.asin(Math.sqrt(h))
}

export async function fetchRoadRoute(a: LatLng, b: LatLng): Promise<RoadRoute> {
  try {
    const res = await fetch(`https://router.project-osrm.org/route/v1/driving/${a.lng},${a.lat};${b.lng},${b.lat}?overview=full&geometries=geojson`)
    if (res.ok) {
      const data = (await res.json()) as { routes?: Array<{ distance: number; duration: number; geometry: { coordinates: [number, number][] } }> }
      const route = data.routes?.[0]
      if (route) {
        return {
          distanceKm: route.distance / 1000,
          durationMin: route.duration / 60,
          path: route.geometry.coordinates.map(([lng, lat]) => ({ lat, lng })),
          isRealRoute: true,
        }
      }
    }
  } catch {
    // OSRM unreachable — fall through to the straight-line estimate below.
  }
  const distanceKm = haversineKm(a, b) * 1.3
  return { distanceKm, durationMin: (distanceKm / 40) * 60, path: [a, b], isRealRoute: false }
}

export interface RoadRouteAlternative { distanceKm: number; durationMin: number; path: LatLng[] }

// Real roads to a city aren't all the one obvious line a flat map
// shows — OSRM can return several genuinely distinct driven paths
// between the same two points (confirmed live: a real Chakwal-area
// pair returned an 84km/85min option and a separate 104km/95min one).
// Used by the driver's Routes form so he picks the road he actually
// drives, instead of the system guessing one.
export async function fetchRoadRouteAlternatives(a: LatLng, b: LatLng): Promise<RoadRouteAlternative[]> {
  try {
    const res = await fetch(`https://router.project-osrm.org/route/v1/driving/${a.lng},${a.lat};${b.lng},${b.lat}?alternatives=true&overview=full&geometries=geojson`)
    if (res.ok) {
      const data = (await res.json()) as { routes?: Array<{ distance: number; duration: number; geometry: { coordinates: [number, number][] } }> }
      const routes = data.routes ?? []
      if (routes.length > 0) {
        return routes.map((r) => ({
          distanceKm: r.distance / 1000,
          durationMin: r.duration / 60,
          path: r.geometry.coordinates.map(([lng, lat]) => ({ lat, lng })),
        }))
      }
    }
  } catch {
    // OSRM unreachable — fall through to the straight-line fallback below.
  }
  return [{ distanceKm: haversineKm(a, b) * 1.3, durationMin: (haversineKm(a, b) * 1.3 / 40) * 60, path: [a, b] }]
}

export interface MultiWaypointRoute { distanceKm: number; durationMin: number; path: LatLng[] }

// Real ask, 2026-10-20: a driver who already knows exactly which
// villages his van passes through should be able to search each one by
// name (search already resolves a real coordinate — confirmed working)
// and have the route actually routed through all of them in order,
// instead of letting OSRM pick whatever "shortest path" it wants
// between just the two endpoints, which may not match the real road
// the van takes at all. OSRM's own multi-coordinate routing already
// does exactly this — and snaps every point to the nearest real road
// itself, so a village search landing in the middle of a village never
// forces the route to literally drive through its interior; nothing
// extra needs to be built for that part.
export async function fetchMultiWaypointRoute(points: LatLng[]): Promise<MultiWaypointRoute | null> {
  if (points.length < 2) return null
  try {
    const coords = points.map((p) => `${p.lng},${p.lat}`).join(';')
    const res = await fetch(`https://router.project-osrm.org/route/v1/driving/${coords}?overview=full&geometries=geojson`)
    if (res.ok) {
      const data = (await res.json()) as { routes?: Array<{ distance: number; duration: number; geometry: { coordinates: [number, number][] } }> }
      const route = data.routes?.[0]
      if (route) {
        return {
          distanceKm: route.distance / 1000,
          durationMin: route.duration / 60,
          path: route.geometry.coordinates.map(([lng, lat]) => ({ lat, lng })),
        }
      }
    }
  } catch {
    // OSRM unreachable — the caller falls back to treating this as a failed fetch.
  }
  return null
}

export interface EtaEstimate { hhmm: string; dayOffset: number }

// Shared by the rider's stop board, the driver's own stop editor, and
// the "find a ride near a stop" discovery list — approximate only,
// interpolated proportionally along a chosen road path by each point's
// fractional distance along it, using the path's own real OSRM
// duration. Always an estimate off a static schedule, never a live
// position — labeled "approx." everywhere it's shown for that reason.
//
// Dec 24 review, 2.3: real case — a stop far enough along a long
// outstation route (e.g. Peshawar → Karachi) landed on a totalMin that
// wrapped past 24h, and the old `% 24` here silently dropped which day
// that was, so the stop showed a same-looking clock time as departure
// instead of the truth: it arrives the next day (or later). dayOffset
// lets every caller show that.
export function estimateArrivalTime(path: LatLng[], durationMin: number | null, departureTime: string | null, point: LatLng): EtaEstimate | null {
  if (path.length < 2 || !durationMin || !departureTime) return null
  const cum: number[] = [0]
  for (let i = 1; i < path.length; i++) cum.push(cum[i - 1] + haversineKm(path[i - 1], path[i]))
  const total = cum[cum.length - 1] || 1
  let bestIdx = 0, bestDist = Infinity
  path.forEach((p, i) => { const d = haversineKm(p, point); if (d < bestDist) { bestDist = d; bestIdx = i } })
  const [h, m] = departureTime.split(':').map(Number)
  const totalMin = h * 60 + m + (cum[bestIdx] / total) * durationMin
  const dayOffset = Math.floor(totalMin / 1440)
  const hh = Math.floor(totalMin / 60) % 24, mm = Math.round(totalMin % 60)
  return { hhmm: `${String(hh).padStart(2, '0')}:${String(mm).padStart(2, '0')}`, dayOffset }
}

// Same proportional estimate, run from the destination end instead —
// a fixed daily route (school/teacher van) genuinely runs both ways
// each day it operates, so every stop has its own return time too, not
// just an outbound one.
export function estimateReturnArrivalTime(path: LatLng[], durationMin: number | null, returnDepartureTime: string | null, point: LatLng): EtaEstimate | null {
  if (path.length < 2 || !durationMin || !returnDepartureTime) return null
  const cum: number[] = [0]
  for (let i = 1; i < path.length; i++) cum.push(cum[i - 1] + haversineKm(path[i - 1], path[i]))
  const total = cum[cum.length - 1] || 1
  let bestIdx = 0, bestDist = Infinity
  path.forEach((p, i) => { const d = haversineKm(p, point); if (d < bestDist) { bestDist = d; bestIdx = i } })
  const fractionFromDestination = 1 - cum[bestIdx] / total
  const [h, m] = returnDepartureTime.split(':').map(Number)
  const totalMin = h * 60 + m + fractionFromDestination * durationMin
  const dayOffset = Math.floor(totalMin / 1440)
  const hh = Math.floor(totalMin / 60) % 24, mm = Math.round(totalMin % 60)
  return { hhmm: `${String(hh).padStart(2, '0')}:${String(mm).padStart(2, '0')}`, dayOffset }
}

// Live, moving ETA per stop — not the static schedule guess above.
// Projects forward from the driver's own most recent ping using the
// chosen road path's real OSRM pace (duration/distance), measuring
// how far along that same path the driver has actually gotten. A stop
// whose nearest path point sits behind the driver's own nearest point
// has already been passed. On the return leg the driver travels the
// same path in reverse — "the last stop is now its first stop" — so a
// stop counts as ahead when its own path position is BEHIND the
// driver's, not ahead of it. Shared by the permanent Route Group panel
// and the rider's own "track my bus" trip view.
export function computeLiveEtas<T extends { id: string; lat: number; lng: number }>(path: LatLng[], durationMin: number | null, driverPos: LatLng | null, stops: T[], direction: 'outbound' | 'return'): Record<string, { minutesAway: number; passed: boolean } | undefined> {
  const result: Record<string, { minutesAway: number; passed: boolean } | undefined> = {}
  if (path.length < 2 || !durationMin || !driverPos) return result
  const cum: number[] = [0]
  for (let i = 1; i < path.length; i++) cum.push(cum[i - 1] + haversineKm(path[i - 1], path[i]))
  const total = cum[cum.length - 1] || 1
  const minPerKm = durationMin / total
  const nearestIdx = (p: LatLng) => {
    let best = 0, bestDist = Infinity
    path.forEach((pt, i) => { const d = haversineKm(pt, p); if (d < bestDist) { bestDist = d; best = i } })
    return best
  }
  const driverIdx = nearestIdx(driverPos)
  for (const s of stops) {
    const stopIdx = nearestIdx({ lat: s.lat, lng: s.lng })
    const remainingKm = direction === 'return' ? cum[driverIdx] - cum[stopIdx] : cum[stopIdx] - cum[driverIdx]
    result[s.id] = remainingKm < 0 ? { minutesAway: 0, passed: true } : { minutesAway: Math.round(remainingKm * minPerKm), passed: false }
  }
  return result
}
