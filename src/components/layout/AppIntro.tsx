'use client'

import { useEffect, useState } from 'react'
import Image from 'next/image'

// Real report: "very very laggy loading when I restart the app... black
// screen appears for few seconds then the front page appears with old
// urdu language style then after 1 second the new urdu fonts
// appearing." Root cause (this app's native shell, capacitor.config.ts):
// the Android app is a bare WebView pointed at the live production URL —
// no bundled copy of the site ships in the APK, so every cold start is
// a real, uncached network round trip (DNS+TLS+HTTP, a fresh server
// render, then JS hydration) before anything can paint. MainActivity.java
// also forces LOAD_NO_CACHE on the WebView (a deliberate fix for an
// earlier stale-content bug, not touched here), so even content-hashed
// JS/CSS/font files are re-fetched on every single cold start — none of
// that round-trip time can be removed without either bundling the site
// into the APK (loses the "ship a fix without a new APK release"
// property this shell is built around) or loosening the WebView/service-
// worker caching (each a real, considered incident-driven decision —
// see MainActivity.java and public/sw.js — that needs its own explicit
// go-ahead, not a silent change here).
//
// Round two, reported live after shipping the first version of this
// file: gating the overlay behind a Capacitor.isNativePlatform() check
// inside a useEffect meant the real page -- already present in the raw
// server HTML -- painted FIRST, and this overlay only caught up a
// moment later once hydration ran, flashing in on top of already-
// visible content for a few hundred ms before disappearing again.
// Visibility is no longer decided here in JS at all: globals.css's
// `html:not(.dp-native) .dp-app-intro { display: none }` is the real
// gate, driven by a blocking inline <script> in layout.tsx's <head>
// that runs during HTML parsing -- before <body> exists -- so this
// element is either genuinely covering the screen from the very first
// paint (native) or never rendered for so much as one frame (web). This
// component's own JS only drives the animation timeline, hides the
// native splash screen, and decides when to fade out.
const SEQUENCE_MS = 6000
const MAX_WAIT_MS = 10000
const NAME = 'Dhab Pari'
const CREDIT = 'Designed and developed by Rizwan Iqbal'
const NAME_START = 2.6
const NAME_CHAR_STEP = 0.07
const CREDIT_START = NAME_START + NAME.length * NAME_CHAR_STEP + 0.5
const CREDIT_CHAR_STEP = 0.035

function TypedText({ text, startDelay, charDelay, className, caret }: {
  text: string; startDelay: number; charDelay: number; className?: string; caret?: boolean
}) {
  return (
    <span className={className}>
      {text.split('').map((ch, i) => (
        <span key={i} className="dp-intro-char" style={{ animationDelay: `${startDelay + i * charDelay}s` }}>
          {ch === ' ' ? ' ' : ch}
        </span>
      ))}
      {caret && (
        <span
          className="dp-intro-char dp-intro-caret"
          style={{ animationDelay: `${startDelay + text.length * charDelay}s` }}
        >
          |
        </span>
      )}
    </span>
  )
}

export function AppIntro() {
  const [ready, setReady] = useState(false)
  const [removed, setRemoved] = useState(false)

  useEffect(() => {
    if (!document.documentElement.classList.contains('dp-native')) { setRemoved(true); return }

    let cancelled = false
    import('@capacitor/splash-screen').then(({ SplashScreen }) => SplashScreen.hide()).catch(() => {})

    const start = Date.now()
    const fontsReady = typeof document !== 'undefined' && 'fonts' in document ? document.fonts.ready : Promise.resolve()
    const timeout = new Promise<void>((resolve) => setTimeout(resolve, MAX_WAIT_MS))

    Promise.race([fontsReady, timeout]).then(() => {
      if (cancelled) return
      const elapsed = Date.now() - start
      const remaining = Math.max(0, SEQUENCE_MS - elapsed)
      setTimeout(() => { if (!cancelled) setReady(true) }, remaining)
    })

    return () => { cancelled = true }
  }, [])

  useEffect(() => {
    if (!ready) return
    const t = setTimeout(() => setRemoved(true), 550)
    return () => clearTimeout(t)
  }, [ready])

  if (removed) return null

  return (
    <div
      className={`dp-app-intro fixed inset-0 flex flex-col items-center justify-center overflow-hidden transition-opacity duration-500 ${ready ? 'opacity-0 pointer-events-none' : 'opacity-100'}`}
      style={{ zIndex: 9999, backgroundColor: '#0B3B2E' }}
      aria-hidden="true"
    >
      <div className="dp-intro-logo-anim relative w-28 h-28 rounded-full overflow-hidden ring-2 ring-white/15 shadow-2xl">
        <Image src="/icons/icon-512.png" alt="" width={112} height={112} className="w-full h-full object-cover" priority />
      </div>

      <div className="mt-6 text-center px-6">
        <TypedText
          text={NAME}
          startDelay={NAME_START}
          charDelay={NAME_CHAR_STEP}
          className="font-heading text-[32px] font-extrabold tracking-wide text-white"
        />
      </div>
      <div className="mt-3 text-center px-6">
        <TypedText
          text={CREDIT}
          startDelay={CREDIT_START}
          charDelay={CREDIT_CHAR_STEP}
          caret
          className="font-sans text-[13px] italic tracking-[0.04em] text-white/55"
        />
      </div>
    </div>
  )
}
