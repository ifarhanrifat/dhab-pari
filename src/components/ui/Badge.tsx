// Design order D1.7 (docs/design-order-dec28.md, section 2.5): a badge
// counts only open items that need this person today, never a lifetime
// or "new item" total -- so a zero count renders nothing at all rather
// than "0", and anything past 9 caps at "9+" instead of growing the
// pill. The semantics (what number gets passed in) are each call
// site's own job; this component only owns the visual cap + null-at-
// zero rule so no call site can silently regress back to showing a
// raw unbounded count.
export function Badge({ count, tone = 'action' }: { count: number; tone?: 'action' | 'neutral' }) {
  if (count <= 0) return null
  return (
    <span
      className="inline-flex items-center justify-center h-[18px] min-w-[18px] px-1 rounded-full font-sans text-[11px] font-bold leading-none ltr-num"
      style={{ background: tone === 'action' ? '#B91C1C' : 'var(--color-tr-neutral-bg)', color: tone === 'action' ? '#fff' : 'var(--color-tr-neutral-fg)' }}
    >
      {count > 9 ? '9+' : count}
    </span>
  )
}
