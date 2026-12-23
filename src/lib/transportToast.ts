// Transport screens' own toast wrapper, not the raw sonner `toast` --
// Claude Duet's step 0 review caught the shared global toast showing
// mid-screen in Nastaliq with its close button hanging off the border,
// all deliberate choices for the REST of the app (see .dp-toaster-center's
// own comment in globals.css) that this design brief wants done
// differently just for these screens: top-anchored, Naskh, X inside.
// The 'tr-toast' className is what the CSS in globals.css keys off of --
// every Transport screen should call this instead of importing `toast`
// from 'sonner' directly.

import { toast } from 'sonner'

export const trToast = {
  success: (message: string) => toast.success(message, { className: 'tr-toast' }),
  error: (message: string) => toast.error(message, { className: 'tr-toast' }),
  info: (message: string) => toast(message, { className: 'tr-toast' }),
}
