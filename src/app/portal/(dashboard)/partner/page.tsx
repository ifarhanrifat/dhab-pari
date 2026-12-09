'use client'

// Real gap, 2026-12-09: "for the registration of new vehicle, fleet,
// machinery fleet, shop we should have a separate navigation bar... from
// where we will put all the instructions for all features and their
// benefits etc and from where now user can join everything marketplace."
// Each of these already had its own real entry point somewhere
// (vehicle: my-vehicle/register, fleet/machinery: fleet's own
// create_my_fleet, shop: newly built, 1032) -- none of them were ever
// surfaced together, or explained, in one place. This is that one place:
// a landing page with real benefit copy per opportunity, each linking to
// its own real, already-working flow.

import Link from 'next/link'
import { Car, Truck, Wrench, Store, ChevronRight } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'

interface Opportunity {
  key: string; icon: typeof Car; href: string; titleKey: string; benefitKeys: string[]
}

const OPPORTUNITIES: Opportunity[] = [
  { key: 'driver', icon: Car, href: '/portal/my-vehicle/register', titleKey: 'partner.driverTitle', benefitKeys: ['partner.driverBenefit1', 'partner.driverBenefit2', 'partner.driverBenefit3'] },
  { key: 'fleet', icon: Truck, href: '/portal/fleet', titleKey: 'partner.fleetTitle', benefitKeys: ['partner.fleetBenefit1', 'partner.fleetBenefit2', 'partner.fleetBenefit3'] },
  { key: 'machinery', icon: Wrench, href: '/portal/fleet', titleKey: 'partner.machineryTitle', benefitKeys: ['partner.machineryBenefit1', 'partner.machineryBenefit2', 'partner.machineryBenefit3'] },
  { key: 'shop', icon: Store, href: '/portal/partner/shop', titleKey: 'partner.shopTitle', benefitKeys: ['partner.shopBenefit1', 'partner.shopBenefit2', 'partner.shopBenefit3'] },
]

export default function BecomeOurPartnerPage() {
  const { t } = useLocale()

  return (
    <div className="flex flex-col gap-4">
      <div>
        <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary">{t('partner.pageTitle')}</h1>
        <p className="text-[12.5px] text-[#64748b] mt-0.5">{t('partner.pageSubtitle')}</p>
      </div>

      <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
        {OPPORTUNITIES.map((o) => {
          const Icon = o.icon
          return (
            <Link key={o.key} href={o.href} className="bg-white border border-[#e5e2d0] rounded-2xl p-4 flex flex-col gap-2.5 hover:border-[#166534] transition-all">
              <div className="flex items-center gap-3">
                <span className="shrink-0 w-12 h-12 rounded-xl bg-[#f0fdf4] flex items-center justify-center"><Icon size={22} className="text-[#166534]" /></span>
                <p className="text-[15px] font-bold text-[#1e293b] flex-1">{t(o.titleKey)}</p>
                <ChevronRight size={18} className="shrink-0 text-[#94a3b8] rtl:rotate-180" />
              </div>
              <ul className="flex flex-col gap-1">
                {o.benefitKeys.map((k) => (
                  <li key={k} className="text-[12.5px] text-[#64748b] flex items-start gap-1.5">
                    <span className="shrink-0 text-[#166534] mt-0.5">✓</span> {t(k)}
                  </li>
                ))}
              </ul>
            </Link>
          )
        })}
      </div>
    </div>
  )
}
