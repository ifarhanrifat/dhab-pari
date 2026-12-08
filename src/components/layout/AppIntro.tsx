'use client'

import { useEffect, useState } from 'react'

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
//
// Round three, reported live: the logo rendered as just an empty ring,
// no image inside it -- next/image for this one element was going
// through the /_next/image optimizer, a real server round trip, during
// the exact network-constrained cold-start window this component
// exists to cover; a plain <img> hitting the raw static file directly
// is what actually has to work here. Also reported: the overlay got
// stuck showing forever after the credit line finished typing. The
// readiness logic raced document.fonts.ready against a timeout --
// removed entirely now, since it's one more thing that can hang on a
// WebView with its own font-loading quirks, in favour of a single flat
// timer plus an unconditional hard-cap removal that fires no matter
// what else does or doesn't resolve. The hold after the credit line
// finishes and the final fade are both shortened too -- real ask: "the
// main website should urgently appear" right after Rizwan Iqbal's name
// is done typing, not linger.
//
// Two sequential full screens of typed text, real ask: "Village
// Community Portal / Dhab Pari" appears, holds, disappears -- THEN
// "Design and develop By / Rizwan Iqbal" appears the same way. Each
// stage fades in, holds while its own text types itself out letter by
// letter, then fades out -- entirely data-driven from the actual string
// lengths/char speeds below (not a guessed fixed duration), so the
// stage is never still fading out mid-type or sitting empty waiting on
// text that already finished.
const FADE = 0.35 // every fade-in/out transition, both stages
const HOLD = 0.3 // fully-typed, fully-visible pause before fading out
const GAP = 0.2 // dead air between one stage/the logo fully gone and the next starting

const LOGO_DURATION = 2.0

const SUBTITLE_1 = 'Village Community Portal'
const BRAND = 'Dhab Pari'
const SUBTITLE_2 = 'Design and develop By'
const CREDIT = 'Rizwan Iqbal'

const SUBTITLE_1_CHAR = 0.032
const BRAND_CHAR = 0.085
const SUBTITLE_2_CHAR = 0.038
const CREDIT_CHAR = 0.085

function buildStage(stageStart: number, line1: string, line1Char: number, line2: string, line2Char: number) {
  const fadeInEnd = stageStart + FADE
  const line1Start = fadeInEnd + 0.1
  const line1End = line1Start + line1.length * line1Char
  const line2Start = line1End + GAP
  const line2End = line2Start + line2.length * line2Char
  const fadeOutStart = line2End + HOLD
  const stageEnd = fadeOutStart + FADE
  return { stageStart, fadeOutStart, line1Start, line2Start, stageEnd }
}

const stageA = buildStage(LOGO_DURATION + GAP, SUBTITLE_1, SUBTITLE_1_CHAR, BRAND, BRAND_CHAR)
const stageB = buildStage(stageA.stageEnd + GAP, SUBTITLE_2, SUBTITLE_2_CHAR, CREDIT, CREDIT_CHAR)

const SUBTITLE_1_START = stageA.line1Start
const BRAND_START = stageA.line2Start
const SUBTITLE_2_START = stageB.line1Start
const CREDIT_START = stageB.line2Start
const SEQUENCE_MS = stageB.stageEnd * 1000
const HARD_CAP_MS = SEQUENCE_MS + 1500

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

function Stage({ fadeInAt, fadeOutAt, children }: { fadeInAt: number; fadeOutAt: number; children: React.ReactNode }) {
  return (
    <div
      className="dp-intro-stage absolute inset-0 flex flex-col items-center justify-center px-6 text-center"
      style={{ animationDelay: `${fadeInAt}s, ${fadeOutAt}s` }}
    >
      {children}
    </div>
  )
}

export function AppIntro() {
  const [ready, setReady] = useState(false)
  const [removed, setRemoved] = useState(false)

  useEffect(() => {
    if (!document.documentElement.classList.contains('dp-native')) { setRemoved(true); return }
    // Marked the instant we decide to show, not only once the animation
    // finishes — navigating away mid-animation (portal/admin/back to the
    // public site) must still count as "already shown this app open."
    try { sessionStorage.setItem('dp_intro_shown', '1') } catch {}

    import('@capacitor/splash-screen').then(({ SplashScreen }) => SplashScreen.hide()).catch(() => {})

    // One flat timer drives the normal handoff; a second, completely
    // independent one is the hard safety net — whatever may or may not
    // have gone wrong with the first, this one always fires and always
    // removes the overlay, which is the actual fix for "stuck on the
    // green screen forever."
    const readyTimer = setTimeout(() => setReady(true), SEQUENCE_MS)
    const hardCapTimer = setTimeout(() => setRemoved(true), HARD_CAP_MS)
    return () => { clearTimeout(readyTimer); clearTimeout(hardCapTimer) }
  }, [])

  useEffect(() => {
    if (!ready) return
    const t = setTimeout(() => setRemoved(true), 320)
    return () => clearTimeout(t)
  }, [ready])

  if (removed) return null

  return (
    <div
      className={`dp-app-intro fixed inset-0 flex flex-col items-center justify-center overflow-hidden transition-opacity duration-300 ${ready ? 'opacity-0 pointer-events-none' : 'opacity-100'}`}
      style={{ zIndex: 9999, backgroundColor: '#0B3B2E' }}
      aria-hidden="true"
    >
      <div className="dp-intro-logo-anim relative w-36 h-36 rounded-full overflow-hidden ring-2 ring-white/15 shadow-2xl">
        {/* Plain <img>, not next/image — next/image for this element
            went through the /_next/image optimizer (a real server round
            trip) during the exact cold-start window this component
            exists to cover, and reportedly never actually rendered.
            A direct request for the raw static file is what has to work
            here, no optimizer dependency. */}
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img src="/icons/icon-512.png" alt="" width={144} height={144} className="w-full h-full object-cover" />
      </div>

      <Stage fadeInAt={stageA.stageStart} fadeOutAt={stageA.fadeOutStart}>
        <TypedText
          text={SUBTITLE_1}
          startDelay={SUBTITLE_1_START}
          charDelay={SUBTITLE_1_CHAR}
          className="font-sans text-[18px] font-semibold uppercase tracking-[0.12em] text-white/70"
        />
        <div className="mt-3">
          <TypedText
            text={BRAND}
            startDelay={BRAND_START}
            charDelay={BRAND_CHAR}
            caret
            className="font-heading text-[52px] font-extrabold tracking-wide text-white"
          />
        </div>
      </Stage>

      <Stage fadeInAt={stageB.stageStart} fadeOutAt={stageB.fadeOutStart}>
        <TypedText
          text={SUBTITLE_2}
          startDelay={SUBTITLE_2_START}
          charDelay={SUBTITLE_2_CHAR}
          className="font-sans text-[16px] italic tracking-[0.06em] text-white/60"
        />
        <div className="mt-3">
          <TypedText
            text={CREDIT}
            startDelay={CREDIT_START}
            charDelay={CREDIT_CHAR}
            caret
            className="font-heading text-[40px] font-extrabold tracking-wide text-white"
          />
        </div>
      </Stage>
    </div>
  )
}
