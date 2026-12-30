import { Home, Bus, Ticket, FileWarning } from 'lucide-react'
import type { TransportNavItem } from '@/components/transport/TransportShell'

// D8.1-D8.4 (Dec 28 design order, Part 3 "Admin — Transport"): one
// menu group across 4 pages (Overview/Buses/Bookings/Documents) --
// shared here so all 4 render the same nav instead of each page
// hand-rolling its own list and silently drifting out of sync.
export function transportNavItems(t: (key: string) => string): TransportNavItem[] {
  return [
    { href: '/admin/transport', label: t('ato.navLabel'), icon: Home },
    { href: '/admin/transport/buses', label: t('atb.navLabel'), icon: Bus },
    { href: '/admin/transport/bookings', label: t('atbk.navLabel'), icon: Ticket },
    { href: '/admin/transport/documents', label: t('atd.navLabel'), icon: FileWarning },
  ]
}
