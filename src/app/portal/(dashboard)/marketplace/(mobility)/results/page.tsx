'use client'

// Standalone /results route — a thin wrapper around TravelResultsPanel
// (moved out to src/components/mobility/TravelResultsPanel.tsx, 2026-12-24,
// so this file goes back to having only a default export; see that file's
// own header comment for why) for any existing deep links. travel/page.tsx
// mounts the same panel inline instead of navigating here.

import { Suspense } from 'react'
import { useRouter, useSearchParams } from 'next/navigation'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { TravelResultsPanel } from '@/components/mobility/TravelResultsPanel'

function ResultsPageRoute() {
  const router = useRouter()
  const searchParams = useSearchParams()
  return (
    <TravelResultsPanel
      toId={searchParams.get('to')}
      fromLat={searchParams.get('from_lat')}
      fromLng={searchParams.get('from_lng')}
      fromName={searchParams.get('from_name')}
      onBack={() => router.push('/portal/marketplace/travel')}
    />
  )
}

export default function ResultsPage() {
  return (
    <Suspense fallback={<div className="text-center py-12"><LoadingDots /></div>}>
      <ResultsPageRoute />
    </Suspense>
  )
}
