'use client'

// "My Badge" — the donor's own tier, and a progress bar toward the next
// one, computed from the total already shown on the dashboard so this
// never disagrees with it. See donorBadges.ts / migration 310.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { DonorBadge } from '@/components/public/DonorBadge'
import { PortalHelp } from '@/components/portal/PortalHelp'
import {
  EARNED_BADGE_TIERS, BADGE_THRESHOLD_KEYS, DONOR_BADGE_INFO, canFastTrack, type DonorBadgeTier,
} from '@/lib/donorBadges'

const fmt = (n: number) => Number(n || 0).toLocaleString()

export function PortalBadgeCard({ portalUserId, totalDonated }: { portalUserId: string; totalDonated: number }) {
  const { t, isUrdu } = useLocale()
  const [tier, setTier] = useState<DonorBadgeTier | null | undefined>(undefined)
  const [thresholds, setThresholds] = useState<Record<string, number>>({})

  useEffect(() => {
    const supabase = createClient()
    supabase.rpc('donor_badge_tier', { p_portal_user_id: portalUserId }).then(({ data }) => setTier((data ?? null) as DonorBadgeTier | null))
    supabase.from('site_settings').select('key, value').in('key', Object.values(BADGE_THRESHOLD_KEYS)).then(({ data }) => {
      const m: Record<string, number> = {}
      ;((data ?? []) as { key: string; value: string | null }[]).forEach((s) => { m[s.key] = Number(s.value ?? 0) })
      setThresholds(m)
    })
  }, [portalUserId])

  if (tier === undefined) return null // still loading — no flash of "no badge"

  // Diamond/Royal Patron perk, 2026-12-08: eligible to apply for committee
  // membership (/portal/apply-committee) -- the application page itself
  // re-checks this server-side via RLS, this is just the discovery link.
  const canApplyForCommittee = tier === 'ocean' || tier === 'wellspring'
  const isManualHonor = tier === 'wellspring'
  const nextTier = !isManualHonor ? EARNED_BADGE_TIERS.find((tr) => totalDonated < (thresholds[BADGE_THRESHOLD_KEYS[tr]] ?? Infinity)) : undefined
  const nextThreshold = nextTier ? (thresholds[BADGE_THRESHOLD_KEYS[nextTier]] ?? 0) : null
  const prevThreshold = (() => {
    if (!nextTier) return 0
    const idx = EARNED_BADGE_TIERS.indexOf(nextTier)
    if (idx === 0) return 0
    return thresholds[BADGE_THRESHOLD_KEYS[EARNED_BADGE_TIERS[idx - 1]]] ?? 0
  })()
  const progressPct = nextThreshold
    ? Math.min(100, Math.max(0, ((totalDonated - prevThreshold) / (nextThreshold - prevThreshold)) * 100))
    : 100

  // Overall position along the WHOLE track (all 4 tiers), not just the
  // current segment -- each tier is an equal quarter of the track
  // regardless of the real PKR gap between thresholds, same as the dots
  // below being evenly spaced rather than placed proportionally to amount.
  const nextIdx = nextTier ? EARNED_BADGE_TIERS.indexOf(nextTier) : EARNED_BADGE_TIERS.length
  const trackFillPct = ((nextIdx + (nextTier ? progressPct / 100 : 0)) / EARNED_BADGE_TIERS.length) * 100

  return (
    // Re-skinned onto the white/bordered card language the rest of the
    // portal dashboard already uses, as a horizontal medal track (real
    // ask, 2026-12-08, reference mockup supplied) instead of the old dark
    // single progress bar -- shows every earned tier at once, not just
    // the next one.
    <div className="bg-white border border-dp2-card-border rounded-2xl p-4 sm:p-5 mb-6">
      <div className="flex items-center justify-between gap-2 flex-wrap mb-3">
        <div className="flex items-center gap-1.5">
          <p className="text-[12px] font-sans font-extrabold uppercase tracking-wide text-dp2-primary">{t('pbc.myBadge')}</p>
          <PortalHelp pageKey="badges" />
        </div>
        {canFastTrack(tier ?? null) && (
          <span className="text-[10.5px] font-sans font-semibold bg-indigo-50 text-indigo-700 rounded-full px-2.5 py-1">{t('pbc.fastTrackPerk')}</span>
        )}
      </div>

      {tier ? (
        <DonorBadge tier={tier} isUrdu={isUrdu} size="md" />
      ) : (
        <p className="font-sans text-[13px] text-slate-500">{t('pbc.noBadgeYet')}</p>
      )}

      {isManualHonor && canApplyForCommittee && (
        <Link href="/portal/apply-committee" className="block mt-3 text-center text-[12px] font-sans font-semibold text-dp2-primary-dark hover:underline">
          {t('cma.pageTitle')} ›
        </Link>
      )}

      {!isManualHonor && (
        <div className="mt-5">
          <div dir={isUrdu ? 'rtl' : 'ltr'} className="relative flex items-start justify-between">
            <div className="absolute top-[13px] start-[12%] end-[12%] h-[3px] bg-dp2-card-border rounded-full" />
            <div className="absolute top-[13px] start-[12%] h-[3px] bg-dp2-primary-dark rounded-full" style={{ width: `calc(${trackFillPct}% * 0.76)` }} />
            {EARNED_BADGE_TIERS.map((tk) => {
              const reached = totalDonated >= (thresholds[BADGE_THRESHOLD_KEYS[tk]] ?? Infinity)
              const info = DONOR_BADGE_INFO[tk]
              const Icon = info.icon
              return (
                <div key={tk} className="relative z-10 flex flex-col items-center gap-1 w-1/4 px-0.5">
                  <span className={`w-7 h-7 rounded-full flex items-center justify-center border-2 ${reached ? 'bg-dp2-primary-dark border-dp2-primary-dark text-white' : 'bg-white border-dp2-card-border text-slate-300'}`}>
                    <Icon size={13} />
                  </span>
                  <span className="text-[9.5px] font-bold text-slate-600 text-center leading-tight">{isUrdu ? info.labelUr : info.labelEn}</span>
                  <span dir="ltr" className="text-[9px] text-slate-400">{fmt(thresholds[BADGE_THRESHOLD_KEYS[tk]] ?? 0)}</span>
                </div>
              )
            })}
          </div>

          {nextTier ? (
            <div className="flex items-center justify-center gap-2 flex-wrap mt-4">
              <span dir="ltr" className="text-[13px] font-sans font-bold text-dp2-primary-dark">{fmt(totalDonated)}</span>
              <span className="text-[11.5px] font-sans font-semibold bg-dp2-surface text-dp2-primary-dark rounded-full px-2.5 py-1">
                {t('pbc.percentComplete').replace('{pct}', String(Math.round(progressPct)))} · {t('pbc.moreNeeded').replace('{amount}', fmt((nextThreshold ?? 0) - totalDonated))}
              </span>
            </div>
          ) : (
            <div className="text-center mt-4">
              <p className="text-[12.5px] font-sans text-slate-500">{t('pbc.topTier')}</p>
              {canApplyForCommittee && (
                <Link href="/portal/apply-committee" className="inline-block mt-1.5 text-[12px] font-sans font-semibold text-dp2-primary-dark hover:underline">
                  {t('cma.pageTitle')} ›
                </Link>
              )}
            </div>
          )}
        </div>
      )}
    </div>
  )
}
