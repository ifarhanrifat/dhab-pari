'use client'

// H3, overnight order Dec 28: Approve/Reject, cash confirmations,
// driver advance and several dropdowns across the fleet pages acted
// the instant they were clicked/changed, with no step in between to
// catch a wrong tap — on money and on another person's booking/
// payroll, that's a real risk, not a convenience. One reusable sheet,
// used everywhere one of those actions fires: names the person/
// booking/bus and the amount, states what happens as a result, and
// puts Cancel first as the deliberately safe/default choice (also
// reachable by tapping the backdrop) — Confirm never fires on its own.

import { useLocale } from '@/lib/i18n/LocaleProvider'

interface ActionConfirmField {
  label: string
  value: string
}

interface ActionConfirmSheetProps {
  open: boolean
  title: string
  fields: ActionConfirmField[]
  resultText: string
  confirmLabel: string
  confirmTone?: 'danger' | 'success' | 'neutral'
  busy?: boolean
  onConfirm: () => void
  onCancel: () => void
}

const TONE_BG: Record<NonNullable<ActionConfirmSheetProps['confirmTone']>, string> = {
  danger: '#b91c1c',
  success: '#166534',
  neutral: '#166534',
}

export function ActionConfirmSheet({ open, title, fields, resultText, confirmLabel, confirmTone = 'neutral', busy, onConfirm, onCancel }: ActionConfirmSheetProps) {
  const { t, isUrdu } = useLocale()
  if (!open) return null

  return (
    <div className="fixed inset-0 bg-black/55 z-[120] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={busy ? undefined : onCancel}>
      <div
        dir={isUrdu ? 'rtl' : 'ltr'}
        onClick={(e) => e.stopPropagation()}
        className="bg-white w-full sm:max-w-[400px] rounded-t-[24px] sm:rounded-[20px] overflow-hidden shadow-2xl"
      >
        <div className="px-5 pt-5 pb-[max(1.25rem,env(safe-area-inset-bottom))] flex flex-col gap-4">
          <h2 className="font-sans text-[16px] font-extrabold text-[#1e293b]">{title}</h2>
          <div className="flex flex-col gap-2 rounded-xl bg-[#f8fafc] border border-[#f1f5f9] p-3">
            {fields.map((f) => (
              <div key={f.label} className="flex items-center justify-between gap-3">
                <span className="font-sans text-[12px] text-[#64748b]">{f.label}</span>
                <span className="font-sans text-[13px] font-bold text-[#1e293b] text-end ltr-num">{f.value}</span>
              </div>
            ))}
          </div>
          <p className="font-sans text-[12.5px] text-[#64748b]">{resultText}</p>
          <div className="flex gap-2.5">
            <button
              onClick={onCancel}
              disabled={busy}
              className="flex-1 py-2.5 rounded-xl border border-[#e5e2d0] font-sans text-[13.5px] font-bold text-[#475569] cursor-pointer disabled:opacity-50"
            >
              {t('action.cancel')}
            </button>
            <button
              onClick={onConfirm}
              disabled={busy}
              className="flex-1 py-2.5 rounded-xl text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50"
              style={{ background: TONE_BG[confirmTone] }}
            >
              {busy ? t('action.loading') : confirmLabel}
            </button>
          </div>
        </div>
      </div>
    </div>
  )
}
