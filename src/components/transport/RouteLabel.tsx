// A route's "A to B" label -- booking tables here, and the driver's own
// trip card/stop timeline, all need this. Claude Duet's step 0 review
// caught the obvious-looking fix (just typing "کراچی → پشاور" into the
// string) pointing the wrong way: a bare '→' glyph embedded inside an
// RTL Urdu run gets reordered by the browser's own bidi algorithm along
// with the text around it, so it visually flips. Keeping origin/
// destination as separate values and placing a real direction-aware
// icon between them sidesteps bidi entirely.
//
// Driver home recheck (2026-12-23) caught the first version of this
// fix pointing the wrong way too, just for a different reason: it chose
// the arrow off isUrdu (the UI locale toggle), not off whether `from`/
// `to` are actually Urdu-script text. This app's <html> dir is always
// "ltr" (layout.tsx) -- there's no real RTL ancestor anywhere flipping
// flex order -- so a left-pointing arrow between two plain English
// names (origin_ur/destination_ur not set yet on most routes) reads as
// "Peshawar comes before Karachi", backwards. Detecting Urdu script in
// the actual strings, rather than trusting the locale, means this
// keeps working once those columns get filled in later with no further
// code change, and doesn't regress existing Urdu-string callers either.
import { ArrowLeft, ArrowRight } from 'lucide-react'

const URDU_SCRIPT = /[؀-ۿݐ-ݿ]/
const isUrduScript = (s: string) => URDU_SCRIPT.test(s)

// Same from/to + same direction logic as RouteLabel, for the handful
// of places that can't render a component at all: a native <option>'s
// text content (browsers only ever show its plain text, never child
// elements) and WhatsApp/SMS message strings.
//
// B5, Dec 29 fix order: "راولپنڈی ← کراچی reads backwards." RouteLabel
// below gets this right because its dir="rtl" sits on a real inline-
// flex element -- that genuinely reverses its DOM-order children, so
// with `from` first in markup it lands on the visual right, and a
// left-pointing arrow toward `to` on the left is then correct. This
// function has no element to hang a dir on -- it's plain text dropped
// into whatever paragraph calls it, and that paragraph's own
// <html dir="ltr"> never flips (same reason the Dec 23 fix above cites).
// Without an isolated RTL embedding, two Urdu-script runs separated by
// a neutral arrow still lay out in logical (source) order under an
// LTR base direction -- `from` stays leftmost, `to` stays rightmost,
// same as plain English -- so a left-pointing arrow between them
// pointed from `to` toward `from`, backwards. Always → fixes it; this
// returns one already-ordered plain string rather than relying on the
// browser's own bidi algorithm to reorder From/Arrow/To at render time.
export function routeArrowText(from: string, to: string): string {
  return `${from} → ${to}`
}

export function RouteLabel({ from, to, className = '' }: { from: string; to: string; className?: string }) {
  const rtl = isUrduScript(from) && isUrduScript(to)
  const Arrow = rtl ? ArrowLeft : ArrowRight
  return (
    <span dir={rtl ? 'rtl' : 'ltr'} className={`inline-flex items-center gap-1.5 min-w-0 ${className}`}>
      <span className="truncate">{from}</span>
      <Arrow size={14} strokeWidth={2.25} className="shrink-0" style={{ color: 'var(--color-tr-text-muted)' }} />
      <span className="truncate">{to}</span>
    </span>
  )
}
