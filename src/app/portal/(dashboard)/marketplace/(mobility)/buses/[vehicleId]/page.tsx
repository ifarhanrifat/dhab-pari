'use client'

import { useParams } from 'next/navigation'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { RiderBusProfileView } from '@/components/fleet/RiderBusProfileView'

export default function RiderBusProfilePage() {
  const { t } = useLocale()
  const { vehicleId } = useParams<{ vehicleId: string }>()

  return <RiderBusProfileView vehicleId={vehicleId} backHref="/portal/marketplace/buses" backLabel={t('bus.backToResults')} />
}
