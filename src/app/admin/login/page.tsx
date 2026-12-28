'use client'

import { useState, useEffect, useRef, Suspense } from 'react'
import { useSearchParams } from 'next/navigation'
import Link from 'next/link'
import { Eye, EyeOff, ShieldAlert, Lock, AlertTriangle, CheckCircle2 } from 'lucide-react'
import { useSite } from '@/components/layout/SiteProvider'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { savePasswordCredential } from '@/lib/savePasswordCredential'

const MIN_DELAY_MS = 1000   // 1 s after first failure, doubles each time
const MAX_DELAY_MS = 8000   // cap at 8 s

export default function AdminLoginPage() {
  return (
    <Suspense fallback={null}>
      <AdminLoginForm />
    </Suspense>
  )
}

function AdminLoginForm() {
  const { t } = useLocale()
  const searchParams = useSearchParams()
  // H10, overnight order Dec 28: /admin/* redirects to login now carry
  // next= (src/proxy.ts), but this page always hard-navigated to the
  // bare dashboard regardless -- same same-site-only validation as
  // portal/login's own safeNext.
  const next = searchParams.get('next')
  const safeNext = next && next.startsWith('/') && !next.startsWith('//') && !next.includes('\\') ? next : '/admin'
  // Real bug found 2026-10-08, device-verified on a Pixel 4a: this used
  // to read the x-tenant-id cookie and fetch the tenant's name itself,
  // client-side, after mount. On a cold first visit (no cookie read yet
  // by the time this effect ran) it showed dhab-pari's name regardless of
  // subdomain -- site is resolved server-side before first paint, so
  // there's no flash and no separate fetch needed.
  const site = useSite()
  const tenantName = site.name
  const [email, setEmail]       = useState('')
  const [password, setPassword] = useState('')
  const [showPw, setShowPw]     = useState(false)
  const [error, setError]       = useState('')
  const [loading, setLoading]   = useState(false)
  const [lockedUntil, setLockedUntil] = useState(0)    // epoch ms
  const [countdown, setCountdown]     = useState(0)    // seconds remaining
  const [failCount, setFailCount]     = useState(0)
  const [delayLeft, setDelayLeft]     = useState(0)    // cooldown between retries
  const [loginConfirm, setLoginConfirm] = useState<{ full_name: string; role: string | null } | null>(null)
  const timerRef = useRef<ReturnType<typeof setInterval> | null>(null)

  const roleLabelKey: Record<string, string> = {
    super_admin: 'us.roleSuperAdmin', admin: 'us.roleAdmin', accountant: 'us.roleAccountant',
    water_accountant: 'us.roleWaterAccountant', donor_accountant: 'us.roleDonorAccountant',
    marketplace_accountant: 'us.roleMarketplaceAccountant', publisher: 'us.rolePublisher', viewer: 'us.viewer',
  }
  const roleLabel = (role: string | null) => (role ? t(roleLabelKey[role] ?? role, role) : '')

  // Countdown for server-side lockout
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

  // Progressive delay countdown between attempts
  useEffect(() => {
    if (delayLeft <= 0) return
    const t = setInterval(() => {
      setDelayLeft((d) => {
        if (d <= 1) { clearInterval(t); return 0 }
        return d - 1
      })
    }, 1000)
    return () => clearInterval(t)
  }, [delayLeft])

  const isLocked   = lockedUntil > Date.now()
  const isThrottled = delayLeft > 0

  const handleLogin = async (e: React.FormEvent) => {
    e.preventDefault()
    if (isLocked || isThrottled || loading) return

    setError('')
    setLoading(true)

    try {
      const res = await fetch('/api/admin/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email: email.trim().toLowerCase(), password }),
        credentials: 'same-origin',
      })

      const data = await res.json()

      if (res.ok) {
        setFailCount(0)
        // Awaited, not fire-and-forget: window.location.href below tears
        // down the page immediately, which would otherwise abort this
        // async call (and any native "save password?" prompt it triggers)
        // before it had a chance to run.
        await savePasswordCredential(email.trim().toLowerCase(), password)
        // Brief "is this the right account" confirmation before the hard
        // navigation below — same ask as portal/login's identical fix,
        // 2026-12-23: shared office computers mean more than one staff
        // account can be logging in from the same browser.
        setLoginConfirm({ full_name: data.full_name ?? email.trim(), role: data.role ?? null })
        // Real bug, found 2026-12-22: router.push + router.refresh only
        // re-renders server components -- the browser's Supabase client
        // (src/lib/supabase/client.ts) is a module-level singleton that
        // caches its session in memory once initialized, and nothing
        // tells it to re-read the cookie this login's /api/admin/login
        // call just changed server-side. In a long-lived app session
        // that switches accounts (e.g. a portal login, then an admin
        // login, without the app ever fully restarting) every
        // client-side query kept running as whichever session was
        // cached first -- confirmed live: logging into admin@dhabpari.com
        // rendered the dashboard as a stale portal session instead.
        // A hard navigation forces the whole page -- and that singleton
        // -- to re-initialize from the now-current cookie.
        setTimeout(() => { window.location.href = safeNext }, 900)
        return
      }

      // Server-side lockout
      if (res.status === 429 && data.retryAfter) {
        setLockedUntil(Date.now() + data.retryAfter * 1000)
        setError(data.error ?? 'Too many attempts. You are temporarily locked out.')
        setLoading(false)
        return
      }

      // Normal failure — apply progressive client-side delay
      const newFail = failCount + 1
      setFailCount(newFail)
      setError(data.error ?? 'Invalid credentials.')

      if (newFail >= 2) {
        const delay = Math.min(MIN_DELAY_MS * Math.pow(2, newFail - 2), MAX_DELAY_MS)
        setDelayLeft(Math.ceil(delay / 1000))
      }

      // If server says near lockout, pre-empt
      if (data.retryAfter > 0) {
        setLockedUntil(Date.now() + data.retryAfter * 1000)
      }
    } catch {
      setError('Network error. Please check your connection and try again.')
    }

    setLoading(false)
  }

  return (
    <div className="min-h-screen bg-[#E1F5EE] flex flex-col">
      {/* Header */}
      <header className="bg-dp-primary w-full px-6 py-4" style={{ paddingTop: 'calc(env(safe-area-inset-top, 0px) + 16px)' }}>
        <div className="max-w-[1200px] mx-auto flex items-center gap-3">
          <div className="w-9 h-9 rounded-full bg-white/10 flex items-center justify-center">
            <Lock size={18} className="text-white" />
          </div>
          <div>
            <h1 className="font-heading text-[24px] font-bold leading-[32px] text-white">
              {tenantName}
            </h1>
            <p className="text-white/60 text-[12px] font-sans">
              {t('y.restrictedAccess')}
            </p>
          </div>
        </div>
      </header>

      {/* Login Card — top-aligned (real ask, 2026-12-07: the old
          items-center/justify-center stretched this to fill the whole
          remaining viewport height, so on a real phone the card sat
          vertically centered with a huge dead gap above it, reading as
          if the page "hides" its content below the fold instead of
          showing the form right under the header). */}
      <div className="flex-1 flex items-start justify-center px-4 pt-8 pb-12">
        <div className="w-full max-w-[420px] bg-white border border-dp-outline-variant rounded-lg p-6 md:p-8 shadow-sm">
          <div className="text-center mb-8">
            <div className="inline-flex items-center justify-center w-12 h-12 bg-dp-primary-container rounded-full mb-3">
              <ShieldAlert size={22} className="text-dp-on-primary-container" />
            </div>
            <h2 className="font-heading text-[24px] font-bold text-dp-primary mb-1">
              {t('y.adminLogin')}
            </h2>
            <p className="text-dp-on-surface-variant text-[13px] font-sans">
              {t('y.authorisedOnly')}
            </p>
          </div>

          {/* Server lockout banner */}
          {isLocked && (
            <div className="mb-6 bg-red-50 border border-red-200 rounded-lg px-4 py-3 flex items-start gap-3">
              <AlertTriangle size={18} className="text-red-600 shrink-0 mt-0.5" />
              <div>
                <p className="font-sans text-[14px] font-bold text-red-700">{t('y.accountLocked')}</p>
                <p className="font-sans text-[13px] text-red-600 mt-0.5">
                  Too many failed attempts. Try again in{' '}
                  <span className="font-bold tabular-nums">
                    {Math.floor(countdown / 60)}:{String(countdown % 60).padStart(2, '0')}
                  </span>
                </p>
              </div>
            </div>
          )}

          <form onSubmit={handleLogin} className="space-y-5">
            {/* Email */}
            <div>
              <label
                htmlFor="email"
                className="block text-[13px] font-bold text-dp-on-surface-variant mb-2 tracking-[0.06em] uppercase font-sans"
              >
                {t('a.email')}
              </label>
              <input
                id="email"
                type="email"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                required
                autoComplete="username"
                disabled={isLocked || loading}
                className="w-full px-4 py-3 bg-white border-2 border-dp-outline-variant rounded-lg focus:border-dp-secondary focus:ring-0 transition-all text-[16px] font-sans text-dp-on-surface disabled:opacity-50 disabled:cursor-not-allowed"
                placeholder="admin@dhabpari.com"
              />
            </div>

            {/* Password */}
            <div>
              <div className="flex items-center justify-between mb-2">
                <label
                  htmlFor="password"
                  className="block text-[13px] font-bold text-dp-on-surface-variant tracking-[0.06em] uppercase font-sans"
                >
                  {t('w.password')}
                </label>
                <Link href="/admin/forgot-password" className="font-sans text-[12.5px] font-semibold text-dp-secondary hover:underline">
                  {t('y.forgotPassword')}
                </Link>
              </div>
              <div className="relative">
                <input
                  id="password"
                  type={showPw ? 'text' : 'password'}
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  required
                  autoComplete="current-password"
                  disabled={isLocked || loading}
                  className="w-full px-4 py-3 pe-12 bg-white border-2 border-dp-outline-variant rounded-lg focus:border-dp-secondary focus:ring-0 transition-all text-[16px] font-sans text-dp-on-surface disabled:opacity-50 disabled:cursor-not-allowed"
                  placeholder="Your password"
                />
                <button
                  type="button"
                  onClick={() => setShowPw((v) => !v)}
                  className="absolute right-3 top-1/2 -translate-y-1/2 text-dp-on-surface-variant hover:text-dp-on-surface cursor-pointer p-1"
                  tabIndex={-1}
                  aria-label={showPw ? 'Hide password' : 'Show password'}
                >
                  {showPw ? <EyeOff size={18} /> : <Eye size={18} />}
                </button>
              </div>
            </div>

            {/* Error */}
            {error && !isLocked && (
              <div className="bg-dp-error-container text-dp-on-error-container px-4 py-3 rounded-lg text-[14px] font-sans flex items-start gap-2">
                <AlertTriangle size={16} className="shrink-0 mt-0.5" />
                <span>{error}</span>
              </div>
            )}

            {/* Submit */}
            {loginConfirm ? (
              <button type="button" disabled
                className="w-full bg-emerald-50 text-emerald-800 border-2 border-emerald-200 py-3 rounded-lg font-sans font-semibold text-[15px] flex items-center justify-center gap-2"
              >
                <CheckCircle2 size={18} className="text-emerald-600 shrink-0" />
                <span className="truncate">{loginConfirm.full_name}{loginConfirm.role ? ` · ${roleLabel(loginConfirm.role)}` : ''}</span>
              </button>
            ) : (
              <button
                type="submit"
                disabled={isLocked || isThrottled || loading}
                className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans font-semibold text-[16px] hover:bg-dp-primary transition-all disabled:opacity-50 disabled:cursor-not-allowed flex items-center justify-center gap-2"
              >
                {isLocked
                  ? t('p.lockedWait', 'Locked — wait {time}').replace('{time}', `${Math.floor(countdown / 60)}:${String(countdown % 60).padStart(2, '0')}`)
                  : isThrottled
                  ? t('a.pleaseWaitSeconds', 'Please wait {n}s...').replace('{n}', String(delayLeft))
                  : loading
                  ? t('a.signingIn', 'Signing in...')
                  : t('a.signIn', 'Sign In')}
              </button>
            )}
          </form>

          {/* Attempt warning */}
          {failCount >= 2 && !isLocked && (
            <p className="text-center font-sans text-[12px] text-dp-error mt-4">
              {5 - failCount <= 0
                ? 'You have been locked out.'
                : `Warning: ${5 - failCount} attempt${5 - failCount === 1 ? '' : 's'} left before lockout.`}
            </p>
          )}

          <p className="text-center font-sans text-[13px] text-dp-on-surface-variant mt-5">
            {t('y.lookingForPortalLogin')} <Link href="/portal/login" className="text-dp-secondary font-semibold hover:underline">{t('y.portalLoginLink')}</Link>
          </p>
        </div>
      </div>

      {/* Footer */}
      <div className="text-center py-4 text-dp-on-surface-variant text-[12px] font-sans">
        © {new Date().getFullYear()} {tenantName} — All access is logged
      </div>
    </div>
  )
}
