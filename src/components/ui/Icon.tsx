import {
  BusFront, Bus, Armchair, BedSingle, Building2, MapPin, Ticket, QrCode, ScanLine, Banknote, Landmark, Wallet,
  ShipWheel, Navigation, Phone, MessageCircle, Snowflake, Wifi, PlugZap, Cookie, Utensils, GlassWater, Tv, Bath, Luggage, Venus, MoreVertical,
} from 'lucide-react'
import type { LucideIcon, LucideProps } from 'lucide-react'

// Design order D0.5 (docs/design-order-dec28.md, section 2.4): one
// fixed icon per meaning, so "bus" or "cash" never silently becomes a
// different glyph on a different screen. Lucide outline only, no
// emoji anywhere. ShipWheel stands in for "driver" -- lucide-react
// 1.21.0 (installed) has no literal steering-wheel icon; ShipWheel is
// the closest wheel-shaped match and isn't used for any other meaning
// here.
export type IconMeaning =
  | 'bus' | 'coaster' | 'seat' | 'berth' | 'terminal' | 'stop' | 'ticket' | 'qr' | 'scan' | 'cash' | 'transfer' | 'wallet'
  | 'driver' | 'track' | 'call' | 'whatsapp' | 'ac' | 'wifi' | 'charging' | 'snacks' | 'meal' | 'water' | 'tv' | 'toilet' | 'luggage' | 'ladies' | 'more'

export const ICON_MEANING: Record<IconMeaning, LucideIcon> = {
  bus: BusFront,
  coaster: Bus,
  seat: Armchair,
  berth: BedSingle,
  terminal: Building2,
  stop: MapPin,
  ticket: Ticket,
  qr: QrCode,
  scan: ScanLine,
  cash: Banknote,
  transfer: Landmark,
  wallet: Wallet,
  driver: ShipWheel,
  track: Navigation,
  call: Phone,
  whatsapp: MessageCircle,
  ac: Snowflake,
  wifi: Wifi,
  charging: PlugZap,
  snacks: Cookie,
  meal: Utensils,
  water: GlassWater,
  tv: Tv,
  toilet: Bath,
  luggage: Luggage,
  ladies: Venus,
  more: MoreVertical,
}

// Icons this app must mirror under RTL (direction arrows/chevrons/
// undo) carry a `.flip-rtl` class at the call site per section 2.4 --
// this component only owns the meaning -> glyph lookup, not direction
// mirroring, since most of ICON_MEANING above (bus, clock, QR, brand)
// must never mirror regardless of direction.
export function Icon({ meaning, ...props }: { meaning: IconMeaning } & LucideProps) {
  const Glyph = ICON_MEANING[meaning]
  return <Glyph strokeWidth={1.75} {...props} />
}
