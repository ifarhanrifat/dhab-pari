'use client'

// Design order D1.4 (docs/design-order-dec28.md, section 2.5): a native
// <select> renders at a size that clips Nastaliq labels and can't show
// a sub-line (e.g. "Peshawar" needs "GT Road Terminal" under it) or a
// search box for a long list. One generic picker to replace native
// selects with later, once this exists and is proven -- this pass only
// builds the component, it does not convert any real <select> yet.
//
// Phone: full bottom sheet, same visual language as MobilityBottomSheet
// (backdrop, slide up, rounded top, drag handle) -- not reused directly
// since that component's own desktop mode is a centered dialog, not a
// popover, and this one needs a different desktop shape.
// Desktop (sm: and up, matching MobilityBottomSheet's own breakpoint):
// an anchored popover when `anchorRef` is given (measured via
// getBoundingClientRect, repositioned on resize/scroll); without an
// anchor it falls back to a small centered panel, which is still a
// "popover list with the same rows" per the brief, just not anchored to
// anything in particular.

import { useEffect, useState, type RefObject } from 'react'
import { X, Search, Check } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'

export interface PickerOption {
  value: string
  label: string
  sublabel?: string
}

interface PickerSheetProps {
  open: boolean
  onClose: () => void
  title: string
  options: PickerOption[]
  value: string | null
  onSelect: (value: string) => void
  searchPlaceholder?: string
  /** Desktop only: anchors the popover under this element instead of centering it. */
  anchorRef?: RefObject<HTMLElement | null>
}

export function PickerSheet({ open, onClose, title, options, value, onSelect, searchPlaceholder, anchorRef }: PickerSheetProps) {
  const { isUrdu } = useLocale()
  const [query, setQuery] = useState('')
  const [pos, setPos] = useState<{ top: number; left: number; width: number } | null>(null)

  useEffect(() => {
    if (!open) return
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [open, onClose])

  const close = () => { setQuery(''); onClose() }

  useEffect(() => {
    if (!open || !anchorRef?.current) { setPos(null); return }
    const measure = () => {
      const r = anchorRef.current?.getBoundingClientRect()
      if (r) setPos({ top: r.bottom + window.scrollY + 6, left: r.left + window.scrollX, width: r.width })
    }
    measure()
    window.addEventListener('resize', measure)
    window.addEventListener('scroll', measure, true)
    return () => { window.removeEventListener('resize', measure); window.removeEventListener('scroll', measure, true) }
  }, [open, anchorRef])

  if (!open) return null

  const showSearch = options.length > 8
  const q = query.trim().toLowerCase()
  const filtered = q ? options.filter((o) => o.label.toLowerCase().includes(q) || o.sublabel?.toLowerCase().includes(q)) : options

  const rows = (
    <>
      {showSearch && (
        <div className="px-4 pb-2">
          <div className="flex items-center gap-2 h-11 px-3 rounded-xl" style={{ background: 'var(--color-tr-surface-2)', border: '1px solid var(--color-tr-border)' }}>
            <Search size={18} style={{ color: 'var(--color-tr-text-muted)' }} />
            <input
              autoFocus
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              placeholder={searchPlaceholder}
              className="flex-1 bg-transparent outline-none font-sans text-[15px]"
              style={{ color: 'var(--color-tr-text)' }}
            />
          </div>
        </div>
      )}
      <div className="flex-1 overflow-y-auto">
        {filtered.length === 0 ? (
          <p className="px-4 py-6 text-center font-sans text-[13px]" style={{ color: 'var(--color-tr-text-muted)' }}>
            {isUrdu ? 'کوئی نتیجہ نہیں ملا' : 'No results found'}
          </p>
        ) : (
          filtered.map((o) => (
            <button
              key={o.value}
              type="button"
              onClick={() => { onSelect(o.value); close() }}
              className="w-full flex items-center justify-between gap-3 px-4 min-h-[52px] py-1.5 text-start cursor-pointer"
            >
              <span className="flex flex-col min-w-0">
                <span className="font-sans text-[15px] font-semibold truncate" style={{ color: 'var(--color-tr-text)' }}>{o.label}</span>
                {o.sublabel && <span className="font-sans text-[12px] truncate" style={{ color: 'var(--color-tr-text-muted)' }}>{o.sublabel}</span>}
              </span>
              {o.value === value && <Check size={18} className="shrink-0" style={{ color: 'var(--color-tr-accent)' }} />}
            </button>
          ))
        )}
      </div>
    </>
  )

  return (
    <>
      {/* Phone: bottom sheet */}
      <div className="sm:hidden fixed inset-0 z-[110] bg-black/50 flex items-end" onClick={close}>
        <div
          dir={isUrdu ? 'rtl' : 'ltr'}
          onClick={(e) => e.stopPropagation()}
          className="bg-white w-full rounded-t-2xl overflow-hidden max-h-[80dvh] shadow-2xl flex flex-col"
        >
          <div className="w-9 h-1 rounded-full bg-[#e2e8f0] mx-auto mt-2.5" />
          <div className="flex items-center justify-between px-4 pt-3 pb-2">
            <p className="font-sans text-[15px] font-bold" style={{ color: 'var(--color-tr-text)' }}>{title}</p>
            <button onClick={close} className="ms-auto cursor-pointer" style={{ color: 'var(--color-tr-text)' }}><X size={18} /></button>
          </div>
          {rows}
        </div>
      </div>

      {/* Desktop: anchored popover (or a small centered panel without an anchor) */}
      <div className="hidden sm:block fixed inset-0 z-[110]" onClick={close}>
        <div
          dir={isUrdu ? 'rtl' : 'ltr'}
          onClick={(e) => e.stopPropagation()}
          className="bg-white rounded-xl overflow-hidden shadow-2xl flex flex-col max-h-[360px]"
          style={pos
            ? { position: 'absolute', top: pos.top, left: pos.left, width: Math.max(pos.width, 280) }
            : { position: 'absolute', top: '50%', left: '50%', transform: 'translate(-50%, -50%)', width: 320 }
          }
        >
          <div className="flex items-center justify-between px-4 pt-3 pb-2 border-b" style={{ borderColor: 'var(--color-tr-border)' }}>
            <p className="font-sans text-[14px] font-bold" style={{ color: 'var(--color-tr-text)' }}>{title}</p>
            <button onClick={close} className="ms-auto cursor-pointer" style={{ color: 'var(--color-tr-text)' }}><X size={16} /></button>
          </div>
          {rows}
        </div>
      </div>
    </>
  )
}
