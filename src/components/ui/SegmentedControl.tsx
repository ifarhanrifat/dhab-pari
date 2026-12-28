'use client'

// Design order D1.5: "Segmented control for 2-3 options ... 44 high,
// selected segment surface with brand text." Generic over any 2-4
// option set (one-way/round-trip, cash/JazzCash/bank, etc.) -- the
// brief's own two examples use different option counts, so this
// can't be hardcoded to a fixed shape.
export function SegmentedControl({ options, value, onChange, className = '' }: {
  options: { value: string; label: string }[]
  value: string
  onChange: (v: string) => void
  className?: string
}) {
  return (
    <div
      className={`inline-flex items-center p-1 rounded-xl h-[44px] ${className}`}
      style={{ background: 'var(--color-tr-surface-2)' }}
      role="tablist"
    >
      {options.map((o) => {
        const selected = o.value === value
        return (
          <button
            key={o.value}
            type="button"
            role="tab"
            aria-selected={selected}
            onClick={() => onChange(o.value)}
            className="flex-1 h-full px-3 rounded-lg font-sans text-[13.5px] font-bold cursor-pointer transition-colors"
            style={{
              background: selected ? 'var(--color-tr-surface)' : 'transparent',
              color: selected ? 'var(--color-tr-accent)' : 'var(--color-tr-text-muted)',
              boxShadow: selected ? '0 1px 2px rgba(0,0,0,0.06)' : 'none',
            }}
          >
            {o.label}
          </button>
        )
      })}
    </div>
  )
}
