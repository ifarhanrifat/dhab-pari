'use client'

import { useLocale } from '@/lib/i18n/LocaleProvider'

const MAX_LEN = 90

// Shared by every creation/approval form that can push a short line onto
// the public news belt (migration 1003) -- news/blog/poetry, videos,
// gallery albums, village events, committee notes, projects. Urdu-only,
// same convention /admin/ticker already uses for a manually-authored
// belt line (mirrored into both message/message_ur columns server-side).
export function BeltTextField({ value, onChange }: { value: string; onChange: (v: string) => void }) {
  const { t } = useLocale()
  return (
    <div className="bg-dp-surface-container-low rounded-lg p-3.5">
      <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('y.beltTextLabel')}</label>
      <input
        value={value}
        onChange={(e) => onChange(e.target.value.slice(0, MAX_LEN))}
        maxLength={MAX_LEN}
        className="input-field"
        style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }}
      />
      <p className="font-sans text-[11px] text-dp-on-surface-variant mt-1 flex items-center justify-between">
        <span>{t('y.beltTextHint')}</span>
        <span className="shrink-0 ms-2"><bdi dir="ltr" className="ltr-num">{MAX_LEN - value.length}</bdi> {t('y.beltTextCharsLeft').replace('{n} ', '')}</span>
      </p>
    </div>
  )
}
