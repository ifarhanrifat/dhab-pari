'use client'

// Per-screen top bar for the Transport re-skin — sits inside each
// screen's own content (not baked into TransportShell), since the brief
// treats "app shell" and "top bar" as two separate shared pieces and a
// couple of screens need a right-side action the others don't (the
// driver's SOS button, section 5: "SOS as a red top-bar button" — a
// fixed, always-reachable button belongs in chrome the user never has to
// scroll past, not floating over the page content it sits above).

import { Menu, ChevronLeft, ChevronRight } from 'lucide-react'
import Link from 'next/link'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { useTransportDrawer } from './TransportShell'

interface TransportTopBarProps {
  title: string
  backHref?: string
  right?: React.ReactNode
}

export function TransportTopBar({ title, backHref, right }: TransportTopBarProps) {
  const { isUrdu } = useLocale()
  const openDrawer = useTransportDrawer()
  const BackIcon = isUrdu ? ChevronRight : ChevronLeft

  return (
    <header
      className="sticky top-0 z-20 bg-white border-b flex items-center gap-2 px-4"
      style={{ borderColor: 'var(--color-tr-border)', paddingTop: 'calc(env(safe-area-inset-top, 0px) + 12px)', paddingBottom: '12px' }}
    >
      {backHref ? (
        <Link href={backHref} aria-label="Back" className="shrink-0 w-10 h-10 -ms-2 flex items-center justify-center" style={{ color: 'var(--color-tr-text)' }}>
          <BackIcon size={20} />
        </Link>
      ) : (
        openDrawer && (
          <button onClick={openDrawer} aria-label="Menu" className="md:hidden shrink-0 w-10 h-10 -ms-2 flex items-center justify-center cursor-pointer" style={{ color: 'var(--color-tr-text)' }}>
            <Menu size={20} />
          </button>
        )
      )}
      <h1 className="min-w-0 truncate font-sans text-[16px] font-bold flex-1" style={{ color: 'var(--color-tr-text)' }}>{title}</h1>
      {right}
    </header>
  )
}
