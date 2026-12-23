// A route's "A to B" label -- booking tables here, and the driver's own
// trip card/stop timeline coming in step 1, all need this. Claude Duet's
// step 0 review caught the obvious-looking fix (just typing "کراچی →
// پشاور" into the string) pointing the wrong way: a bare '→' glyph
// embedded inside an RTL Urdu run gets reordered by the browser's own
// bidi algorithm along with the text around it, so it visually flips.
// Keeping origin/destination as separate values and placing a real
// direction-aware icon between them sidesteps bidi entirely -- the
// three children render in plain DOM order, and in a dir="rtl"
// ancestor a flex row lays its first child on the right, which is
// already the correct "start" side for an Urdu reading order.

import { ArrowLeft, ArrowRight } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'

export function RouteLabel({ from, to, className = '' }: { from: string; to: string; className?: string }) {
  const { isUrdu } = useLocale()
  const Arrow = isUrdu ? ArrowLeft : ArrowRight
  return (
    <span className={`inline-flex items-center gap-1.5 min-w-0 ${className}`}>
      <span className="truncate">{from}</span>
      <Arrow size={14} strokeWidth={2.25} className="shrink-0" style={{ color: 'var(--color-tr-text-muted)' }} />
      <span className="truncate">{to}</span>
    </span>
  )
}
