'use client'

import { Minus, Plus } from 'lucide-react'

// Design order D1.5: "Stepper for counts: - and + as 44 px icon buttons
// around an Inter number." TrButton's icon variant is 44x44 already
// (w-11 h-11) -- reused directly rather than a third button component.
export function Stepper({ value, onChange, min = 0, max = 99, className = '' }: {
  value: number; onChange: (n: number) => void; min?: number; max?: number; className?: string
}) {
  const dec = () => onChange(Math.max(min, value - 1))
  const inc = () => onChange(Math.min(max, value + 1))
  return (
    <div className={`inline-flex items-center gap-3 ${className}`}>
      <button
        type="button"
        onClick={dec}
        disabled={value <= min}
        aria-label="کم کریں"
        className="w-11 h-11 shrink-0 rounded-full border flex items-center justify-center cursor-pointer disabled:opacity-30 disabled:cursor-not-allowed"
        style={{ borderColor: 'var(--color-tr-border)', color: 'var(--color-tr-text)' }}
      >
        <Minus size={18} strokeWidth={2.5} />
      </button>
      <span className="ltr-num tabular-nums font-sans text-[16px] font-bold min-w-[1.5ch] text-center" style={{ color: 'var(--color-tr-text)' }}>{value}</span>
      <button
        type="button"
        onClick={inc}
        disabled={value >= max}
        aria-label="بڑھائیں"
        className="w-11 h-11 shrink-0 rounded-full border flex items-center justify-center cursor-pointer disabled:opacity-30 disabled:cursor-not-allowed"
        style={{ borderColor: 'var(--color-tr-accent)', color: 'var(--color-tr-accent)' }}
      >
        <Plus size={18} strokeWidth={2.5} />
      </button>
    </div>
  )
}
