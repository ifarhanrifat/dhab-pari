'use client'

import { useState, useEffect, useRef, Suspense } from 'react'
import { useSearchParams } from 'next/navigation'
import Link from 'next/link'
import { Eye, EyeOff, AlertTriangle, CheckCircle2 } from 'lucide-react'
import { useSite } from '@/components/layout/SiteProvider'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { savePasswordCredential } from '@/lib/savePasswordCredential'

const MIN_DELAY_MS = 1000
const MAX_DELAY_MS = 8000

function PortalLoginInner() {
  const { t, isUrdu } = useLocale()
  const site = useSite()
  // Real bug found 2026-10-08, device-verified on a Pixel 4a: this used
  // to read the x-tenant-id cookie and fetch the tenant's own name
  // itself, client-side, after mount, then append the literal word
  // "Committee" to it -- correct only for dhab-pari's own historical
  // name (stored without a committee suffix); every other tenant's name
  // already ends in "Committee" (e.g. "Dhab Khushal Welfare Committee"),
  // so this doubled up to "...Committee Committee". site.name is
  // resolved server-side before first paint (no first-load flash of the
  // wrong tenant, confirmed on-device) and is the short village name
  // ("Dhab Khushal") — real ask, 2026-10-09: the top of every page
  // (here, the header, the admin login) should read just the village
  // name, not the full committee name.
  const committeeLabel = site.name
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [showPw, setShowPw] = useState(false)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const [lockedUntil, setLockedUntil] = useState(0)
  const [countdown, setCountdown] = useState(0)
  const [failCount, setFailCount] = useState(0)
  const [delayLeft, setDelayLeft] = useState(0)
  const [loginConfirm, setLoginConfirm] = useState<{ full_name: string; role: string | null } | null>(null)
  const timerRef = useRef<ReturnType<typeof setInterval> | null>(null)
  const searchParams = useSearchParams()
  // Only ever follow a same-origin relative path — a bare `next` value
  // from the URL is untrusted input, and honoring an absolute or
  // protocol-relative URL here would turn "log in, then continue where
  // you were" into an open redirect. Callers pass either a /portal path
  // (Join Academy) or a public page they came from (Volunteer/Announce
  // Pledge on /projects/[id]) — both are just "starts with a single /".
  const next = searchParams.get('next')
  // H10, overnight order Dec 28: '//evil.com' was already blocked, but
  // '/\evil.com' wasn't -- some browsers normalize a leading backslash
  // to a forward slash in a URL path, turning this back into the exact
  // protocol-relative redirect the '//' check exists to stop. Reject
  // any backslash anywhere in next, not just a leading one.
  const safeNext = next && next.startsWith('/') && !next.startsWith('//') && !next.includes('\\') ? next : '/portal'
  // P26, 2026-12-24: a bus-staff invite landing here (via the proxy's
  // auth gate, which now preserves `next` -- see src/proxy.ts) used to
  // read "Donor & Consumer Portal", a donor/civic-page title that means
  // nothing to them. Fleet staff only, originally -- F, Dec 27 fix
  // order: a rider arriving from /transport to book a ticket hit the
  // exact same wrong heading, since that `next` never starts with
  // /portal/fleet. Widened to every mobility/transport entry point
  // (same route set my-vehicle/fleet/drive/marketplace already treat as
  // one shell in portal/(dashboard)/layout.tsx's isMobilityRoute, plus
  // the pre-login /transport search page). Donor/civic visitors (no
  // `next`, or any other `next`) keep the exact title they've always
  // had.
  // B7, Dec 29 fix order: the Dec 27 widening above correctly stopped
  // riders from seeing the donor/civic title, but it pointed every
  // mobility entry point at p.fleetPortalTitle ("Fleet Login") --
  // right for actual fleet staff (/portal/fleet, /portal/drive,
  // /portal/my-vehicle), confusing for a rider who just wants to book
  // a seat and never touches fleet management. Split the rider-facing
  // paths (/transport, /portal/marketplace) into their own title.
  // Round 7, item 20: "فلیٹ لاگ ان" ("Fleet Login") read as a separate,
  // unfamiliar portal to fleet staff signing in on a shared/staff
  // device -- same sign-in form and account as everyone else. Dropped
  // the fleet-bound branch entirely; fleet staff now get the one
  // ordinary p.portalTitle ("Sign in") every donor/civic visitor sees.
  const isRiderBound = safeNext.startsWith('/portal/marketplace') || safeNext.startsWith('/transport')

  useEffect(() => {
    if (lockedUntil === 0) return
    const tick = () => {
      const left = Math.max(0, Math.ceil((lockedUntil - Date.now()) / 1000))
      setCountdown(left)
      if (left === 0) setLockedUntil(0)
    }
    tick()
    timerRef.current = setInterval(tick, 1000)
    return () => clearInterval(timerRef.current!)
  }, [lockedUntil])

  useEffect(() => {
    if (delayLeft <= 0) return
    const t = setInterval(() => {
      setDelayLeft((d) => { if (d <= 1) { clearInterval(t); return 0 }; return d - 1 })
    }, 1000)
    return () => clearInterval(t)
  }, [delayLeft])

  const isLocked = lockedUntil > Date.now()
  const isThrottled = delayLeft > 0

  // portal_users has no single role column — a fleet owner/driver/
  // accountant/etc. role (if any) comes from the fleets/fleet_staff
  // lookup the login route already did; anyone else is just a resident.
  const roleLabel = (role: string | null) => (role ? t(`mv.role.${role}`, role) : t('uv.residentLabel'))

  const handleLogin = async (e: React.FormEvent) => {
    e.preventDefault()
    if (isLocked || isThrottled || loading) return
    setError('')
    setLoading(true)

    try {
      const res = await fetch('/api/portal/login', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ username: username.trim(), password }), credentials: 'same-origin',
      })
      const data = await res.json()

      if (res.ok) {
        setFailCount(0)
        // Awaited, not fire-and-forget: window.location.href below tears
        // down the page immediately, which would otherwise abort this
        // async call (and any native "save password?" prompt it triggers)
        // before it had a chance to run.
        await savePasswordCredential(username.trim(), password)
        // Round 7, item 19: the dashboard's fleet-role redirect should
        // only fire right after sign-in, not on every later visit to
        // /portal -- this flag is the signal that a redirect is due;
        // the dashboard clears it the moment it checks, so navigating
        // back to /portal later in the same session renders normally.
        try { sessionStorage.setItem('dp_portal_landing_redirect_pending', '1') } catch { /* private mode, ignore */ }
        // Brief "is this the right account" confirmation before the hard
        // navigation below — real ask, 2026-12-23: shared-device counters
        // mean more than one portal account can be logging in from the
        // same phone, so showing who just signed in (and their role, if
        // any) for a moment before continuing is worth the short delay.
        setLoginConfirm({ full_name: data.full_name ?? username.trim(), role: data.role ?? null })
        // Real bug, found 2026-12-22: router.push + router.refresh only
        // re-renders server components -- the browser's Supabase client
        // (src/lib/supabase/client.ts) is a module-level singleton that
        // caches its session in memory once initialized, and nothing
        // tells it to re-read the cookie this login's /api/portal/login
        // call just changed server-side. In a long-lived app session
        // that switches between accounts (portal <-> admin, or a
        // different portal account) without ever fully restarting, every
        // client-side query kept running as whichever session was
        // cached first. A hard navigation forces the whole page -- and
        // that singleton -- to re-initialize from the now-current cookie.
        setTimeout(() => { window.location.href = safeNext }, 900)
        return
      }
      if (res.status === 429 && data.retryAfter) {
        setLockedUntil(Date.now() + data.retryAfter * 1000)
        setError(data.error ?? t('p.tooManyAttempts'))
        setLoading(false)
        return
      }
      const newFail = failCount + 1
      setFailCount(newFail)
      setError(data.error ?? t('p.invalidCredentials'))
      if (newFail >= 2) setDelayLeft(Math.ceil(Math.min(MIN_DELAY_MS * Math.pow(2, newFail - 2), MAX_DELAY_MS) / 1000))
      if (data.retryAfter > 0) setLockedUntil(Date.now() + data.retryAfter * 1000)
    } catch {
      setError(t('p.networkErrorRetry'))
    }
    setLoading(false)
  }

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="min-h-screen bg-dp2-surface flex flex-col items-center justify-center px-4 py-10" style={{ paddingTop: 'calc(env(safe-area-inset-top, 0px) + 40px)' }}>
      <div className="mb-8 flex flex-col items-center text-center">
        {/* Dec 28 design order, D2.4: "logo" — this used to be a generic
            HeartHandshake icon on a hardcoded green gradient, unrelated
            to the signed-out visitor's actual tenant. Same logo-circle
            PortalHeader already renders once signed in (site.logoUrl,
            falling back to the tenant name's first letter on
            dp2-gold), so the brand is consistent across the sign-in
            boundary instead of changing the moment you log in. */}
        <div className="relative w-14 h-14 rounded-full overflow-hidden flex items-center justify-center bg-dp2-gold shadow-[0_0_0_2px_rgba(212,175,55,.5)] mb-4">
          {site.logoUrl ? (
            // eslint-disable-next-line @next/next/no-img-element
            <img src={site.logoUrl} alt="" className="absolute inset-0 w-full h-full object-cover" />
          ) : (
            <span className="font-urdu font-bold text-[22px] text-[#033a22]">{(isUrdu ? site.nameUrdu : site.name).charAt(0)}</span>
          )}
        </div>
        <h1 className="font-heading text-[22px] sm:text-[26px] font-bold text-dp2-primary">{t(isRiderBound ? 'p.riderPortalTitle' : 'p.portalTitle')}</h1>
        <p className="font-sans text-[15px] text-slate-500 mt-1">{committeeLabel}</p>
      </div>

      <div className="bg-white rounded-2xl border border-dp2-card-border p-6 md:p-8 w-full max-w-sm shadow-[0_4px_8px_rgba(0,0,0,.06)]">
        <form onSubmit={handleLogin} className="space-y-5">
          <div>
            <label htmlFor="username" className="block text-[14px] font-bold text-slate-500 mb-2 tracking-[0.06em] uppercase font-sans">{t('w.username')}</label>
            <input id="username" type="text" value={username} onChange={(e) => setUsername(e.target.value)} required
              autoComplete="username" disabled={isLocked || loading}
              className="w-full px-4 py-3 bg-white border-2 border-dp2-card-border rounded-xl focus:border-dp2-primary-dark focus:ring-0 transition-all text-[17px] font-sans disabled:opacity-50"
              placeholder={t('p.yourUsername', 'Your username')} />
          </div>
          <div>
            <label htmlFor="password" className="block text-[14px] font-bold text-slate-500 mb-2 tracking-[0.06em] uppercase font-sans">{t('w.password')}</label>
            <div className="relative">
              <input id="password" type={showPw ? 'text' : 'password'} value={password} onChange={(e) => setPassword(e.target.value)} required
                autoComplete="current-password" disabled={isLocked || loading}
                className="w-full px-4 py-3 pe-12 bg-white border-2 border-dp2-card-border rounded-xl focus:border-dp2-primary-dark focus:ring-0 transition-all text-[17px] font-sans disabled:opacity-50"
                placeholder={t('p.yourPassword', 'Your password')} />
              <button type="button" onClick={() => setShowPw((v) => !v)} className="absolute end-3 top-1/2 -translate-y-1/2 text-slate-500 cursor-pointer p-1" tabIndex={-1}>
                {showPw ? <EyeOff size={18} /> : <Eye size={18} />}
              </button>
            </div>
            <div className="flex items-center justify-between mt-1.5 gap-3">
              <Link href="/portal/forgot-username" className="font-sans text-[13.5px] font-semibold text-dp2-primary-dark hover:underline">{t('p.forgotUsername')}</Link>
              <Link href="/portal/forgot-password" className="font-sans text-[13.5px] font-semibold text-dp2-primary-dark hover:underline">{t('p.forgotPassword')}</Link>
            </div>
          </div>

          {error && !isLocked && (
            <div className="bg-red-50 text-red-800 px-4 py-3 rounded-xl text-[15px] font-sans flex items-start gap-2">
              <AlertTriangle size={16} className="shrink-0 mt-0.5" />
              <span>{error}</span>
            </div>
          )}

          {loginConfirm ? (
            <button type="button" disabled
              className="w-full bg-emerald-50 text-emerald-800 border-2 border-emerald-200 py-3 rounded-xl font-sans font-semibold text-[15px] flex items-center justify-center gap-2">
              <CheckCircle2 size={18} className="text-emerald-600 shrink-0" />
              <span className="truncate">{loginConfirm.full_name} · {roleLabel(loginConfirm.role)}</span>
            </button>
          ) : (
            <button type="submit" disabled={isLocked || isThrottled || loading}
              className="w-full bg-dp2-primary-dark text-white py-3 rounded-xl font-sans font-semibold text-[17px] hover:brightness-110 transition-all disabled:opacity-50 flex items-center justify-center gap-2">
              {isLocked ? t('p.lockedWait', 'Locked — wait {time}').replace('{time}', `${Math.floor(countdown / 60)}:${String(countdown % 60).padStart(2, '0')}`)
                : isThrottled ? t('p.waitSeconds', 'Wait {n}s...').replace('{n}', String(delayLeft))
                : loading ? t('p.loggingIn', 'Logging in...') : t('p.logIn', 'Log In')}
            </button>
          )}
        </form>

        <p className="text-center font-sans text-[15px] text-slate-500 mt-6">
          {t('p.newHere')} <Link href="/portal/signup" className="text-dp2-primary-dark font-semibold hover:underline">{t('p.createAnAccount')}</Link>
        </p>
      </div>
    </div>
  )
}

export default function PortalLoginPage() {
  return (
    <Suspense fallback={null}>
      <PortalLoginInner />
    </Suspense>
  )
}
