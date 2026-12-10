// New self-service flow, 2026-12-10: only "forgot password" existed —
// nothing helped a user who forgot the username itself. Same shape as
// portalPasswordResetEmail.ts (plain informational email, no Supabase
// Auth link -- a portal account's real Auth identity is a synthetic
// address, never a deliverable mailbox).
export function portalUsernameReminderEmail(username: string, tenantName: string) {
  return `
<div style="font-family: -apple-system, Segoe UI, Roboto, Arial, sans-serif; max-width: 480px; margin: 0 auto; padding: 32px 24px; color: #1a1a1a;">
  <div style="text-align: center; margin-bottom: 24px;">
    <div style="display: inline-block; width: 48px; height: 48px; border-radius: 50%; background: #0d3b2e; color: white; line-height: 48px; font-weight: bold; font-size: 20px;">DP</div>
    <h1 style="font-size: 18px; margin: 12px 0 0;">${tenantName}</h1>
  </div>
  <h2 style="font-size: 20px; text-align: center; margin-bottom: 8px;">Your portal username</h2>
  <p style="font-size: 14px; color: #444; text-align: center; line-height: 22px;">
    Use this to sign in to your portal account.
  </p>
  <div style="text-align: center; margin: 28px 0;">
    <span style="display: inline-block; background: #f0faf6; border: 2px solid #1D9E75; color: #0d3b2e; letter-spacing: 1px; font-size: 24px; font-weight: 700; padding: 16px 24px; border-radius: 10px;">${username}</span>
  </div>
  <p style="font-size: 12.5px; color: #888; text-align: center; line-height: 20px;">
    If you didn't request this, you can safely ignore this email.
  </p>
  <hr style="border: none; border-top: 1px solid #eee; margin: 24px 0;" />
  <p dir="rtl" style="font-family: 'Noto Nastaliq Urdu', serif; font-size: 15px; color: #444; text-align: center; line-height: 32px;">
    پورٹل میں سائن ان کرنے کے لیے یہ یوزرنیم استعمال کریں۔ اگر آپ نے یہ درخواست نہیں کی تو اس ای میل کو نظر انداز کریں۔
  </p>
</div>`.trim()
}
