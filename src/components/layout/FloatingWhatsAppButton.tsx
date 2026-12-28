'use client'

import { usePathname } from 'next/navigation'
import { MessageCircle } from 'lucide-react'
import { useSite } from '@/components/layout/SiteProvider'
import { useFloatingDock } from '@/components/layout/FloatingDockContext'

// Click-to-chat: opens the visitor's own WhatsApp with our number
// pre-filled — no third-party service, no backend, same wa.me pattern used
// everywhere else in this app. Visible on every public/portal page; hidden
// on /admin since staff already work from inside the dashboard, and on the
// vehicle/marketplace screens (2026-11-02 ask) where FloatingBookingsHub
// already owns that same corner — a driver mid-booking doesn't need a
// second floating control competing for the same spot.
//
// Also hidden on /portal/drive (2026-12-05): real visual bug found live,
// comparing before/after screenshots of that page's Home tab — this
// floating circle sat fixed over the scrolling Job Calendar list,
// permanently covering part of whichever row happened to be underneath
// it. It's redundant there now too: that page's own Quick Actions row
// has a "Report Issue" tile that opens this exact same wa.me chat, so
// there's no loss of functionality, just one less floating control
// competing with the page's own content.
//
// Dec 28 design order, D2.1: generalized the growing list above to
// every signed-in dashboard screen, not just the five call-out routes
// that had each been separately reported — every one of those was the
// same complaint (a marketing contact bubble cluttering a work screen
// that already has its own way to reach support), and the dashboard's
// own sidebar/PortalHeader always has one too. Pre-auth portal pages
// (login, signup, password recovery, welcome) are a real exception,
// not an oversight: someone locked out of their account still benefits
// from a visible "message us" option there.
const PORTAL_AUTH_FLOW_PREFIXES = ['/portal/login', '/portal/signup', '/portal/forgot-password', '/portal/forgot-username', '/portal/reset-password', '/portal/welcome']
export function FloatingWhatsAppButton() {
  const pathname = usePathname()
  const site = useSite()
  const { bookingsHubVisible } = useFloatingDock()
  if (pathname?.startsWith('/admin')) return null
  if (pathname?.startsWith('/portal/') && !PORTAL_AUTH_FLOW_PREFIXES.some((p) => pathname.startsWith(p))) return null
  // FloatingBookingsHub only ever mounts inside the /portal/(dashboard)
  // shell, so the line above already excludes every page it could be
  // showing on — this is dead weight on every other route, kept only
  // so a future dashboard exception doesn't silently reopen the old
  // bottom-right overlap this used to guard against.
  if (bookingsHubVisible) return null
  // A tenant that hasn't set a WhatsApp number yet gets no floating button
  // at all, rather than a dead link to nowhere.
  if (!site.whatsappLink) return null

  return (
    <a
      href={site.whatsappLink}
      target="_blank"
      rel="noopener noreferrer"
      aria-label="Chat with us on WhatsApp"
      title="Chat with us on WhatsApp"
      className="fixed z-[70] bottom-20 right-4 md:bottom-6 md:right-6 flex items-center justify-center w-14 h-14 rounded-full bg-[#25D366] text-white shadow-lg hover:bg-[#1ebe5a] hover:scale-105 active:scale-95 transition-all print:hidden"
    >
      <MessageCircle size={28} />
    </a>
  )
}
