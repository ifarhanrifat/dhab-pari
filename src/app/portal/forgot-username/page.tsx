'use client'

import { useState } from 'react'
import Link from 'next/link'
import { ArrowLeft, Smartphone, CheckCircle, AlertTriangle } from 'lucide-react'
import { useSite } from '@/components/layout/SiteProvider'
import { useLocale } from '@/lib/i18n/LocaleProvider'

// New self-service flow, 2026-12-10: real report -- "forgot password"
// existed, nothing helped someone who forgot the username itself. Asks
// for mobile (guaranteed on file) rather than email (optional) since
// that's what a villager actually remembers; the generic response below
// never confirms whether a number is registered, matching
// forgot-password's own reasoning, but is honest that a missing email
// on file means contacting the committee office instead.
export default function PortalForgotUsernamePage() {
  const { t, isUrdu } = useLocale()
  const site = useSite()
  const [mobile, setMobile] = useState('')
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState('')
  const [done, setDone] = useState(false)

  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    setError('')
    setLoading(true)
    try {
      const res = await fetch('/api/portal/forgot-username', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ mobile: mobile.trim() }),
      })
      const data = await res.json()
      if (!res.ok) { setError(data.error ?? t('p.networkErrorRetry')); setLoading(false); return }
      setDone(true)
    } catch {
      setError(t('p.networkErrorRetry'))
    }
    setLoading(false)
  }

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="min-h-screen bg-[#E1F5EE] flex flex-col items-center justify-center px-4 py-10" style={{ paddingTop: 'calc(env(safe-area-inset-top, 0px) + 40px)' }}>
      <div className="mb-8 flex flex-col items-center text-center">
        <div className="w-14 h-14 rounded-full bg-dp-primary flex items-center justify-center text-white mb-4">
          <Smartphone size={22} />
        </div>
        <h1 className="font-heading text-[22px] font-bold text-dp-primary">{t('p.forgotUsernameTitle')}</h1>
        <p className="font-sans text-[14px] text-dp-on-surface-variant mt-1">{site.shortCommittee}</p>
      </div>

      <div className="bg-white rounded-lg border border-dp-outline-variant p-6 md:p-8 w-full max-w-sm">
        {done ? (
          <div className="text-center py-4">
            <CheckCircle size={40} className="text-dp-secondary mx-auto mb-3" />
            <p className="font-sans font-semibold text-dp-on-surface mb-2">{t('p.usernameReminderSent')}</p>
            <p className="font-sans text-[13px] text-dp-on-surface-variant mb-4">{t('p.usernameReminderHint')}</p>
            <Link href="/portal/login" className="w-full inline-block mt-2 bg-dp-secondary text-white py-3 rounded-lg font-sans font-semibold active:scale-[0.98] cursor-pointer hover:bg-dp-primary transition-colors">
              {t('g.backToSignIn')}
            </Link>
          </div>
        ) : (
          <>
            <div className="text-center mb-8">
              <div className="inline-flex items-center justify-center w-12 h-12 bg-dp-primary-container rounded-full mb-3">
                <Smartphone size={22} className="text-dp-on-primary-container" />
              </div>
              <h2 className="font-heading text-[22px] font-bold text-dp-primary mb-1">{t('p.forgotUsernameTitle')}</h2>
              <p className="text-dp-on-surface-variant text-[13px] font-sans">{t('p.enterMobileForUsername')}</p>
            </div>

            <form onSubmit={submit} className="space-y-5">
              <div>
                <label htmlFor="mobile" className="block text-[13px] font-bold text-dp-on-surface-variant mb-2 tracking-[0.06em] uppercase font-sans">{t('g.mobile')}</label>
                <input
                  id="mobile" type="tel" value={mobile} onChange={(e) => setMobile(e.target.value)} required autoComplete="tel"
                  disabled={loading}
                  className="w-full px-4 py-3 bg-white border-2 border-dp-outline-variant rounded-lg focus:border-dp-secondary focus:ring-0 transition-all text-[16px] font-sans text-dp-on-surface disabled:opacity-50"
                  placeholder="03XX XXXXXXX" dir="ltr"
                />
              </div>

              {error && (
                <div className="bg-dp-error-container text-dp-on-error-container px-4 py-3 rounded-lg text-[14px] font-sans flex items-start gap-2">
                  <AlertTriangle size={16} className="shrink-0 mt-0.5" />
                  <span>{error}</span>
                </div>
              )}

              <button
                type="submit" disabled={loading}
                className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans font-semibold text-[16px] hover:bg-dp-primary transition-all disabled:opacity-50 disabled:cursor-not-allowed"
              >
                {loading ? t('ap.sending') : t('p.sendUsernameReminder')}
              </button>
            </form>

            <Link href="/portal/login" className="flex items-center justify-center gap-1.5 mt-6 font-sans text-[13px] font-semibold text-dp-secondary hover:underline">
              <ArrowLeft size={14} /> {t('g.backToSignIn')}
            </Link>
          </>
        )}
      </div>
    </div>
  )
}
