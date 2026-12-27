import { NextRequest, NextResponse } from 'next/server'
import { createServerClient } from '@supabase/ssr'
import { cookies } from 'next/headers'
import { createAdminClient } from '@/lib/supabase/admin'
import { sendEmail } from '@/lib/email/resend'
import { adminInviteCodeEmail } from '@/lib/email/adminInviteCodeEmail'
import { getTenantName, getTenantSlug } from '@/lib/tenant'
import { issueVerificationCode } from '@/lib/verificationCodes'

const VALID_ROLES = ['super_admin', 'admin', 'accountant', 'water_accountant', 'donor_accountant', 'publisher', 'viewer']

const ROLE_LABELS: Record<string, string> = {
  super_admin: 'Super Admin',
  admin: 'Admin',
  accountant: 'Accountant',
  water_accountant: 'Water Accountant',
  donor_accountant: 'Donor Accountant',
  publisher: 'Publisher',
  viewer: 'Viewer',
}

export async function POST(req: NextRequest) {
  // Verify the caller is an authenticated super_admin, or an admin with the
  // invite_users grant, before doing anything privileged.
  const cookieStore = await cookies()
  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    { cookies: { getAll: () => cookieStore.getAll(), setAll: () => {} } }
  )
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return NextResponse.json({ error: 'Not authenticated.' }, { status: 401 })

  const { data: caller } = await supabase.from('admin_users').select('role, secondary_role, can_invite_users, tenant_id').eq('auth_user_id', user.id).single()
  const callerIsSuperAdmin = caller?.role === 'super_admin' || caller?.secondary_role === 'super_admin'
  const callerIsAdmin = caller?.role === 'admin' || caller?.secondary_role === 'admin'
  const callerCanInvite = callerIsSuperAdmin || (callerIsAdmin && caller?.can_invite_users)
  if (!callerCanInvite) {
    return NextResponse.json({ error: 'You do not have permission to invite users.' }, { status: 403 })
  }

  let body: {
    email?: string; full_name?: string; role?: string; secondary_role?: string | null
    can_post_transactions?: boolean; can_edit_transactions?: boolean; can_delete_transactions?: boolean
    can_view_reports?: boolean; can_approve_transactions?: boolean
    can_manage_parties?: boolean; can_manage_accounts?: boolean; can_edit_accounts?: boolean; can_delete_accounts?: boolean
    can_restore_deleted?: boolean; can_invite_users?: boolean; can_manage_committee_workspace?: boolean
    access_water_supply?: boolean; access_donors_projects?: boolean; access_marketplace?: boolean
    can_publish_news?: boolean; can_publish_videos?: boolean; can_publish_gallery?: boolean
    can_publish_ticker?: boolean; can_publish_jobs?: boolean; can_publish_poetry?: boolean; can_publish_blog?: boolean
    trusted_publisher?: boolean
  }
  try {
    body = await req.json()
  } catch {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const email = body.email?.trim().toLowerCase()
  const fullName = body.full_name?.trim()
  const role = body.role
  const secondaryRole = body.secondary_role?.trim() || null

  if (!email || !fullName || !role || !VALID_ROLES.includes(role)) {
    return NextResponse.json({ error: 'Email, full name, and a valid role are required.' }, { status: 400 })
  }
  if (secondaryRole && (!VALID_ROLES.includes(secondaryRole) || secondaryRole === role)) {
    return NextResponse.json({ error: 'Secondary role must be a different valid role.' }, { status: 400 })
  }

  // Only a super admin may grant the super_admin role — an admin (even one with
  // invite_users) can never create another super admin, including promoting itself,
  // through either the primary or secondary slot.
  if ((role === 'super_admin' || secondaryRole === 'super_admin') && !callerIsSuperAdmin) {
    return NextResponse.json({ error: 'Only a Super Admin can grant the Super Admin role.' }, { status: 403 })
  }

  const admin = createAdminClient()

  const { data: existing } = await admin.from('admin_users').select('role, is_active').eq('email', email).maybeSingle()
  if (existing) {
    const status = existing.is_active ? 'active' : 'deactivated'
    return NextResponse.json({
      error: `${email} already has an account (${ROLE_LABELS[existing.role] ?? existing.role}, ${status}). Edit their existing account instead of inviting them again.`,
    }, { status: 409 })
  }

  const roleLabel = ROLE_LABELS[role] ?? role
  const secondaryRoleLabel = secondaryRole ? (ROLE_LABELS[secondaryRole] ?? secondaryRole) : null

  // No Supabase auth user is created yet, and no clickable link is sent —
  // see migration 565's comment for why (a magic link gets silently
  // consumed by email security scanners before the real person ever
  // clicks it, which is exactly what happened to this app's own admin
  // invites). The admin_users row below is created in a genuinely pending
  // state (auth_user_id null); the real auth user is only created once
  // the invitee types this code back in at /admin/accept-invite. The row
  // has to exist first so the code (S4, Dec 27) can be hashed/attempt-capped
  // against its id in verification_codes, rather than stored in plaintext
  // on this row the way the old invite_code column did.
  const { data: inviteRow, error: upsertError } = await admin.from('admin_users').upsert({
    email, full_name: fullName, role, secondary_role: secondaryRole, is_active: true,
    tenant_id: caller!.tenant_id,
    auth_user_id: null,
    can_post_transactions: !!body.can_post_transactions,
    can_edit_transactions: !!body.can_edit_transactions,
    can_delete_transactions: !!body.can_delete_transactions,
    can_view_reports: !!body.can_view_reports,
    can_approve_transactions: !!body.can_approve_transactions,
    can_manage_parties: !!body.can_manage_parties,
    can_manage_accounts: !!body.can_manage_accounts,
    can_edit_accounts: !!body.can_edit_accounts,
    can_delete_accounts: !!body.can_delete_accounts,
    can_restore_deleted: !!body.can_restore_deleted,
    can_invite_users: !!body.can_invite_users,
    can_manage_committee_workspace: !!body.can_manage_committee_workspace,
    access_water_supply: !!body.access_water_supply,
    can_publish_news: !!body.can_publish_news,
    can_publish_videos: !!body.can_publish_videos,
    can_publish_gallery: !!body.can_publish_gallery,
    can_publish_ticker: !!body.can_publish_ticker,
    can_publish_jobs: !!body.can_publish_jobs,
    can_publish_poetry: !!body.can_publish_poetry,
    can_publish_blog: !!body.can_publish_blog,
    // Waives the content-approval queue entirely (migration 1003/1006) --
    // a step beyond an ordinary publishing area, so it only ever honors
    // what the caller asked for when the caller is actually a super admin,
    // same restriction the database's own guard trigger enforces for an
    // existing row (this service-role upsert bypasses that trigger's
    // self-edit check, since there's no caller session here to compare
    // against -- the check has to happen here instead).
    trusted_publisher: callerIsSuperAdmin ? !!body.trusted_publisher : false,
    access_donors_projects: !!body.access_donors_projects,
    access_marketplace: !!body.access_marketplace,
    invited_at: new Date().toISOString(),
  }, { onConflict: 'email' }).select('id').single()

  if (upsertError || !inviteRow) {
    return NextResponse.json({ error: upsertError?.message ?? 'Could not create the invite.' }, { status: 500 })
  }

  const ip = req.headers.get('x-forwarded-for')?.split(',')[0].trim() ?? req.headers.get('x-real-ip') ?? null
  const code = await issueVerificationCode(admin, 'admin_invite', 'admin_user', inviteRow.id, ip)
  if (!code) {
    return NextResponse.json({ error: 'Too many invite codes requested for this account recently. Please wait and try again.' }, { status: 429 })
  }

  try {
    const [tenantName, tenantSlug] = await Promise.all([
      getTenantName(admin, caller!.tenant_id),
      getTenantSlug(admin, caller!.tenant_id),
    ])
    await sendEmail({
      to: email,
      subject: `Your ${tenantName} admin invite code`,
      html: adminInviteCodeEmail(code, fullName, roleLabel, tenantName, tenantSlug),
    })
  } catch (err) {
    console.error('admin invite: email send failed', err)
    return NextResponse.json({ error: 'Could not send the invite email. Please try again.' }, { status: 500 })
  }

  return NextResponse.json({ success: true })
}
