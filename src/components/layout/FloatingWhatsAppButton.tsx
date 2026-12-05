'use client'

import { usePathname } from 'next/navigation'
import { MessageCircle } from 'lucide-react'
import { useSite } from '@/components/layout/SiteProvider'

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
export function FloatingWhatsAppButton() {
  const pathname = usePathname()
  const site = useSite()
  if (pathname?.startsWith('/admin')) return null
  if (pathname?.startsWith('/portal/my-vehicle') || pathname?.startsWith('/portal/marketplace') || pathname?.startsWith('/portal/drive')) return null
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
