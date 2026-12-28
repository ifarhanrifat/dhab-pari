'use client'

import { Check } from 'lucide-react'
import type { ButtonHTMLAttributes, ReactNode } from 'react'

// Design order D1.5 (docs/design-order-dec28.md, section 2.5): "36 high,
// pill, 13-15 text. Filter chip: border; selected = --brand-100 fill,
// brand text, check icon." No --brand-100 token exists in this
// codebase's tr-* set (see src/app/globals.css ~138-260) -- color-mix
// against --color-tr-accent, same trick TrButton.tsx already uses for
// its secondary-variant border.
interface ChipProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  selected?: boolean
  icon?: ReactNode
}

export function Chip({ selected, icon, children, className = '', ...props }: ChipProps) {
  return (
    <button
      type="button"
      className={[
        'inline-flex items-center gap-1.5 h-9 px-3.5 rounded-full font-sans text-[13px] font-semibold whitespace-nowrap shrink-0 cursor-pointer border transition-colors',
        className,
      ].join(' ')}
      style={{
        background: selected ? 'color-mix(in srgb, var(--color-tr-accent) 12%, white)' : 'var(--color-tr-surface)',
        borderColor: selected ? 'var(--color-tr-accent)' : 'var(--color-tr-border)',
        color: selected ? 'var(--color-tr-accent)' : 'var(--color-tr-text)',
      }}
      {...props}
    >
      {selected ? <Check size={14} strokeWidth={2.5} /> : icon}
      {children}
    </button>
  )
}

// Chips in a row scroll sideways with no visible bar, never wrap --
// .hide-scrollbar already exists in globals.css for exactly this.
export function ChipRow({ children, className = '' }: { children: ReactNode; className?: string }) {
  return (
    <div className={`flex items-center gap-2 overflow-x-auto hide-scrollbar ${className}`}>
      {children}
    </div>
  )
}
