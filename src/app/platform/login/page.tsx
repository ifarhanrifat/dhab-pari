'use client'

import { useState, useEffect, useRef } from 'react'
import { Eye, EyeOff, Building2, Lock, AlertTriangle, CheckCircle2 } from 'lucide-react'
import { SITE } from '@/lib/constants'

const MIN_DELAY_MS = 1000
const MAX_DELAY_MS = 8000

export default function PlatformLoginPage() {
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [showPw, setShowPw] = useState(false)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const [lockedUntil, setLockedUntil] = useState(0)
  const [countdown, setCountdown] = useState(0)
  const [failCount, setFailCount] = useState(0)
  const [delayLeft, setDelayLeft] = useState(0)
  const [loginConfirm, setLoginConfirm] = useState<{ full_name: string } | null>(null)
  const timerRef = useRef<ReturnType<typeof setInterval> | null>(null)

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
      setDelayLeft((d) => {
        if (d <= 1) { clearInterval(t); return 0 }
        return d - 1
      })
    }, 1000)
    return () => clearInterval(t)
  }, [delayLeft])

  const isLocked = lockedUntil > Date.now()
  const isThrottled = delayLeft > 0

  const handleLogin = async (e: React.FormEvent) => {
    e.preventDefault()
    if (isLocked || isThrottled || loading) return

    setError('')
    setLoading(true)

    try {
      const res = await fetch('/api/platform/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email: email.trim().toLowerCase(), password }),
        credentials: 'same-origin',
      })

      const data = await res.json()

      if (res.ok) {
        setFailCount(0)
        // Brief "is this the right account" confirmation before the hard
        // navigation below — same ask as admin/login and portal/login's
        // identical fix, 2026-12-23.
        setLoginConfirm({ full_name: data.full_name ?? email.trim() })
        // See admin/login and portal/login's identical fix, 2026-12-22:
        // a soft client-side navigation never tells the browser's
        // module-singleton Supabase client (src/lib/supabase/client.ts)
        // to re-read the cookie this login just changed server-side. A
        // hard navigation forces it to re-initialize from the current one.
        setTimeout(() => { window.location.href = '/platform' }, 900)
        return
      }

      if (res.status === 429 && data.retryAfter) {
        setLockedUntil(Date.now() + data.retryAfter * 1000)
        setError(data.error ?? 'Too many attempts. You are temporarily locked out.')
        setLoading(false)
        return
      }

      const newFail = failCount + 1
      setFailCount(newFail)
      setError(data.error ?? 'Invalid credentials.')

      if (newFail >= 2) {
        const delay = Math.min(MIN_DELAY_MS * Math.pow(2, newFail - 2), MAX_DELAY_MS)
        setDelayLeft(Math.ceil(delay / 1000))
      }
      if (data.retryAfter > 0) {
        setLockedUntil(Date.now() + data.retryAfter * 1000)
      }
    } catch {
      setError('Network error. Please check your connection and try again.')
    }

    setLoading(false)
  }

  return (
    <div className="min-h-screen bg-[#1a1f2e] flex flex-col">
      <header className="bg-[#111522] w-full px-6 py-4">
        <div className="max-w-[1200px] mx-auto flex items-center gap-3">
          <div className="w-9 h-9 rounded-full bg-white/10 flex items-center justify-center">
            <Building2 size={18} className="text-white" />
          </div>
          <div>
            <h1 className="font-heading text-[24px] font-bold leading-[32px] text-white">
              {SITE.name} Platform
            </h1>
            <p className="text-white/50 text-[12px] font-sans">
              Cross-tenant operator console
            </p>
          </div>
        </div>
      </header>

      <div className="flex-1 flex items-center justify-center px-4 py-12">
        <div className="w-full max-w-[420px] bg-white rounded-lg p-6 md:p-8 shadow-lg">
          <div className="text-center mb-8">
            <div className="inline-flex items-center justify-center w-12 h-12 bg-[#1a1f2e] rounded-full mb-3">
              <Lock size={22} className="text-white" />
            </div>
            <h2 className="font-heading text-[24px] font-bold text-[#1a1f2e] mb-1">
              Platform Admin
            </h2>
            <p className="text-dp-on-surface-variant text-[13px] font-sans">
              Restricted to platform operators only
            </p>
          </div>

          {isLocked && (
            <div className="mb-6 bg-red-50 border border-red-200 rounded-lg px-4 py-3 flex items-start gap-3">
              <AlertTriangle size={18} className="text-red-600 shrink-0 mt-0.5" />
              <div>
                <p className="font-sans text-[14px] font-bold text-red-700">Account locked</p>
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
            <div>
              <label htmlFor="email" className="block text-[13px] font-bold text-dp-on-surface-variant mb-2 tracking-[0.06em] uppercase font-sans">
                Email
              </label>
              <input
                id="email"
                type="email"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                required
                autoComplete="username"
                disabled={isLocked || loading}
                className="w-full px-4 py-3 bg-white border-2 border-dp-outline-variant rounded-lg focus:border-[#1a1f2e] focus:ring-0 transition-all text-[16px] font-sans text-dp-on-surface disabled:opacity-50 disabled:cursor-not-allowed"
                placeholder="you@platform.com"
              />
            </div>

            <div>
              <label htmlFor="password" className="block text-[13px] font-bold text-dp-on-surface-variant mb-2 tracking-[0.06em] uppercase font-sans">
                Password
              </label>
              <div className="relative">
                <input
                  id="password"
                  type={showPw ? 'text' : 'password'}
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  required
                  autoComplete="current-password"
                  disabled={isLocked || loading}
                  className="w-full px-4 py-3 pe-12 bg-white border-2 border-dp-outline-variant rounded-lg focus:border-[#1a1f2e] focus:ring-0 transition-all text-[16px] font-sans text-dp-on-surface disabled:opacity-50 disabled:cursor-not-allowed"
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

            {error && !isLocked && (
              <div className="bg-dp-error-container text-dp-on-error-container px-4 py-3 rounded-lg text-[14px] font-sans flex items-start gap-2">
                <AlertTriangle size={16} className="shrink-0 mt-0.5" />
                <span>{error}</span>
              </div>
            )}

            {loginConfirm ? (
              <button type="button" disabled
                className="w-full bg-emerald-50 text-emerald-800 border-2 border-emerald-200 py-3 rounded-lg font-sans font-semibold text-[15px] flex items-center justify-center gap-2"
              >
                <CheckCircle2 size={18} className="text-emerald-600 shrink-0" />
                <span className="truncate">{loginConfirm.full_name} · Platform Admin</span>
              </button>
            ) : (
              <button
                type="submit"
                disabled={isLocked || isThrottled || loading}
                className="w-full bg-[#1a1f2e] text-white py-3 rounded-lg font-sans font-semibold text-[16px] hover:bg-[#111522] transition-all disabled:opacity-50 disabled:cursor-not-allowed flex items-center justify-center gap-2"
              >
                {isLocked
                  ? `Locked — wait ${Math.floor(countdown / 60)}:${String(countdown % 60).padStart(2, '0')}`
                  : isThrottled
                  ? `Please wait ${delayLeft}s...`
                  : loading
                  ? 'Signing in...'
                  : 'Sign In'}
              </button>
            )}
          </form>

          {failCount >= 2 && !isLocked && (
            <p className="text-center font-sans text-[12px] text-dp-error mt-4">
              {5 - failCount <= 0
                ? 'You have been locked out.'
                : `Warning: ${5 - failCount} attempt${5 - failCount === 1 ? '' : 's'} left before lockout.`}
            </p>
          )}
        </div>
      </div>

      <div className="text-center py-4 text-white/40 text-[12px] font-sans">
        © {new Date().getFullYear()} {SITE.fullName} — All access is logged
      </div>
    </div>
  )
}
