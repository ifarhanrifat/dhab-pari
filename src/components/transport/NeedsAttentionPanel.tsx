// "Needs attention" list — owner/fleet-manager overview (section 3) and
// admin Transport overview (section 7) both call out for one of these:
// a ranked list of the things actually wrong right now (a document
// expiring, a vehicle with no driver, an unresolved dispute), each one
// tappable straight to where it gets fixed. Renders nothing when there's
// nothing wrong — EmptyState (src/components/ui/EmptyState.tsx) covers
// that case at the call site instead of this component inventing its
// own second "all clear" message.

import Link from 'next/link'
import { ChevronRight, ChevronLeft } from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'

export interface NeedsAttentionItem {
  id: string
  icon: LucideIcon
  text: string
  href: string
  tone?: 'warning' | 'error'
}

const TONE_BG: Record<NonNullable<NeedsAttentionItem['tone']>, string> = {
  warning: '#fef3c7',
  error: 'var(--color-dp-error-container, #ffdad6)',
}
const TONE_FG: Record<NonNullable<NeedsAttentionItem['tone']>, string> = {
  warning: '#92400e',
  error: 'var(--color-dp-on-error-container, #93000a)',
}

export function NeedsAttentionPanel({ items }: { items: NeedsAttentionItem[] }) {
  const { isUrdu } = useLocale()
  const ChevronIcon = isUrdu ? ChevronLeft : ChevronRight
  if (items.length === 0) return null

  return (
    <div className="bg-white rounded-xl border overflow-hidden" style={{ borderColor: 'var(--color-tr-border)' }}>
      {items.map((item, idx) => {
        const Icon = item.icon
        const tone = item.tone ?? 'warning'
        return (
          <Link
            key={item.id}
            href={item.href}
            className="flex items-center gap-3 px-4 min-h-[48px] py-2.5"
            style={idx < items.length - 1 ? { borderBottom: '1px solid var(--color-tr-border)' } : undefined}
          >
            <span className="shrink-0 w-8 h-8 rounded-full flex items-center justify-center" style={{ background: TONE_BG[tone], color: TONE_FG[tone] }}>
              <Icon size={16} strokeWidth={2} />
            </span>
            <span className="min-w-0 truncate font-sans text-[13.5px] flex-1" style={{ color: 'var(--color-tr-text)' }}>{item.text}</span>
            <ChevronIcon size={18} className="shrink-0" style={{ color: 'var(--color-tr-text-muted)' }} />
          </Link>
        )
      })}
    </div>
  )
}
