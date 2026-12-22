'use client'

import { useEffect, useRef, useState } from 'react'
import { RotateCw } from 'lucide-react'

const PULL_THRESHOLD = 72
// Rubber-band damping — a 200px drag of the finger only pulls the indicator
// down ~100px, same "it's resisting, not 1:1 dragging" feel iOS/Android's
// own native pull-to-refresh has, instead of the indicator following the
// finger exactly and feeling like it's being torn off the page.
const DAMPING = 0.5
const MAX_PULL = 110
// Real report, 2026-12-11: on a short page (scrollTop is 0 everywhere
// because there's nothing to scroll), a downward drag starting anywhere
// on screen armed the gesture -- "pulling down from anywhere refreshes
// instead of just the frozen header." Scroll position alone can't tell
// "at the top of real content" apart from "page too short to scroll" --
// this also requires the drag to actually start near the sticky header
// itself, never lower on the screen, regardless of scroll height.
const START_ZONE_PX = 140

// Real ask: "make this app like when we pull down it should refresh all the
// portal, admin and website" — mounted once in the root layout so it covers
// every surface, not duplicated per layout. A real network reload
// (window.location.reload()), not router.refresh() — the whole point is a
// guaranteed fresh copy of the current page, the same guarantee a pull-to-
// refresh gives on any native app, now that the service worker caches
// nothing this is simply what "reload" already gets you for free.
//
// Only engages from a touchstart where the relevant scroller is already at
// the very top, so it never fights an ordinary scroll gesture lower on the
// page — this is a document-level listener, not per-layout, so it works the
// same whether the current page scrolls via the <body> (most of public/
// admin/portal) or an inner container (modals/sheets with their own
// overflow-y-auto, e.g. the vehicle-registration review dialogs). The
// "relevant scroller" is found by walking up from the actual touch target
// to the nearest scrollable ancestor — checking document.scrollingElement
// alone is wrong whenever the touch lands inside one of those inner
// containers, since the document itself never moves in that case (its
// scrollTop stays 0 even while the modal content is scrolled down), which
// used to make every downward drag inside such a modal look like "already
// at the top" and get hijacked as a pull-to-refresh instead of scrolling.
function findScrollParent(node: Element | null): Element {
  let el = node
  while (el && el !== document.body && el !== document.documentElement) {
    const style = getComputedStyle(el)
    const canScrollY = style.overflowY === 'auto' || style.overflowY === 'scroll'
    if (canScrollY && el.scrollHeight > el.clientHeight) return el
    el = el.parentElement
  }
  return document.scrollingElement || document.documentElement
}

// Real ask, 2026-12-11: "first time there should be instructions to pull
// [the header] for refreshes... and this will display one time only" --
// localStorage rather than account state, since this is a one-off UI tip,
// not something that needs to sync across a user's devices or survive
// them being logged into two different accounts.
const HINT_KEY = 'dp_pull_refresh_hint_seen'

export function PullToRefresh() {
  const [pull, setPull] = useState(0)
  const [refreshing, setRefreshing] = useState(false)
  const [showHint, setShowHint] = useState(false)
  const startY = useRef<number | null>(null)
  const pulling = useRef(false)
  const scrollTarget = useRef<Element | null>(null)

  // Fix-list, 2026-12-22: this bar used to show on desktop too, where
  // there's no touch gesture to pull at all -- the hint made no sense
  // there. Same touch-capability check the gesture listener below
  // already uses, so the hint only ever shows where the gesture is
  // actually possible.
  useEffect(() => {
    if (!('ontouchstart' in window)) return
    try {
      if (!localStorage.getItem(HINT_KEY)) setShowHint(true)
    } catch { /* private window / blocked storage -- just skip the hint */ }
  }, [])

  const dismissHint = () => {
    setShowHint(false)
    try { localStorage.setItem(HINT_KEY, '1') } catch { /* nothing to persist to -- fine */ }
  }

  useEffect(() => {
    // No touch gestures to hook on desktop, and nothing to pull to refresh
    // in dev — Turbopack's own fast refresh already does this instantly.
    if (process.env.NODE_ENV !== 'production') return
    if (!('ontouchstart' in window)) return

    const onTouchStart = (e: TouchEvent) => {
      if (refreshing) return
      if (e.touches[0].clientY > START_ZONE_PX) { startY.current = null; return }
      const target = e.target instanceof Element ? e.target : null
      const scroller = findScrollParent(target)
      scrollTarget.current = scroller
      if (scroller.scrollTop > 0) { startY.current = null; return }
      startY.current = e.touches[0].clientY
      pulling.current = false
    }

    const onTouchMove = (e: TouchEvent) => {
      if (startY.current === null || refreshing) return
      const delta = e.touches[0].clientY - startY.current
      if (delta <= 0) { setPull(0); pulling.current = false; return }
      // Still at the top and actually pulling down, not just a stray touch.
      const scroller = scrollTarget.current || document.scrollingElement || document.documentElement
      if (scroller.scrollTop > 0) { startY.current = null; setPull(0); return }
      pulling.current = true
      // Prevent the native overscroll bounce from fighting this gesture —
      // only once we're sure this is a pull (delta > 0), so a normal tap or
      // an upward scroll starting at the top is never hijacked.
      e.preventDefault()
      setPull(Math.min(MAX_PULL, delta * DAMPING))
      if (showHint) dismissHint()
    }

    const onTouchEnd = () => {
      if (!pulling.current) { startY.current = null; return }
      pulling.current = false
      startY.current = null
      if (pull >= PULL_THRESHOLD) {
        setRefreshing(true)
        // A real network reload — not router.refresh() — so this is a
        // genuine fresh copy of the current page, not whatever the client
        // router still has cached in memory.
        window.location.reload()
      } else {
        setPull(0)
      }
    }

    document.addEventListener('touchstart', onTouchStart, { passive: true })
    document.addEventListener('touchmove', onTouchMove, { passive: false })
    document.addEventListener('touchend', onTouchEnd, { passive: true })
    document.addEventListener('touchcancel', onTouchEnd, { passive: true })
    return () => {
      document.removeEventListener('touchstart', onTouchStart)
      document.removeEventListener('touchmove', onTouchMove)
      document.removeEventListener('touchend', onTouchEnd)
      document.removeEventListener('touchcancel', onTouchEnd)
    }
    // pull is read inside onTouchEnd via closure — re-bind whenever it
    // changes so that read is never stale.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pull, refreshing, showHint])

  const progress = Math.min(1, pull / PULL_THRESHOLD)

  // Fix-list, 2026-12-22: the hint used to sit as its own persistent
  // top banner, visible on every page load until manually dismissed --
  // exactly the clutter the ask was to remove. It now only ever
  // appears alongside the real pull indicator, i.e. while the user is
  // actually mid-pull, the one moment the instruction is relevant; it
  // still self-dismisses (via onTouchMove's existing dismissHint()
  // call) the first time anyone actually pulls.
  return (
    <>
      {(pull > 0 || refreshing) && (
        <div
          className="fixed inset-x-0 top-0 z-[90] flex flex-col items-center pointer-events-none"
          style={{ paddingTop: 'env(safe-area-inset-top, 0px)' }}
          aria-hidden="true"
        >
          <div
            className="mt-2 w-9 h-9 rounded-full bg-white shadow-lg flex items-center justify-center transition-transform"
            style={{
              transform: `translateY(${refreshing ? 8 : pull - 36}px)`,
              opacity: refreshing ? 1 : progress,
            }}
          >
            <RotateCw
              size={18}
              className={refreshing ? 'text-dp-secondary animate-spin' : 'text-dp-secondary'}
              style={!refreshing ? { transform: `rotate(${progress * 360}deg)` } : undefined}
            />
          </div>
          {showHint && !refreshing && (
            <span className="mt-1 bg-[#1a1f2e] text-white text-[11px] font-sans rounded-full px-3 py-1 shadow-lg">
              صفحہ تازہ کرنے کے لیے اوپر سے نیچے کی طرف کھینچیں
            </span>
          )}
        </div>
      )}
    </>
  )
}
