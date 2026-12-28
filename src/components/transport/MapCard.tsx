'use client'

// Design order D1.13 (docs/design-order-dec28.md, section 2.5): a fleet
// map card, fitted to routes + terminals, never a blank country map
// with no data. Wraps the shared src/components/shared/LeafletMap.tsx
// rather than a new Leaflet setup — that file already does the
// Pakistan-wide fallback ([30.3753, 69.3451], zoom 6) the brief asks
// for when there's nothing to fit, the fitBounds-with-padding dance,
// and the resize/invalidateSize handling, all independent of what
// markers are drawn on top.
//
// Known shape limitation, left alone deliberately rather than guessed
// at: LeafletMap's own marker shapes are a teardrop pin (optionally
// carrying custom iconHtml, e.g. a Lucide glyph) or a round "vehicle"
// circle (emoji only, no custom iconHtml) or a plain colored dot
// (color only, no label). None of the three is "a round marker with a
// persistent visible plate label" exactly as section 2.5 describes —
// getting that literally would mean adding a new marker variant to the
// shared component. This card instead draws bus markers as colored
// teardrop pins (green/blue/grey by status) with the plate shown on
// tap (this codebase's existing convention for every other pin label)
// and terminals as teardrop pins carrying the building icon. Flagging
// this rather than touching src/components/shared/LeafletMap.tsx,
// which ~15 other screens depend on, in the same pass as a brand-new
// card nothing has wired up yet.

import dynamic from 'next/dynamic'
import { useLocale } from '@/lib/i18n/LocaleProvider'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

export interface MapCardBus {
  id: string
  plate: string
  lat: number
  lng: number
  status: 'moving' | 'terminal' | 'offline'
  lastSeenLabel?: string
}

export interface MapCardRoute {
  id: string
  points: [number, number][]
}

export interface MapCardTerminal {
  id: string
  name: string
  lat: number
  lng: number
}

interface MapCardProps {
  buses: MapCardBus[]
  routes: MapCardRoute[]
  terminals: MapCardTerminal[]
  height?: number
  className?: string
}

const STATUS_COLOR: Record<MapCardBus['status'], string> = {
  moving: '#16a34a',
  terminal: '#2563eb',
  offline: '#94a3b8',
}

// Lucide's building-2 path, inlined — the brief wants terminals visibly
// distinct from buses on the map itself, not just by popup text.
const BUILDING_SVG = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="white" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><path d="M6 22V4a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v18Z"/><path d="M6 12H4a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2h2"/><path d="M18 9h2a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-2"/><path d="M10 6h4"/><path d="M10 10h4"/><path d="M10 14h4"/><path d="M10 18h4"/></svg>'

export function MapCard({ buses, routes, terminals, height = 260, className = '' }: MapCardProps) {
  const { isUrdu } = useLocale()

  const pins = [
    ...buses.map((b) => ({
      lat: b.lat,
      lng: b.lng,
      color: STATUS_COLOR[b.status],
      label: b.status === 'offline' && b.lastSeenLabel ? `${b.plate} · ${b.lastSeenLabel}` : b.plate,
    })),
    ...terminals.map((t) => ({
      lat: t.lat,
      lng: t.lng,
      color: '#334155',
      iconHtml: BUILDING_SVG,
      label: t.name,
    })),
  ]

  const extraRoutes = routes.map((r) => ({
    path: r.points.map(([lat, lng]) => ({ lat, lng })),
    color: '#166534',
    weight: 4,
  }))

  const legend: { label: string; color: string }[] = [
    { label: isUrdu ? 'رواں' : 'Moving', color: STATUS_COLOR.moving },
    { label: isUrdu ? 'ٹرمینل پر' : 'At terminal', color: STATUS_COLOR.terminal },
    { label: isUrdu ? 'آف لائن' : 'Offline', color: STATUS_COLOR.offline },
  ]

  return (
    <div className={`rounded-xl overflow-hidden border ${className}`} style={{ borderColor: 'var(--color-tr-border)', background: 'var(--color-tr-surface)' }}>
      <LeafletMap pins={pins} extraRoutes={extraRoutes} height={height} zoom={12} />
      <div dir={isUrdu ? 'rtl' : 'ltr'} className="flex items-center gap-3 px-3 py-2 overflow-x-auto" style={{ borderTop: '1px solid var(--color-tr-border)' }}>
        {legend.map((l) => (
          <span key={l.label} className="flex items-center gap-1.5 shrink-0 font-sans text-[11.5px] font-semibold" style={{ color: 'var(--color-tr-text-muted)' }}>
            <span className="w-2.5 h-2.5 rounded-full shrink-0" style={{ background: l.color }} />
            {l.label}
          </span>
        ))}
      </div>
    </div>
  )
}
