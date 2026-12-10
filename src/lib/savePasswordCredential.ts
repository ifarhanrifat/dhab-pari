// Real report: no password-manager "save this password?" prompt ever
// appeared after logging in, on either the portal or admin login form
// -- despite both forms already having correct autoComplete attributes.
// The actual cause: both logins are a JS fetch() + router.push(), never
// a real browser-level form submission/navigation, which is exactly
// what Chrome/Android's save-password heuristic needs to see. The fix
// is to tell the browser explicitly via the Credential Management API
// right after a successful login -- this is independent of real form
// navigation and is exactly what it exists for. Safari/Firefox don't
// implement PasswordCredential at all, so this is a no-op there (those
// browsers already prompt off the form submit event itself); wrapped
// in try/catch since even on Chrome a user can have autofill disabled,
// which throws rather than silently no-ops in some versions.
export async function savePasswordCredential(id: string, password: string, name?: string) {
  try {
    const PC = (window as unknown as { PasswordCredential?: new (data: { id: string; password: string; name?: string }) => Credential }).PasswordCredential
    if (!PC || !navigator.credentials?.store) return
    await navigator.credentials.store(new PC({ id, password, name }))
  } catch {
    // Unsupported or declined -- never block the login flow on this.
  }
}
