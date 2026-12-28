// Design order D1.11 (docs/design-order-dec28.md, section 2.5): the
// desktop (>=1024) table shape — sticky header, divider-only rows, a
// fixed actions column, 25-row pagination, loading/empty states inside
// the card so the header never disappears mid-load. Deliberately a new
// component rather than an extension of ResponsiveTable: that one picks
// phone-card vs. table purely by breakpoint from one columns[] shape,
// with no pagination or sticky header of its own — bolting those on
// would change its behavior for every existing caller. This is for a
// screen that already knows it's desktop-table-only (the brief's own
// O-2/S-1 "desktop counter PC" tables, for example).
'use client'

import { useState } from 'react'
import type { ReactNode } from 'react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { Skeleton } from '@/components/ui/Skeleton'
import { Icon } from '@/components/ui/Icon'
import { TrButton } from '@/components/transport/TrButton'

export interface DataTableColumn<T> {
  key: string
  label: string
  render: (row: T) => ReactNode
  className?: string
}

interface DataTableProps<T> {
  columns: DataTableColumn<T>[]
  rows: T[]
  rowKey: (row: T) => string
  emptyMessage: string
  loading?: boolean
  pageSize?: number
  renderActions?: (row: T) => ReactNode
  onMoreClick?: (row: T) => void
}

const ROW_H = 'h-[52px]'

export function DataTable<T>({ columns, rows, rowKey, emptyMessage, loading, pageSize = 25, renderActions, onMoreClick }: DataTableProps<T>) {
  const { t } = useLocale()
  const [page, setPage] = useState(0)
  const pageCount = Math.max(1, Math.ceil(rows.length / pageSize))
  const pageRows = rows.slice(page * pageSize, page * pageSize + pageSize)
  const hasActionsCol = !!renderActions || !!onMoreClick

  return (
    <div className="rounded-xl border overflow-hidden flex flex-col" style={{ borderColor: 'var(--color-tr-border)', background: 'var(--color-tr-surface)' }}>
      <div className="overflow-auto max-h-[70vh]">
        <table className="w-full border-collapse">
          <thead className="sticky top-0 z-10" style={{ background: 'var(--color-tr-surface-2)' }}>
            <tr>
              {columns.map((col) => (
                <th key={col.key} className={`text-start px-4 py-3 font-sans text-[13px] font-bold whitespace-nowrap ${col.className ?? ''}`} style={{ color: 'var(--color-tr-text-muted)' }}>
                  {col.label}
                </th>
              ))}
              {hasActionsCol && <th className="px-4 py-3 w-px" />}
            </tr>
          </thead>
          <tbody>
            {loading ? (
              Array.from({ length: 5 }).map((_, i) => (
                <tr key={i} className={ROW_H} style={{ borderTop: '1px solid var(--color-tr-border)' }}>
                  {columns.map((col) => (
                    <td key={col.key} className="px-4"><Skeleton className="h-4 w-20" /></td>
                  ))}
                  {hasActionsCol && <td className="px-4" />}
                </tr>
              ))
            ) : pageRows.length === 0 ? (
              <tr>
                <td colSpan={columns.length + (hasActionsCol ? 1 : 0)} className="px-4 py-8 text-center font-sans tr-text-body" style={{ color: 'var(--color-tr-text-muted)' }}>
                  {emptyMessage}
                </td>
              </tr>
            ) : (
              pageRows.map((row) => (
                <tr key={rowKey(row)} className={ROW_H} style={{ borderTop: '1px solid var(--color-tr-border)' }}>
                  {columns.map((col) => (
                    <td key={col.key} className={`px-4 font-sans tr-text-body ${col.className ?? ''}`} style={{ color: 'var(--color-tr-text)' }}>
                      {col.render(row)}
                    </td>
                  ))}
                  {hasActionsCol && (
                    <td className="px-4">
                      <div className="flex items-center justify-end gap-1.5 shrink-0">
                        {renderActions?.(row)}
                        {onMoreClick && (
                          <TrButton variant="icon" aria-label={t('action.more', 'More')} onClick={() => onMoreClick(row)}>
                            <Icon meaning="more" size={18} />
                          </TrButton>
                        )}
                      </div>
                    </td>
                  )}
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>

      {!loading && rows.length > pageSize && (
        <div className="flex items-center justify-between gap-3 px-4 py-2.5" style={{ borderTop: '1px solid var(--color-tr-border)' }}>
          <TrButton variant="tertiary" disabled={page === 0} onClick={() => setPage((p) => Math.max(0, p - 1))}>{t('action.back')}</TrButton>
          <span className="font-sans text-[12px] ltr-num" style={{ color: 'var(--color-tr-text-muted)' }}>{page + 1} / {pageCount}</span>
          <TrButton variant="tertiary" disabled={page >= pageCount - 1} onClick={() => setPage((p) => Math.min(pageCount - 1, p + 1))}>{t('action.next')}</TrButton>
        </div>
      )}
    </div>
  )
}
