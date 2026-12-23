// A table that's a real <table> on tablet/desktop and stacked cards on
// phone — section 7 (admin Transport overview)'s Buses/Fleets/Bookings
// lists, and anywhere else a data grid shows up on these screens. Both
// renderings come from the same columns+rows so there's exactly one
// data shape to keep in sync, not two components that drift apart; CSS
// (hidden md:table-row-group / md:hidden) picks the right one per
// breakpoint, so there's no client-side width check and no SSR/hydration
// mismatch.

import type { ReactNode } from 'react'
import { Skeleton } from '@/components/ui/Skeleton'

export interface ResponsiveTableColumn<T> {
  key: string
  label: string
  render: (row: T) => ReactNode
  // Shown as the stacked card's own title row on phone instead of a
  // repeated "label: value" line — pick the column a reader would use to
  // recognize the row at a glance (a ticket number, a bus's name).
  isTitle?: boolean
  className?: string
}

interface ResponsiveTableProps<T> {
  columns: ResponsiveTableColumn<T>[]
  rows: T[]
  rowKey: (row: T) => string
  emptyMessage: string
}

export function ResponsiveTable<T>({ columns, rows, rowKey, emptyMessage }: ResponsiveTableProps<T>) {
  if (rows.length === 0) {
    return (
      <div className="p-5 text-center bg-white rounded-xl border" style={{ borderColor: 'var(--color-tr-border)' }}>
        <p className="font-sans tr-text-body" style={{ color: 'var(--color-tr-text-muted)' }}>{emptyMessage}</p>
      </div>
    )
  }
  const titleCol = columns.find((c) => c.isTitle) ?? columns[0]
  const restCols = columns.filter((c) => c.key !== titleCol.key)

  return (
    <>
      {/* Desktop/tablet: real table */}
      <div className="hidden md:block bg-white rounded-xl border overflow-x-auto" style={{ borderColor: 'var(--color-tr-border)' }}>
        <table className="w-full">
          <thead>
            <tr style={{ borderBottom: '1px solid var(--color-tr-border)' }}>
              {columns.map((col) => (
                <th key={col.key} className={`text-start px-4 py-3 font-sans tr-text-label font-bold ${col.className ?? ''}`} style={{ color: 'var(--color-tr-text-muted)' }}>
                  {col.label}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {rows.map((row) => (
              <tr key={rowKey(row)} style={{ borderBottom: '1px solid var(--color-tr-border)' }}>
                {columns.map((col) => (
                  <td key={col.key} className={`px-4 py-3 font-sans tr-text-body ${col.className ?? ''}`} style={{ color: 'var(--color-tr-text)' }}>
                    {col.render(row)}
                  </td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {/* Phone: stacked cards */}
      <div className="md:hidden space-y-2">
        {rows.map((row) => (
          <div key={rowKey(row)} className="bg-white rounded-xl border p-3.5" style={{ borderColor: 'var(--color-tr-border)' }}>
            <div className="font-sans tr-text-body font-bold mb-2" style={{ color: 'var(--color-tr-text)' }}>{titleCol.render(row)}</div>
            {restCols.length > 0 && (
              <div className="space-y-1.5">
                {restCols.map((col) => (
                  <div key={col.key} className="flex items-center justify-between gap-3 min-h-[32px]">
                    {col.label && <span className="font-sans tr-text-label shrink-0" style={{ color: 'var(--color-tr-text-muted)' }}>{col.label}</span>}
                    <span className="font-sans tr-text-label text-end flex-1" style={{ color: 'var(--color-tr-text)' }}>{col.render(row)}</span>
                  </div>
                ))}
              </div>
            )}
          </div>
        ))}
      </div>
    </>
  )
}

// Matches the stacked-card shape above (title line + a couple of
// secondary rows) for the same reason as KpiCardSkeleton — a loading
// state should already look like the real thing, not a generic filler.
export function ResponsiveTableSkeleton({ rows = 3 }: { rows?: number }) {
  return (
    <div className="space-y-2">
      {Array.from({ length: rows }).map((_, i) => (
        <div key={i} className="bg-white rounded-xl border p-3.5" style={{ borderColor: 'var(--color-tr-border)' }}>
          <Skeleton className="h-4 w-32 mb-2.5" />
          <Skeleton className="h-3 w-full mb-1.5" />
          <Skeleton className="h-3 w-2/3" />
        </div>
      ))}
    </div>
  )
}
