'use client'

// Approved 2026-12-27: QA-account-only sign-in by emailed one-time
// code, for a tester (a Claude session with Gmail access) who can't
// use the normal password login and must never be given a real
// password or an invite link. Not linked from anywhere in the app's
// nav -- reached only by someone who already knows this path exists.
// Every account not explicitly in qa_otp_allowlist gets the exact same
// "invalid" response as a wrong code, both here and server-side.

import { useState } from 'react'

type AccountType = 'portal_user' | 'admin_user'

export default function QaLoginPage() {
  const [accountType, setAccountType] = useState<AccountType>('portal_user')
  const [identifier, setIdentifier] = useState('')
  const [code, setCode] = useState('')
  const [step, setStep] = useState<'identify' | 'code'>('identify')
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)

  const requestCode = async () => {
    if (!identifier.trim()) return
    setBusy(true); setError(null); setMessage(null)
    await fetch('/api/qa-login/request-code', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ account_type: accountType, identifier: identifier.trim() }),
    })
    setBusy(false)
    setStep('code')
    setMessage('If this account is set up for QA sign-in, a code was emailed to it. Enter it below.')
  }

  const verifyCode = async () => {
    if (!code.trim()) return
    setBusy(true); setError(null)
    const res = await fetch('/api/qa-login/verify-code', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ account_type: accountType, identifier: identifier.trim(), code: code.trim() }),
    })
    const data = await res.json().catch(() => ({}))
    setBusy(false)
    if (!res.ok) { setError(data.error ?? 'That code is wrong or has expired.'); return }
    // Dec 30 fix order F6, two real bugs: (1) without this flag,
    // /portal/(dashboard)/page.tsx's fleet-role landing redirect never
    // fires, so a QA driver/owner login was stuck on the generic donor
    // dashboard instead of their own page; (2) this used router.push,
    // which only re-renders server components -- the browser Supabase
    // client (src/lib/supabase/client.ts) is a module-level singleton
    // that keeps the previous session cached in memory and never
    // re-reads the cookie this login just changed server-side. Matching
    // portal/login/page.tsx's own fix for the identical bug: set the
    // flag, then hard-navigate so the singleton re-initializes.
    if (accountType === 'portal_user') {
      try { sessionStorage.setItem('dp_portal_landing_redirect_pending', '1') } catch { /* private mode, ignore */ }
    }
    window.location.href = accountType === 'admin_user' ? '/admin' : '/portal'
  }

  return (
    <div className="min-h-screen bg-[#faf9f5] flex items-center justify-center p-4">
      <div className="w-full max-w-sm bg-white border border-[#e5e2d0] rounded-2xl p-6">
        <p className="font-sans text-[15px] font-bold text-[#1e293b] mb-1">QA sign-in by code</p>
        <p className="font-sans text-[12.5px] text-[#64748b] mb-5">For allowlisted QA accounts only.</p>

        {step === 'identify' ? (
          <div className="flex flex-col gap-3">
            <div className="flex gap-2">
              <button type="button" onClick={() => setAccountType('portal_user')}
                className={`flex-1 px-3 py-2 rounded-lg font-sans text-[12.5px] font-semibold border cursor-pointer ${accountType === 'portal_user' ? 'bg-[#166534] text-white border-[#166534]' : 'border-[#e5e2d0] text-[#64748b]'}`}>
                Portal (fleet/rider)
              </button>
              <button type="button" onClick={() => setAccountType('admin_user')}
                className={`flex-1 px-3 py-2 rounded-lg font-sans text-[12.5px] font-semibold border cursor-pointer ${accountType === 'admin_user' ? 'bg-[#166534] text-white border-[#166534]' : 'border-[#e5e2d0] text-[#64748b]'}`}>
                Admin (village)
              </button>
            </div>
            <input value={identifier} onChange={(e) => setIdentifier(e.target.value)}
              placeholder={accountType === 'portal_user' ? 'Username' : 'Email'}
              className="w-full px-3 py-2.5 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            <button type="button" onClick={requestCode} disabled={busy || !identifier.trim()}
              className="px-4 py-2.5 rounded-lg bg-[#166534] text-white font-sans text-[13px] font-bold cursor-pointer disabled:opacity-50">
              {busy ? 'Sending…' : 'Send code'}
            </button>
          </div>
        ) : (
          <div className="flex flex-col gap-3">
            {message && <p className="font-sans text-[12px] text-[#166534]">{message}</p>}
            <input value={code} onChange={(e) => setCode(e.target.value)} inputMode="numeric" maxLength={6}
              placeholder="6-digit code" className="w-full px-3 py-2.5 border border-[#e5e2d0] rounded-lg font-sans text-[16px] tracking-[0.3em] text-center" />
            {error && <p className="font-sans text-[12.5px] text-red-600">{error}</p>}
            <button type="button" onClick={verifyCode} disabled={busy || code.trim().length < 6}
              className="px-4 py-2.5 rounded-lg bg-[#166534] text-white font-sans text-[13px] font-bold cursor-pointer disabled:opacity-50">
              {busy ? 'Verifying…' : 'Sign in'}
            </button>
            <button type="button" onClick={() => { setStep('identify'); setCode(''); setError(null) }}
              className="font-sans text-[12px] text-[#64748b] cursor-pointer">
              Use a different account
            </button>
          </div>
        )}
      </div>
    </div>
  )
}
