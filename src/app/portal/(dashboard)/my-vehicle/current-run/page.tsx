'use client'

// My Current Run — real ask, 2026-12-09: "if a biker picks multiple
// purchase calls, how can we design it so all the saved purchase calls
// get delivered to multiple addresses one by one and marked done one
// by one as they deliver and receive cash one by one?" Confirmed live
// before building this: accept_city_purchase_request already let one
// vehicle hold several same-urgency-tier jobs at once, each with its
// own fully independent buy/deliver/confirm lifecycle -- what was
// missing was a cap (now enforced server-side, migration 1021) and one
// screen showing every active stop together in a sensible order.
//
// This screen is deliberately an overview + sequencing list, not a
// second copy of the purchase/deliver logic -- every action (mark
// purchased, upload bill, mark delivered) still happens on that
// request's own existing detail page, same actions, same RPCs, nothing
// duplicated. Tapping a stop just takes the driver there, in the order
// they should actually be done (soonest deadline first).

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { ArrowLeft, Clock, MapPin, ShoppingBag, Paperclip, ChevronRight } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface Stop {
  id: string; item: string; status: string; urgency: string
  total_fare_pkr: number | null; goods_budget_pkr: number; actual_goods_cost_pkr: number | null
  delivery_label: string | null; deliver_by: string | null
  city_name: string; city_name_ur: string | null; has_bill_attachment: boolean
}

function fmt(n: number) { return Number(n || 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

const STATUS_BADGE: Record<string, { labelKey: string; color: string; bg: string }> = {
  approved: { labelKey: 'cpx.runStatusShopping', color: '#1d4ed8', bg: '#eff6ff' },
  purchased: { labelKey: 'cpx.runStatusReadyToDeliver', color: '#166534', bg: '#f0fdf4' },
}

export default function CurrentRunPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const [stops, setStops] = useState<Stop[] | null>(null)

  useEffect(() => {
    if (!user) return
    const supabase = createClient()
    const load = () => supabase.rpc('my_current_delivery_run').then(({ data }) => setStops((data ?? []) as Stop[]))
    load()
    const iv = setInterval(load, 15000)
    return () => clearInterval(iv)
  }, [user])

  if (userLoading || stops === null) return <div className="text-center py-12"><LoadingDots /></div>

  return (
    <div className="flex flex-col gap-3">
      <Link href="/portal/my-vehicle/jobs" className="inline-flex items-center gap-1.5 text-[13px] font-semibold text-[#64748b] cursor-pointer w-fit">
        <ArrowLeft size={14} className={isUrdu ? 'rotate-180' : ''} /> {t('mb.navJobs')}
      </Link>
      <div>
        <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary flex items-center gap-2"><ShoppingBag size={19} /> {t('cpx.myCurrentRunTitle')}</h1>
        <p className="text-[12.5px] text-[#64748b] mt-0.5">{t('cpx.myCurrentRunSubtitle').replace('{n}', String(stops.length))}</p>
      </div>

      {stops.length === 0 ? (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-8 text-center text-[#64748b] text-[13.5px]">{t('cpx.noActiveStops')}</div>
      ) : (
        <div className="flex flex-col gap-2.5">
          {stops.map((s, i) => {
            const badge = STATUS_BADGE[s.status]
            return (
              <Link key={s.id} href={`/portal/marketplace/city-purchase/${s.id}`} className="bg-white border border-[#e5e2d0] rounded-2xl p-3.5 flex items-start gap-3">
                <span className="shrink-0 w-7 h-7 rounded-full bg-[#166534] text-white font-bold text-[13px] flex items-center justify-center mt-0.5">{i + 1}</span>
                <div className="min-w-0 flex-1">
                  <div className="flex items-center gap-2 flex-wrap mb-1">
                    <p className="text-[13.5px] font-bold text-[#0f172a] truncate">{s.item}</p>
                    {badge && (
                      <span className="text-[10px] font-bold px-2 py-0.5 rounded-full shrink-0" style={{ color: badge.color, background: badge.bg }}>
                        {t(badge.labelKey)}
                      </span>
                    )}
                  </div>
                  {s.delivery_label && <p className="text-[12px] text-[#64748b] flex items-center gap-1 mb-0.5"><MapPin size={11} className="shrink-0" /> {s.delivery_label}</p>}
                  {s.deliver_by && (
                    <p className="text-[12px] font-semibold flex items-center gap-1 text-[#92400e]">
                      <Clock size={11} className="shrink-0" /> {t('cpx.deliverBy').replace('{time}', new Date(s.deliver_by).toLocaleTimeString(isUrdu ? 'ur-PK' : 'en-PK', { hour: 'numeric', minute: '2-digit' }))}
                    </p>
                  )}
                  <div className="flex items-center justify-between mt-1.5 pt-1.5 border-t border-[#f1f5f9]">
                    <span className="text-[11.5px] text-[#64748b]">
                      {t('cpx.youEarn')} <span className="ltr-num font-bold text-[#166534]">₨{fmt(s.total_fare_pkr ?? 0)}</span>
                      {s.has_bill_attachment && <Paperclip size={11} className="inline ms-1.5" />}
                    </span>
                    <ChevronRight size={15} className={`text-[#64748b] shrink-0 ${isUrdu ? 'rotate-180' : ''}`} />
                  </div>
                </div>
              </Link>
            )
          })}
        </div>
      )}
    </div>
  )
}
