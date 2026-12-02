import type { Metadata } from 'next'
import { createClient } from '@/lib/supabase/server'
import { getPublicSiteContext } from '@/lib/publicSite'
import { getEffectiveTenantId } from '@/lib/tenant'

export async function generateMetadata(): Promise<Metadata> {
  const supabase = await createClient()
  const site = await getPublicSiteContext(supabase, await getEffectiveTenantId(supabase))
  return {
    title: 'Marketplace',
    description: `Order from local shops and book seats on local rides — the ${site.name} community marketplace.`,
  }
}

export default function Layout({ children }: { children: React.ReactNode }) {
  return <>{children}</>
}
