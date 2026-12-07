'use client'

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { Copy, HeartHandshake } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { T } from '@/components/i18n/T'
import { SearchableField } from '@/components/admin/SearchablePicker'
import { fetchDonationTargets, parseDonationTargetId } from '@/lib/donationTargets'
import type { PaymentAccount } from '@/lib/paymentAccounts'
import type { PickerItem } from '@/components/admin/SearchablePicker'

/**
 * The home page's "Donate Now" sidebar card used to show a fake JazzCash
 * number and a placeholder HBL account (SITE constants, never the real
 * data in site_settings) — a donor copying either would send money nowhere.
 * Same real UBL account the /donate page and donation forms now use,
 * just themed for this card's dark green background.
 *
 * The button used to link to /donate — the public honor-wall page, not
 * a submission form at all. Same routing DonateCTAButton already uses
 * elsewhere: a signed-in portal user goes straight to their own
 * prefilled /portal/donate flow; everyone else goes to the anonymous
 * /donate/submit form.
 *
 * Real ask, 2026-10-20: an anonymous visitor donating straight from the
 * homepage had no way to say WHICH project their money is for — only
 * the logged-in /portal/donate flow had the project picker. The
 * account itself never changes per project (confirmed: one single
 * donors_projects account serves every project and fund, see
 * paymentAccounts.ts/getPaymentAccount) — only which project the
 * donation gets attributed to does, via the exact same
 * fetchDonationTargets()/SearchableField combo /donate/submit and
 * /portal/donate already both use, so a project picked here just
 * carries through as the same `?project=` param /donate/submit's own
 * picker already reads.
 */
function CopyRow({ label, value }: { label: string; value: string }) {
  const { t } = useLocale()
  if (!value) return null
  const copy = async () => {
    await navigator.clipboard.writeText(value.replace(/\s+/g, ''))
    toast.success(t('p.copied'))
  }
  return (
    <div className="min-w-0 bg-dp2-surface border border-dp2-card-border p-2.5 rounded-xl">
      <div className="flex items-center justify-between gap-1 mb-0.5">
        <p className="text-[9.5px] uppercase font-bold text-slate-400 font-sans tracking-wide truncate">{label}</p>
        <button onClick={copy} title={t('p.copy')} className="shrink-0 text-dp2-primary-dark hover:brightness-125 cursor-pointer">
          <Copy size={12} />
        </button>
      </div>
      <p dir="ltr" className="font-mono text-[12.5px] font-semibold text-slate-800 break-all">{value}</p>
    </div>
  )
}

export function HomeDonateCard({ account }: { account: PaymentAccount }) {
  const { t, isUrdu, locale } = useLocale()
  const [href, setHref] = useState('/donate/submit')
  const [items, setItems] = useState<PickerItem[]>([])
  const [targetId, setTargetId] = useState('')

  useEffect(() => {
    const supabase = createClient()
    supabase.auth.getUser().then(async ({ data: { user } }) => {
      if (!user) return
      const { data } = await supabase.from('portal_users').select('id').eq('auth_user_id', user.id).eq('is_active', true).maybeSingle()
      if (data) setHref('/portal/donate')
    })
    fetchDonationTargets(supabase, locale).then(({ items: rows, defaultTargetId }) => {
      setItems(rows)
      setTargetId(defaultTargetId)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [locale])

  const { projectId } = parseDonationTargetId(targetId)
  const finalHref = projectId ? `${href}?project=${projectId}` : href

  return (
    // Re-skinned onto the white/bordered card language the rest of the
    // homepage (Fund Status, Marketplace, Projects) already uses — real
    // ask, 2026-12-07: the old dark gradient card read as "huge" next to
    // those, fonts far bigger than every other card on the page. The
    // donation-target picker stays a searchable dropdown rather than a
    // row of buttons (real ask: "for every account we create will have a
    // new button" — correct concern: this list is one committee-main
    // account plus every open project plus 5 fund types, already well
    // past what a button row can hold, and only grows as projects are
    // added). No separate payment-method tabs either — donations are
    // bank-only by deliberate product decision (see
    // PaymentAccountDetails.tsx), so there's nothing else to switch to.
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="relative bg-white rounded-2xl border-2 border-dp2-gold/40 shadow-[0_2px_6px_rgba(0,0,0,.06)] p-4">
      <div className="inline-flex items-center gap-1.5 bg-dp2-primary-dark text-white rounded-full ps-2 pe-2.5 py-1 mb-2.5">
        <span className="bg-white/20 rounded-full p-1"><HeartHandshake size={11} /></span>
        <span className="text-[10.5px] font-sans font-extrabold uppercase tracking-wide whitespace-nowrap"><T k="home.donateNow" /></span>
      </div>
      <p className="text-[12px] font-sans leading-relaxed text-slate-600 mb-3">
        <T k="home.donateBlurb" />
      </p>

      <label className="block text-[10.5px] uppercase font-bold text-slate-400 font-sans tracking-wide mb-1">{t('dt.selectDonationTarget')}</label>
      <SearchableField
        value={targetId} onChange={setTargetId} items={items}
        pickerTitle={t('dt.selectDonationTarget')} searchPlaceholder={t('dt.searchAccounts')} compact
        triggerClassName="!px-3 !py-2 !text-[12.5px] !rounded-xl !border"
      />

      <div className="bg-dp2-surface border border-dp2-card-border rounded-xl p-3 mt-3">
        <p className="text-[9.5px] uppercase font-bold text-slate-400 font-sans tracking-wide">{t('p.bankLabel')}</p>
        <p className="font-sans text-[13.5px] font-bold text-dp2-primary-dark">{account.bankName}</p>
        <p className="text-[11px] mt-0.5 font-sans text-slate-500">{account.bankAccountTitle}</p>
      </div>
      <div className="grid grid-cols-2 gap-2 mt-2">
        <CopyRow label={t('p.accountNumber')} value={account.bankAccountNumber} />
        <CopyRow label={t('p.iban')} value={account.bankIban} />
      </div>
      <p className="text-[10.5px] font-sans font-semibold text-red-600 mt-3 leading-snug">
        {t('p.payOnlyNote')}
      </p>
      <Link
        href={finalHref}
        className="block w-full mt-3 py-2.5 bg-dp2-primary-dark text-white rounded-xl text-center font-bold font-sans text-[13px] hover:brightness-110 transition-all"
      >
        <T k="home.submitReceipt" />
      </Link>
    </div>
  )
}
