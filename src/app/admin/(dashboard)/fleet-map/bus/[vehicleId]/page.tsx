'use client'

// Dec 24 review, Plan 4, item 4.3 — the admin side of the one shared
// bus page (see src/components/fleet/BusDetailView.tsx and the
// owner/fleet-manager side at /portal/fleet/bus/[vehicleId]). Admin
// is read-only here, same pattern as the payments-payouts approval
// queue (3.8) -- monitors, doesn't act.

import { useParams } from 'next/navigation'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { BusDetailView } from '@/components/fleet/BusDetailView'

export default function AdminBusDetailPage() {
  const { t } = useLocale()
  const { vehicleId } = useParams<{ vehicleId: string }>()

  return <BusDetailView vehicleId={vehicleId} canEdit={false} backHref="/admin/fleet-map" backLabel={t('bd.backToMap')} />
}
