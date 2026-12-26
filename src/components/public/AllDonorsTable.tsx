'use client'

import { useMemo, useState } from 'react'
import { Search } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'

interface DonorRow {
  name: string | null
  name_ur: string | null
  total_pkr: number
  donation_count: number
  last_date: string
}

const rankBadges: Record<number, string> = {
  0: 'bg-amber-400',
  1: 'bg-slate-300',
  2: 'bg-orange-300',
}

export function AllDonorsTable({ donors, isUrdu }: { donors: DonorRow[]; isUrdu: boolean }) {
  const { t } = useLocale()
  const [search, setSearch] = useState('')

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase()
    if (!q) return donors
    return donors.filter((d) =>
      (d.name ?? '').toLowerCase().includes(q) || (d.name_ur ?? '').toLowerCase().includes(q)
    )
  }, [donors, search])

  function formatDate(d: string) {
    return new Date(d).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' })
  }

  return (
    <div>
      <div className="relative mb-6 max-w-md">
        <Search size={16} className="absolute start-3.5 top-1/2 -translate-y-1/2 text-slate-500 pointer-events-none" />
        <input
          value={search} onChange={(e) => setSearch(e.target.value)}
          placeholder={t('x.searchDonorsPlaceholder')}
          className="w-full ps-10 pe-4 py-2.5 rounded-xl border border-dp2-card-border font-sans text-[15px] focus:outline-none focus:border-dp2-primary-dark"
          style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}
        />
      </div>

      {filtered.length === 0 ? (
        <p className="text-center py-12 text-slate-500 font-sans">{t('x.noDonorsMatchSearch')}</p>
      ) : (
        <>
          {/* Real report with screenshot, 2026-09-29: the table's Name column
              had no fixed width, so a two/three-part name wrapped across 3-4
              lines on a phone-width screen, blowing up every row's height
              and making the whole list unscannable. Same fixed-width-table
              problem this app already solved for Needs Register (admin) --
              same fix: a card list below md, the table stays desktop-only. */}
          <div className="md:hidden bg-white rounded-2xl border border-dp2-card-border overflow-hidden divide-y divide-dp2-card-border">
            {filtered.map((donor, i) => (
              <div key={`${donor.name}-${i}`} className="p-4 flex items-center gap-3">
                {i < 3 ? (
                  <span className={`shrink-0 w-8 h-8 flex items-center justify-center ${rankBadges[i]} text-white rounded-full font-bold font-sans text-[14px]`}>{i + 1}</span>
                ) : (
                  <span className="shrink-0 w-8 h-8 flex items-center justify-center text-slate-500 font-bold font-sans text-[14px]">{i + 1}</span>
                )}
                <div className="min-w-0 flex-1">
                  <p className="font-bold text-dp2-primary font-sans text-[15.5px] truncate" style={isUrdu && donor.name_ur ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
                    {isUrdu && donor.name_ur ? donor.name_ur : donor.name}
                  </p>
                  <p className="font-sans text-[13px] text-slate-500 mt-0.5">
                    <span className="ltr-num">{donor.donation_count}</span> {t('x.donationsCount')} · {formatDate(donor.last_date)}
                  </p>
                </div>
                <p className="shrink-0 font-bold font-sans ltr-num text-dp2-primary text-[15.5px]">{Number(donor.total_pkr).toLocaleString()}</p>
              </div>
            ))}
          </div>

          <div className="hidden md:block overflow-x-auto rounded-2xl border border-dp2-card-border bg-white">
            <table className="w-full text-start border-collapse">
              <thead className="bg-dp2-primary text-white sticky top-0">
                <tr>
                  <th className="px-6 py-4 font-sans text-[15px] font-semibold tracking-[0.05em] uppercase">{t('x.rank')}</th>
                  <th className="px-6 py-4 font-sans text-[15px] font-semibold tracking-[0.05em] uppercase">{t('x.name')}</th>
                  <th className="px-6 py-4 font-sans text-[15px] font-semibold tracking-[0.05em] uppercase">{t('w.amountPkr')}</th>
                  <th className="px-6 py-4 font-sans text-[15px] font-semibold tracking-[0.05em] uppercase">{t('x.donationsCount')}</th>
                  <th className="px-6 py-4 font-sans text-[15px] font-semibold tracking-[0.05em] uppercase">{t('x.lastDonation')}</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-dp2-card-border">
                {filtered.map((donor, i) => (
                  <tr key={`${donor.name}-${i}`} className="hover:bg-dp2-surface transition-colors">
                    <td className="px-6 py-4">
                      {i < 3 ? (
                        <span className={`w-8 h-8 flex items-center justify-center ${rankBadges[i]} text-white rounded-full font-bold font-sans text-[15px]`}>{i + 1}</span>
                      ) : (
                        <span className="w-8 h-8 flex items-center justify-center text-slate-500 font-bold font-sans text-[15px]">{i + 1}</span>
                      )}
                    </td>
                    <td className="px-6 py-4 font-bold text-dp2-primary font-sans" style={isUrdu && donor.name_ur ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
                      {isUrdu && donor.name_ur ? donor.name_ur : donor.name}
                    </td>
                    <td className="px-6 py-4 font-bold font-sans text-end"><span className="ltr-num">{Number(donor.total_pkr).toLocaleString()}</span></td>
                    <td className="px-6 py-4 text-slate-500 font-sans text-end"><span className="ltr-num">{donor.donation_count}</span></td>
                    <td className="px-6 py-4 text-slate-500 font-sans">{formatDate(donor.last_date)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  )
}
