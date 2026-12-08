import type { ReactNode, HTMLAttributes } from 'react'

// Phase 1 of the card-based redesign, 2026-10-12. The plain white
// rounded-16px bordered card shell used throughout the new design --
// most sections still need their own internal layout, so this only
// standardizes the shell every one of them shares.
//
// Real ask, 2026-12-08: "add some light shades... at the bottom sides
// only" -- the shadow had almost no visible y-offset (0_1px_2px at 4%
// opacity), reading as flat. A pure downward y-offset with no spread
// naturally falls off at the top of the card and shows mostly along
// the bottom and lower sides, so a plain vertical-offset shadow (no
// horizontal offset, no negative spread) is exactly what gives that
// look rather than an all-around halo.
export function Card2({ children, className = '', ...rest }: { children: ReactNode; className?: string } & HTMLAttributes<HTMLDivElement>) {
  return (
    <div className={`bg-white border border-dp2-card-border rounded-2xl shadow-[0_3px_8px_rgba(0,0,0,.08)] ${className}`} {...rest}>
      {children}
    </div>
  )
}
