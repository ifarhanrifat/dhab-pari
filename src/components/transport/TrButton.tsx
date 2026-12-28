'use client'

import { Loader2 } from 'lucide-react'
import type { ButtonHTMLAttributes, ReactNode } from 'react'

// Design order D1.1 (docs/design-order-dec28.md, section 2.5): the
// shared shadcn Button (src/components/ui/button.tsx) is sized for
// dense admin screens (24-36px tall) and has no variant matching the
// brief's 48px-phone/40px-desktop touch targets or tr-accent colors --
// retrofitting it would resize every button across the whole app, not
// just Transport. New, Transport-scoped component instead, same
// pattern as KpiCard/RouteLabel/TransportShell already in this folder.
export type TrButtonVariant = 'primary' | 'secondary' | 'tertiary' | 'danger' | 'icon'

interface TrButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: TrButtonVariant
  loading?: boolean
  icon?: ReactNode
  'aria-label'?: string
}

const VARIANT_CLASS: Record<TrButtonVariant, string> = {
  primary: 'text-white',
  secondary: 'bg-tr-surface border',
  tertiary: 'bg-transparent',
  // Danger is only ever shown inside a confirm sheet per the brief --
  // this variant exists for that sheet's own primary action, not for a
  // bare destructive button loose on a page (that stays `tertiary`
  // with red text at the call site).
  danger: 'text-white',
  icon: 'bg-transparent rounded-full',
}

export function TrButton({ variant = 'primary', loading, icon, children, className = '', disabled, ...props }: TrButtonProps) {
  const isIcon = variant === 'icon'
  return (
    <button
      type="button"
      disabled={disabled || loading}
      className={[
        'inline-flex items-center justify-center gap-1.5 font-sans tr-text-body font-semibold transition-colors cursor-pointer disabled:cursor-not-allowed',
        isIcon ? 'w-11 h-11 shrink-0' : 'h-12 md:h-10 px-4 rounded-xl',
        VARIANT_CLASS[variant],
        className,
      ].join(' ')}
      style={{
        background: variant === 'primary' ? 'var(--color-tr-accent)' : variant === 'danger' ? '#B91C1C' : undefined,
        borderColor: variant === 'secondary' ? 'color-mix(in srgb, var(--color-tr-accent) 40%, transparent)' : undefined,
        color: variant === 'secondary' || variant === 'tertiary' ? 'var(--color-tr-accent)' : undefined,
      }}
      {...props}
    >
      {loading ? <Loader2 size={20} className="animate-spin" /> : icon}
      {!isIcon && children}
    </button>
  )
}
