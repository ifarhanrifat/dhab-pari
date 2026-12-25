'use client'

// Dec 24 review, Plan 4, item 4.3 — the owner/fleet-manager side of
// the one shared bus page (see src/components/fleet/BusDetailView.tsx
// and the admin side at /admin/fleet-map/bus/[vehicleId]).

import { useParams } from 'next/navigation'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { BusDetailView } from '@/components/fleet/BusDetailView'

export default function PortalBusDetailPage() {
  const { t } = useLocale()
  const { vehicleId } = useParams<{ vehicleId: string }>()

  return <BusDetailView vehicleId={vehicleId} canEdit backHref="/portal/fleet" backLabel={t('bd.backToFleet')} />
}
