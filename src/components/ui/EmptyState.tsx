import type { ReactNode } from 'react'
import type { LucideIcon } from 'lucide-react'

// The mockup's one consistent "nothing here" treatment: a dashed box,
// no illustration, one muted line. Every portal screen today hand-rolls
// its own version of this — this is that pattern, named once.
interface EmptyStateProps {
  emoji?: string
  // Lucide outline icon, for screens that can't use emoji (the
  // Transport design brief's token rules say no emoji at all) — additive,
  // existing emoji-based callers are untouched.
  icon?: LucideIcon
  message: string
  action?: ReactNode
  className?: string
  // Override for the message's own classes — defaults to the existing
  // look everywhere this already ships; Transport screens pass
  // "font-sans tr-text-body" per the design brief's body-text size.
  textClassName?: string
}

export function EmptyState({ emoji, icon: Icon, message, action, className = '', textClassName = 'font-sans text-[12.5px] text-dp2-text-faint' }: EmptyStateProps) {
  return (
    <div className={`dp2-empty-state p-5 text-center flex flex-col items-center gap-2 ${className}`}>
      {Icon && <Icon size={28} strokeWidth={1.75} className="text-dp2-text-faint" />}
      {emoji && <span className="text-[22px]">{emoji}</span>}
      <p className={textClassName}>{message}</p>
      {action}
    </div>
  )
}
