'use client'

// This page's full content now lives in RouteDetailPanel — extracted
// 2026-11-06 so the identical logic renders either standalone here
// (kept alive: dozens of server-side notifications across this app
// deep-link straight to this URL) or inside a popup opened from a
// card tap/the floating button, which is now the primary in-app flow
// (RouteBookingSheet). This file is just the page chrome.

import { useParams, useRouter, useSearchParams } from 'next/navigation'
import { ArrowLeft } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { MobilityBottomNav } from '@/components/mobility/MobilityBottomNav'
import { RouteDetailPanel } from '@/components/mobility/RouteDetailPanel'

export default function RouteDetailPage() {
  const { t, isUrdu } = useLocale()
  const params = useParams<{ routeId: string }>()
  const router = useRouter()
  // L10, Dec 27 fix order: carries over the date a rider actually
  // searched for (see TravelResultsPanel's RouteResultCard link) --
  // this page used to always start RouteDetailPanel's date box empty.
  const searchParams = useSearchParams()
  const initialDate = searchParams.get('date') || undefined

  return (
    // pb-40, not the usual pb-16: this standalone page (unlike the
    // RouteBookingSheet popup most bookings go through, which stacks
    // above everything at z-100) renders at the same level as the
    // portal's global FloatingBookingsHub (z-70, bottom-right, visible
    // whenever the rider already has any pending/active booking) --
    // confirmed live that the hub's pill can sit directly on top of
    // this page's own w-full "Book Seats" button and swallow the tap
    // (Chromium's own hit-testing, not just a visual overlap) whenever
    // that button scrolls into the hub's fixed bottom band. Extra
    // bottom padding keeps the page's own primary action clear of it.
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="shop-ink-theme pb-40">
      {/* B6, Dec 29 fix order: "back arrow points the wrong way in
          RTL" -- dir="rtl" was only set on the outer wrapper div above,
          two levels above this button's own inline-flex, relying on
          CSS direction inheritance cascading down into it correctly.
          RouteLabel.tsx's own proven-correct pattern sets dir directly
          on the flex element doing the reversing -- matching that here
          rather than trusting inheritance through an intermediate
          element removes the ambiguity outright. */}
      <button dir={isUrdu ? 'rtl' : 'ltr'} onClick={() => router.push('/portal/marketplace')} className="inline-flex items-center gap-1.5 text-dp-secondary font-sans text-[13.5px] font-semibold hover:underline cursor-pointer mb-4">
        <ArrowLeft size={14} className={isUrdu ? 'rotate-180' : ''} /> {t('mp.backToMarketplace')}
      </button>
      <RouteDetailPanel routeId={params.routeId} initialDate={initialDate} />
      <MobilityBottomNav />
    </div>
  )
}
