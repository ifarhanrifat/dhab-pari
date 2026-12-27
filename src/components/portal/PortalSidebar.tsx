'use client'

import { useEffect, useState } from 'react'
import Link from 'next/link'
import Image from 'next/image'
import { usePathname } from 'next/navigation'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { useSite } from '@/components/layout/SiteProvider'
import { LanguageToggle } from '@/components/layout/LanguageToggle'
import {
  LayoutDashboard, HeartHandshake, Droplets, Repeat, MessageSquare,
  MessageSquareWarning, Droplet, LogOut, X, UserCog, ArrowLeftCircle, HandHeart, Vote, Briefcase,
  GraduationCap,
  Gift,
  CalendarDays,
  Bell,
  Landmark,
  Phone,
  BookOpen,
  NotebookPen,
  Scale,
  Users,
  School,
  CalendarClock,
  Sparkles,
  ShoppingBag,
  Store,
  Bus,
  ChevronDown,
  Search,
  AlertTriangle,
  Tag,
  Users2,
  Route,
  Building2,
  Car,
  IdCard,
  Ticket,
  ClipboardList,
  Fuel,
  Wallet,
  ShieldCheck,
  BarChart3,
  UserPlus,
  Radio,
  Wrench,
  Send,
  Milestone,
  Receipt,
  Clock,
  Construction,
  Home,
  ShoppingCart,
  LayoutGrid,
  Package,
  Tags,
  MessageCircleQuestion,
  Banknote,
} from 'lucide-react'
import type { LucideIcon } from 'lucide-react'

interface LeafItem {
  href: string; label: string; tKey: string; icon: LucideIcon
  // The link target and the "am I active" prefix aren't always the same
  // path -- an item can want to highlight across a wider section than
  // just its own href. Falls back to href when unset.
  activeMatch?: string
  requiresConsumer?: boolean; requiresShopKeeper?: boolean; requiresVehicleKeeper?: boolean; requiresManagedFunds?: boolean; requiresCommitteeLink?: boolean
  // 2026-12-23: set only by collapseForMobile() below, when a group's own
  // children are rolled up into one synthetic leaf -- badges[] has no
  // entry for a hub href that was never a real nav item, so the collapsed
  // leaf carries the children's already-summed count instead of letting
  // the normal badges[badgeKeyFor(href)] lookup silently return 0.
  badgeOverride?: number
  // Recheck, 2026-12-23: the fleet Help/WhatsApp link below is for every
  // role regardless of the allow/deny lists just below -- a terminal
  // clerk needs a way to reach support exactly as much as the owner does.
  alwaysVisible?: boolean
  // 2026-11-18: from the sidebar audit — the mockup groups its 14 fleet
  // nav items into 4 labeled clusters (Workspace/Network & fleet/People
  // & commerce/Finance & control); dhab-pari's fleet section was one
  // flat undifferentiated list of 18. Set on the first item of a new
  // cluster; the sidebar renders a divider label above it, same visual
  // idea as the mockup's own .nav-label rows.
  sectionTKey?: string
}
interface GroupItem { groupKey: string; label: string; tKey: string; icon: LucideIcon; children: LeafItem[] }
type MenuEntry = LeafItem | GroupItem
const isGroup = (e: MenuEntry): e is GroupItem => 'children' in e

// Mirrors AdminSidebar.tsx's exact pattern (fixed desktop sidebar + mobile
// slide-in drawer + persistent profile block at the bottom) — the portal
// nav was a top bar before; a registered user's identity should stay
// visible the whole time they're in the portal, same as staff in /admin.
//
// Grouped the same way AdminSidebar was, 2026-09-29: 25 flat items down to
// 8 top-level rows behind three natural clusters (giving/welfare programs,
// community & education, get-involved/support) that expand in place —
// Marketplace/My Shop/My Vehicle stay standalone since each already opens
// into its own multi-tab layout rather than being a single screen.
//
// Fix-list, 2026-12-22, item 6.4: "on desktop the bottom phone menu
// becomes the side menu." Marketplace/My Shop went from that lone
// standalone row to real accordion groups below, reusing
// MobilityBottomNav's/ShopBottomNav's own 6 tabs each (same hrefs/
// tKeys) — on a real desktop browser a rider/shopkeeper now has those
// same destinations here instead of only a phone-width bottom bar
// centered in the middle of an otherwise full-width page. Those bottom
// bars stay for phones (see their own md:hidden); this is additive.
const mobilityChildren: LeafItem[] = [
  { href: '/portal/marketplace', activeMatch: '/portal/marketplace', label: 'Home', tKey: 'mb.navHome', icon: Home },
  { href: '/portal/marketplace/buses', label: 'Sharing', tKey: 'mb.navBuses', icon: Bus },
  { href: '/portal/marketplace/machinery', label: 'Machinery', tKey: 'mb.navMachinery', icon: Construction },
  { href: '/portal/marketplace/trips', label: 'Bookings', tKey: 'mb.navBookings', icon: Ticket },
  { href: '/portal/marketplace/negotiations', label: 'Chat', tKey: 'mb.navChat', icon: MessageSquare },
  { href: '/portal/marketplace/account', label: 'Account', tKey: 'mb.navAccount', icon: UserCog },
]
// requiresShopKeeper on every child (not the group) -- a GroupItem has
// no visibility gate of its own, it only auto-hides once every child
// has been filtered out, same mechanism every other group already uses.
const shopChildren: LeafItem[] = [
  { href: '/portal/my-shop', activeMatch: '/portal/my-shop', label: 'Dashboard', tKey: 'sk.navDashboard', icon: LayoutGrid, requiresShopKeeper: true },
  { href: '/portal/my-shop/sell', label: 'Counter', tKey: 'sk.navCounter', icon: ShoppingCart, requiresShopKeeper: true },
  { href: '/portal/my-shop/customers', label: 'Customers', tKey: 'sk.navCustomers', icon: Users, requiresShopKeeper: true },
  { href: '/portal/my-shop?view=stock', label: 'Stock', tKey: 'sk.navStock', icon: Package, requiresShopKeeper: true },
  { href: '/portal/my-shop?view=catalog', label: 'Catalog', tKey: 'sk.navCatalog', icon: Tags, requiresShopKeeper: true },
  { href: '/portal/my-shop/reports', label: 'Reports', tKey: 'sk.navReports', icon: BarChart3, requiresShopKeeper: true },
]
const menuItems: MenuEntry[] = [
  { href: '/portal', label: 'Dashboard', tKey: 'portal.dashboard', icon: LayoutDashboard },
  {
    groupKey: 'giving', label: 'Giving & Welfare', tKey: 'portal.groupGiving', icon: HeartHandshake,
    children: [
      { href: '/portal/donate', label: 'Donate', tKey: 'portal.donate', icon: HeartHandshake },
      { href: '/portal/statement', label: 'My Giving', tKey: 'portal.statement', icon: HeartHandshake },
      { href: '/portal/water', label: 'Water Bills', tKey: 'portal.water', icon: Droplets, requiresConsumer: true },
      { href: '/portal/recurring', label: 'Recurring Donations', tKey: 'portal.recurring', icon: Repeat },
      { href: '/portal/zakat', label: 'Zakat & Ushr', tKey: 'portal.zakat', icon: Scale },
      { href: '/portal/kafalat', label: 'Kafalat — Sponsor or Join', tKey: 'portal.kafalat', icon: GraduationCap },
      { href: '/portal/esal-e-sawab', label: 'Sadqa-e-Jariya', tKey: 'portal.esalESawab', icon: Gift },
      { href: '/portal/wazifa', label: 'Taleemi Wazifa', tKey: 'portal.wazifa', icon: BookOpen },
    ],
  },
  {
    groupKey: 'community', label: 'Community & Education', tKey: 'portal.groupCommunity', icon: Users,
    children: [
      { href: '/portal/propose-project', label: 'Propose a Project', tKey: 'portal.proposeProject', icon: Vote },
      { href: '/portal/submit-blog', label: 'Submit a Blog Post', tKey: 'portal.submitBlog', icon: NotebookPen },
      { href: '/portal/mentors', label: 'Mentors & Career Help', tKey: 'portal.mentors', icon: Users },
      { href: '/portal/institutes', label: 'Institutes', tKey: 'portal.institutes', icon: School },
      { href: '/portal/training-programs', label: 'Academies', tKey: 'portal.trainingPrograms', icon: CalendarClock },
      { href: '/portal/talent-showcase', label: 'Talent Showcase', tKey: 'portal.talentShowcase', icon: Sparkles },
    ],
  },
  // Real bug found live, 2026-12-08/09: two wrong fixes in a row. First
  // guess was /portal/marketplace has no page of its own -- wrong, it
  // does: (mobility)/page.tsx (a route group, adds no URL segment)
  // already serves the bare /portal/marketplace route and IS the real
  // two-pillar chooser ("Shops & Market" / "Travel & Transport" cards --
  // see that file's own 2026-11-24 comment, and its layout.tsx's
  // isBareHub special-case, both predating this bug). Second guess
  // pointed the link at the public /marketplace page instead, which
  // isn't a chooser at all -- it's the shops+routes browse-and-search
  // list, so a villager landed straight on "one store and some bus
  // routes" instead of picking a pillar first. Pointing it at the real
  // hub that was there all along fixes both.
  { groupKey: 'marketplace', label: 'Marketplace', tKey: 'portal.marketplace', icon: ShoppingBag, children: mobilityChildren },
  { href: '/portal/classifieds', label: 'Buy & Sell', tKey: 'portal.classifieds', icon: Tag },
  { groupKey: 'my-shop', label: 'My Shop', tKey: 'portal.myShop', icon: Store, children: shopChildren },
  { href: '/portal/my-vehicle', label: 'My Vehicle', tKey: 'portal.myVehicle', icon: Bus, requiresVehicleKeeper: true },
  // Real gap, 2026-12-09: vehicle registration, fleet creation, and now
  // shop registration (1032) each had their own real self-service flow
  // but no single place introducing all of them together with their
  // benefits -- a villager had to already know each one existed.
  // Ungated (unlike My Shop/My Vehicle above): this is precisely for
  // someone who does NOT have any of these yet.
  { href: '/portal/partner', label: 'Become Our Partner', tKey: 'partner.navLabel', icon: UserPlus },
  {
    groupKey: 'support', label: 'Get Involved & Support', tKey: 'portal.groupSupport', icon: HandHeart,
    children: [
      { href: '/portal/suggestions', label: 'Suggestions', tKey: 'portal.suggestions', icon: MessageSquare },
      { href: '/portal/complaints', label: 'Complaints', tKey: 'portal.complaints', icon: MessageSquareWarning },
      { href: '/portal/blood-donor', label: 'Blood Donor', tKey: 'portal.bloodDonor', icon: Droplet },
      { href: '/portal/post-job', label: 'My Job Listings', tKey: 'portal.postJob', icon: Briefcase },
      { href: '/portal/lost-found', label: 'Lost & Found', tKey: 'portal.lostFound', icon: Search },
      { href: '/portal/community-reports', label: 'Report a Problem / Ask for Help', tKey: 'cmr.navLabel', icon: AlertTriangle },
      { href: '/portal/community-chat', label: 'Village Chat', tKey: 'cc.navLabel', icon: MessageSquare },
      { href: '/portal/committee-chat', label: 'Committee Chat', tKey: 'cc.committeeNavLabel', icon: MessageSquare, requiresCommitteeLink: true },
      { href: '/events', label: 'Village Events', tKey: 'nav.villageEvents', icon: CalendarDays },
      { href: '/portal/my-salami', label: 'My Salami', tKey: 'sl.myPledges', icon: Gift },
      { href: '/chanda', label: 'Chanda', tKey: 'ch.pageTitle', icon: Landmark },
      // Real ask, 2026-10-01: "we will make sure only the right person
      // will get this tab" — only shows up for a portal account an admin
      // has actually linked as a Salami/Chanda manager (migration 554).
      { href: '/portal/fund-management', label: 'Fund Management', tKey: 'fnd.pageTitle', icon: Landmark, requiresManagedFunds: true },
      { href: '/portal/my-volunteering', label: 'My Volunteering', tKey: 'portal.myVolunteering', icon: HeartHandshake },
      { href: '/portal/get-involved', label: 'Get Involved', tKey: 'portal.getInvolved', icon: HandHeart },
    ],
  },
  { href: '/portal/notification-preferences', label: 'Notification Preferences', tKey: 'np.pageTitle', icon: Bell },
  { href: '/portal/profile', label: 'My Profile', tKey: 'portal.profile', icon: UserCog },
]

// C4, Dec 27 fix order: a driver's sidebar was the full generic consumer
// menu (Giving & Welfare, Community & Education, Marketplace, Buy & Sell,
// Get Involved...) with just one "My Driving Job" link bolted on, since
// fleetChildrenForRole intentionally returns [] for role === 'driver'
// (their real workspace, /portal/drive, is a separate nav entry entirely
// — see that function's own comment) and nothing ever replaced the rest
// of the generic list for them. Real complaint, confirmed live: a driver
// has no use for any of that on shift. Five items, deep-linking straight
// into /portal/drive's own existing tab state via ?tab=.
const DRIVER_MENU: LeafItem[] = [
  { href: '/portal/drive', activeMatch: '/portal/drive', label: 'My Duty', tKey: 'portal.driverDutyLabel', icon: Home },
  { href: '/portal/drive?tab=trip', label: 'Trips', tKey: 'portal.driverTripsLabel', icon: Route },
  { href: '/portal/drive?tab=cash', label: 'Cash', tKey: 'portal.driverCashLabel', icon: Wallet },
  { href: '/portal/drive?tab=pay', label: 'Salary', tKey: 'portal.driverSalaryLabel', icon: Banknote },
  { href: '/portal/profile', label: 'My Profile', tKey: 'portal.profile', icon: UserCog },
]

// Real gap found live, 2026-11-16: the Fleet dashboard itself has no
// sidebar at all — every module (Routes/Terminals/Staff/Bookings/Cash/
// Reports) only exists as a scattered quick-link card on the dashboard
// page, so none of it is reachable from the one nav drawer the app
// already has. Modeled on SAFAR's reference admin dashboard's grouped
// sidebar structure, but built as children of THIS drawer's existing
// group mechanism rather than a second, separate sidebar component.
// Real leak found live, 2026-11-30: this list used to be unconditional —
// a fleet that only ever added machinery (via /portal/fleet/machinery's
// own self-service "Add a machine", same pattern as a bus fleet's "Add a
// bus") still saw every bus/route-only item below (Routes, Route
// Library, Terminals, Vehicles aka "Bus Management", Chalan, Fare
// Requests, Rentals & Charters, etc.) — real noise with nothing behind
// it for that fleet. `hasRoute`/`hasEquipment` come from the fleet's own
// vehicles (any offers_machinery/tractor/loader vehicle counts as
// equipment, everything else as a route/passenger vehicle); a fleet with
// no vehicles yet at all sees both clusters, since either "Add a bus" or
// "Add a machine" is still how it gets its first vehicle.
const fleetChildren = (fleetName: string | null | undefined, hasRoute: boolean, hasEquipment: boolean, whatsappLink: string): LeafItem[] => [
  // Workspace — matches the mockup's own first cluster exactly
  // (Overview / Live fleet map / Schedules & dispatch).
  { href: '/portal/fleet', label: fleetName || 'Overview', tKey: 'portal.myFleetNamed', icon: LayoutDashboard, sectionTKey: 'mv.navSectionWorkspace' },
  ...(hasRoute ? [
    { href: '/portal/fleet/live-map', label: 'Live Map', tKey: 'mv.liveMapHeading', icon: Radio },
    { href: '/portal/fleet/dispatch', label: 'Dispatch', tKey: 'mv.dispatchBoardHeading', icon: Send },
  ] as LeafItem[] : []),
  // Network & fleet — the mockup's "Routes & stops" is really two real
  // dhab-pari screens (the per-vehicle editor + the fleet-wide
  // library), and "Drivers" is its own real roster here.
  ...(hasRoute ? [
    { href: '/portal/my-vehicle/routes', label: 'Routes', tKey: 'mv.manageRoutesBtn', icon: Route, sectionTKey: 'mv.navSectionNetworkFleet' },
    { href: '/portal/fleet/routes', label: 'Route Library', tKey: 'mv.routeLibraryHeading', icon: Milestone },
    { href: '/portal/fleet/counters', label: 'Terminals', tKey: 'mv.bookingCountersHeading', icon: Building2 },
    { href: '/portal/fleet/company-profile', label: 'Company Profile', tKey: 'mv.companyProfileHeading', icon: Phone },
    { href: '/portal/fleet/terminal-schedule', label: 'Terminal Schedule', tKey: 'mv.terminalScheduleHeading', icon: Clock },
    { href: '/portal/fleet/departures', label: 'Departures Board', tKey: 'mv.departuresBoardHeading', icon: Ticket },
    { href: '/portal/fleet/vehicles', label: 'Vehicles', tKey: 'mv.busManagementHeading', icon: Car },
    { href: '/portal/fleet/drivers', label: 'Drivers', tKey: 'mv.driverRosterHeading', icon: IdCard },
    { href: '/portal/fleet/roster', label: 'Job Calendar', tKey: 'mv.jobCalendarHeading', icon: CalendarDays },
    { href: '/portal/fleet/maintenance', label: 'Maintenance & Fuel', tKey: 'mv.maintenanceHeading', icon: Wrench },
  ] as LeafItem[] : []),
  // People & commerce.
  { href: '/portal/fleet/staff', label: 'Staff', tKey: 'mv.fleetStaffHeading', icon: Users2, sectionTKey: 'mv.navSectionPeopleCommerce' },
  ...(hasRoute ? [{ href: '/portal/fleet/bookings', label: 'Bookings', tKey: 'mv.fleetBookingsHeading', icon: Ticket }] as LeafItem[] : []),
  ...(hasEquipment ? [{ href: '/portal/fleet/machinery', label: 'Machinery', tKey: 'mv.fleetMachineryHeading', icon: Construction }] as LeafItem[] : []),
  ...(hasRoute ? [
    { href: '/portal/fleet/chalan', label: 'Chalan', tKey: 'mv.chalanHeading', icon: ClipboardList },
    // 2026-11-18: real gap from the sidebar audit — fare-requests is a
    // real, working page (860) that had no nav entry anywhere, only a
    // quick-link card on the Dashboard.
    { href: '/portal/fleet/fare-requests', label: 'Fare Requests', tKey: 'mv.fareRequestsHeading', icon: Receipt },
    { href: '/portal/fleet/offers', label: 'Offers & Amenities', tKey: 'mv.offersHeading', icon: Sparkles },
    { href: '/portal/fleet/rentals', label: 'Rentals & Charters', tKey: 'mv.rentalsHeading', icon: CalendarClock },
  ] as LeafItem[] : []),
  { href: '/portal/fleet/invite', label: 'Invite a Driver', tKey: 'mv.inviteDriverHeading', icon: UserPlus },
  // Finance & control.
  { href: '/portal/fleet/expenses', label: 'Expenses', tKey: 'mv.fleetExpensesHeading', icon: Fuel, sectionTKey: 'mv.navSectionFinanceControl' },
  { href: '/portal/fleet/cash', label: 'Cash & Accounts', tKey: 'mv.fleetCashHeading', icon: Wallet },
  // Fix-list, 2026-12-23, item 6: owner/accountant approval queue for
  // bank/Easypaisa transfer claims — deliberately not surfaced on the
  // fleet overview page itself, per "leave the fleet owner overview as
  // it is"; this is its only entry point.
  { href: '/portal/fleet/payment-approvals', label: 'Payment Approvals', tKey: 'pa.navLabel', icon: ShieldCheck },
  // P17, 2026-12-24: this used to point at mv.fleetPLHeading ("Fleet
  // profit & loss") -- the page itself is titled "Reports" and covers
  // P&L, bookings, expenses and commission, not just P&L.
  { href: '/portal/fleet/reports', label: 'Reports', tKey: 'mv.fleetReportsHeading', icon: BarChart3 },
  // Recheck, 2026-12-23: the floating WhatsApp bubble (FloatingWhats
  // AppButton.tsx) is now hidden on every /portal/fleet/* page -- staff
  // found it redundant clutter sitting over their own screens, same
  // complaint /portal/drive's Quick Actions already solved by putting
  // the same wa.me link behind a "Report Issue" tile instead of a
  // floating circle. This is that same link's fleet-side home, open in
  // a new tab exactly like the bubble was, so nothing it did is lost.
  ...(whatsappLink ? [{ href: whatsappLink, label: 'Help', tKey: 'mv.fleetHelpHeading', icon: MessageCircleQuestion, alwaysVisible: true }] as LeafItem[] : []),
]

// Second fix-list item 2/3: each fleet role now sees only its own slice
// of the 18-item admin menu instead of the owner's full list. Driver gets
// none of this at all (their own screen is /portal/drive, a separate nav
// entry entirely). Expressed as an allow/deny filter over the already-
// built list rather than a second copy of fleetChildren, so the route/
// equipment gating above still applies first.
// 5.4, real bug found: fleet_manager's own page-level gate on
// payment-approvals already blocks them (tested, passing) — this menu
// still linked to it anyway, showing a page they'd immediately get
// turned away from.
const FLEET_MANAGER_HIDDEN_HREFS = new Set(['/portal/fleet/staff', '/portal/fleet/invite', '/portal/fleet/cash', '/portal/fleet/reports', '/portal/fleet/payment-approvals'])
// S1 fix, 2026-12-24: '/portal/fleet' (the owner overview) dropped —
// it's now gated to owner/fleet_manager only and shows terminal_staff a
// no-access message with nothing useful on it; their real landing page
// is /portal/fleet/departures, already in this set.
// P1a, 2026-12-24: terminal staff use the chalan (stop-desk handover)
// screen every shift -- it was simply missing from this allow-list, so
// the only nav item left to reach it was the owner-only menu.
const TERMINAL_STAFF_ALLOWED_HREFS = new Set(['/portal/fleet/terminal-schedule', '/portal/fleet/departures', '/portal/fleet/bookings', '/portal/fleet/cash', '/portal/fleet/chalan'])
// 5.4, real bug found: fleet_pending_payment_claims (the approval
// queue's own backing RPC) already allows owner OR accountant — the
// accountant's menu never had an entry pointing at it at all, despite
// this being their main page.
const ACCOUNTANT_ALLOWED_HREFS = new Set(['/portal/fleet', '/portal/fleet/payment-approvals', '/portal/fleet/cash', '/portal/fleet/expenses', '/portal/fleet/reports', '/portal/fleet/bookings'])
// 2026-12-23: second fix-list item 2 -- portal_sidebar_badges() buckets
// notifications by split_part(link, '/', 2), which collapses every
// /portal/fleet/* link onto the single key "fleet" -- so one aggregate
// unread count got broadcast onto all ~18 fleet nav items at once ("every
// fleet link shows the same 90 new"). Mirrors that migration's new
// "fleet/<subpage>" bucketing so each link only shows its own count.
// L14, Dec 27 fix order: the exact same bug existed for every
// /portal/marketplace/* item (seen live as "the same '103 new' badge
// on every marketplace item") -- portal_sidebar_badges() (1254) now
// buckets marketplace sub-pages the same way fleet's already were.
const badgeKeyFor = (href: string) => {
  const segs = href.split('/')
  return (segs[2] === 'fleet' || segs[2] === 'marketplace') && segs[3] ? `${segs[2]}/${segs[3]}` : (segs[2] ?? '')
}
// Item 12, 2026-12-24: `role` starts out null (the async fleet_staff/
// fleet_owner lookup hasn't resolved yet) and 'owner' falls through the
// same way -- the old final `return all` couldn't tell "still loading"
// from "really is the owner," so every role saw the full owner menu
// flash for 3-5s before narrowing to their own. Now each real role is
// listed explicitly; anything else (null while loading, or an
// unrecognized value) shows nothing rather than everything.
const fleetChildrenForRole = (role: string | null, fleetName: string | null | undefined, hasRoute: boolean, hasEquipment: boolean, whatsappLink: string): LeafItem[] => {
  const all = fleetChildren(fleetName, hasRoute, hasEquipment, whatsappLink)
  if (role === 'owner') return all
  if (role === 'driver') return []
  if (role === 'terminal_staff') return all.filter((item) => item.alwaysVisible || TERMINAL_STAFF_ALLOWED_HREFS.has(item.href))
  // 5.4: payment-approvals is the accountant's main page — put it
  // first rather than wherever it happened to fall in the owner's
  // own menu order.
  if (role === 'accountant') {
    const filtered = all.filter((item) => item.alwaysVisible || ACCOUNTANT_ALLOWED_HREFS.has(item.href))
    return [...filtered.filter((item) => item.href === '/portal/fleet/payment-approvals'), ...filtered.filter((item) => item.href !== '/portal/fleet/payment-approvals')]
  }
  if (role === 'fleet_manager') return all.filter((item) => item.alwaysVisible || !FLEET_MANAGER_HIDDEN_HREFS.has(item.href))
  return []
}

interface PortalSidebarProps {
  mobileOpen?: boolean
  onMobileClose?: () => void
}

export function PortalSidebar({ mobileOpen = false, onMobileClose }: PortalSidebarProps) {
  const { user } = usePortalUser()
  const pathname = usePathname()
  const supabase = createClient()
  const { t, isUrdu } = useLocale()
  const site = useSite()
  const [badges, setBadges] = useState<Record<string, number>>({})
  const [hasShop, setHasShop] = useState(false)
  const [hasVehicle, setHasVehicle] = useState(false)
  const [hasOwnVehicle, setHasOwnVehicle] = useState(false)
  const [hasFleet, setHasFleet] = useState(false)
  const [fleetName, setFleetName] = useState('')
  const [fleetNameUr, setFleetNameUr] = useState('')
  const [fleetRoleLabel, setFleetRoleLabel] = useState('')
  // 'owner' | 'fleet_manager' | 'terminal_staff' | 'accountant' | 'driver' | null
  // -- drives which fleetChildren links render at all (second fix-list
  // item 2/3: drivers/terminal staff/accountant used to see the owner's
  // full 18-item admin menu).
  const [fleetRole, setFleetRole] = useState<string | null>(null)
  // Default true for both — an empty/unresolved fleet shows every item
  // rather than flashing a stripped-down nav before the vehicles query
  // below resolves.
  const [fleetHasRouteVehicles, setFleetHasRouteVehicles] = useState(true)
  const [fleetHasEquipment, setFleetHasEquipment] = useState(true)
  // 2026-12-25 QA pass: the fleet's own "Help" nav item went straight to
  // the site's generic committee WhatsApp number even for a fleet that
  // has its own confirmed help number now (migration 1198/1200) — null
  // until a confirmed main number is found, same fallback-to-site-number
  // rule as everywhere else this was just wired up for riders.
  const [fleetHelpNumber, setFleetHelpNumber] = useState<string | null>(null)
  // Duplicated conversion rather than importing tenant.ts's own
  // (unexported, same-reasoning precedent there) — not worth a
  // cross-file import for one line.
  const fleetHelpLink = (() => {
    if (!fleetHelpNumber) return site.whatsappLink
    const digits = fleetHelpNumber.replace(/\D/g, '')
    const intl = digits.startsWith('92') ? digits : digits.startsWith('0') ? '92' + digits.slice(1) : digits
    return intl ? `https://wa.me/${intl}` : site.whatsappLink
  })()
  const [hasManagedFunds, setHasManagedFunds] = useState(false)
  // Committee-workspace access via a linked identity (see migration 1048) --
  // distinct from a direct admin login, which uses /admin/committee-chat
  // instead and never sees this portal nav item at all.
  const [hasCommitteeLink, setHasCommitteeLink] = useState(false)
  // 2026-11-18: from the sidebar audit — the mockup's "Live fleet map
  // (12)" / "Schedules & dispatch (4)" nav badges are live-looking
  // operational counts, not unread-notification counts, so they don't
  // belong in the existing `badges` state (that one really does mean
  // "unread," fed by portal_sidebar_badges()). Real counts, reusing
  // the exact RPCs those two pages already use for the same numbers
  // (fleet_vehicle_locations for transmitting vehicles, the same
  // is_active && runs_today filter the Dispatch board applies to
  // fleet_vehicle_schedule for today's departures).
  const [fleetLiveCounts, setFleetLiveCounts] = useState<{ transmitting: number; departuresToday: number } | null>(null)

  // A shop/vehicle only exists for a portal user once staff links one to
  // them (shops.portal_user_id / vehicles.portal_user_id) — public-read
  // RLS on both makes this a plain client query, no RPC needed just to
  // know whether to show the tab. Re-checked on every navigation (not
  // just once on mount) — this sidebar lives in the dashboard layout, so
  // it never remounts across page-to-page navigation within the portal;
  // without the pathname dependency, a keeper linked to a shop *after*
  // they'd already opened the portal in that tab would never see "My
  // Shop" appear without a full reload, however long they kept clicking
  // around.
  //
  // Real gap found live: this only ever checked shops.portal_user_id —
  // the ORIGINAL owner. A second account added via shop_staff (458, the
  // multi-owner/staff feature) has full access to the shop once inside
  // it, but with no shop row of their own this tab never appeared for
  // them at all, so they had no way to even find /portal/my-shop from
  // their own sidebar short of someone giving them the raw URL. Checked
  // alongside the direct-ownership query now, same OR shape
  // user_manages_shop() itself uses server-side.
  useEffect(() => {
    if (!user) return
    Promise.all([
      supabase.from('shops').select('id').eq('portal_user_id', user.id).limit(1),
      supabase.from('shop_staff').select('id').eq('portal_user_id', user.id).limit(1),
    ]).then(([owned, staff]) => setHasShop((owned.data?.length ?? 0) > 0 || (staff.data?.length ?? 0) > 0))
    // A portal user has no RLS visibility into admin_users at all, even
    // their own linked row — current_committee_admin_id() resolves it
    // through a SECURITY DEFINER function instead of a direct table read.
    supabase.rpc('current_committee_admin_id').then(({ data }) => setHasCommitteeLink(!!data))
    // Real gap found live, 2026-11-11: this only ever checked vehicles.
    // portal_user_id — the same bug class this file's own hasShop fix
    // above already covers for shop_staff, just never applied to
    // vehicles/fleets (844/854). A fleet owner or fleet staff member
    // with no vehicle of their own now also counts.
    Promise.all([
      supabase.from('vehicles').select('id').eq('portal_user_id', user.id).limit(1),
      supabase.from('fleets').select('id').eq('owning_portal_user_id', user.id).limit(1),
      supabase.from('fleet_staff').select('id, role').eq('portal_user_id', user.id).limit(1),
      // Real gap reported live: a fleet owner/staff who ALSO drives their
      // own vehicle had no direct sidebar link to their fleet at all —
      // only to "My Vehicle" — with the fleet dashboard one extra tap
      // away behind a generic "Manage My Fleet" button, never shown by
      // its own name. my_managed_fleet() already returns the real name.
      supabase.rpc('my_managed_fleet'),
    ]).then(([owned, fleetOwner, fleetStaff, managed]) => {
      const ownsVehicle = (owned.data?.length ?? 0) > 0
      const inFleet = (fleetOwner.data?.length ?? 0) > 0 || (fleetStaff.data?.length ?? 0) > 0
      setHasOwnVehicle(ownsVehicle)
      setHasFleet(inFleet)
      setHasVehicle(ownsVehicle || inFleet)
      const managedFleet = managed.data as { name?: string; name_ur?: string } | null
      setFleetName(managedFleet?.name ?? '')
      setFleetNameUr(managedFleet?.name_ur ?? '')
      // 2026-11-17: real complaint — "how to know if i am online by
      // staff, admin or officer after login?" There was no role
      // indicator anywhere in the app's own chrome.
      const isOwner = !!(managed.data as { is_owner?: boolean } | null)?.is_owner
      const staffRole = (fleetStaff.data?.[0] as { role?: string } | undefined)?.role
      setFleetRoleLabel(isOwner && (fleetOwner.data?.length ?? 0) > 0 ? 'mv.fleetOwnerRoleLabel' : staffRole ? `mv.role.${staffRole}` : '')
      setFleetRole(isOwner && (fleetOwner.data?.length ?? 0) > 0 ? 'owner' : staffRole ?? null)

      const managedFleetId = (managed.data as { fleet_id?: string } | null)?.fleet_id
      if (inFleet && managedFleetId) {
        Promise.all([
          supabase.rpc('fleet_vehicle_locations', { p_fleet_id: managedFleetId }),
          supabase.rpc('fleet_vehicle_schedule', { p_fleet_id: managedFleetId }),
        ]).then(([locs, sched]) => {
          const transmitting = ((locs.data ?? []) as unknown[]).length
          const departuresToday = ((sched.data ?? []) as { is_active: boolean; runs_today: boolean }[])
            .filter((r) => r.is_active && r.runs_today).length
          setFleetLiveCounts({ transmitting, departuresToday })
        })
        supabase.from('vehicles').select('offers_machinery, offers_tractor, offers_loader').eq('fleet_id', managedFleetId)
          .then(({ data }) => {
            const rows = (data ?? []) as { offers_machinery: boolean; offers_tractor: boolean; offers_loader: boolean }[]
            const isEquipment = (r: typeof rows[number]) => r.offers_machinery || r.offers_tractor || r.offers_loader
            setFleetHasEquipment(rows.length === 0 || rows.some(isEquipment))
            setFleetHasRouteVehicles(rows.length === 0 || rows.some((r) => !isEquipment(r)))
          })
        supabase.from('fleet_help_numbers').select('phone').eq('fleet_id', managedFleetId).eq('is_main', true).eq('confirmed', true).maybeSingle()
          .then(({ data }) => setFleetHelpNumber((data as { phone?: string } | null)?.phone ?? null))
      } else {
        setFleetLiveCounts(null)
        setFleetHelpNumber(null)
      }
    })
    Promise.all([
      supabase.from('event_salami_accounts').select('id').eq('manager_portal_user_id', user.id).limit(1),
      supabase.from('chanda_campaigns').select('id').eq('manager_portal_user_id', user.id).limit(1),
    ]).then(([sa, cc]) => setHasManagedFunds((sa.data?.length ?? 0) > 0 || (cc.data?.length ?? 0) > 0))
  }, [supabase, user, pathname])

  // Keyed by the last segment of each href, because the server buckets unread
  // notifications by the page their link points at — so a tab gets a badge by
  // having its notifications link to it, with nothing to wire up here.
  useEffect(() => {
    if (!user) return
    let cancelled = false
    const refresh = async () => {
      const { data } = await supabase.rpc('portal_sidebar_badges')
      if (!cancelled && data) setBadges(data as Record<string, number>)
    }
    refresh()
    const id = setInterval(refresh, 120000)
    return () => { cancelled = true; clearInterval(id) }
  }, [supabase, user, pathname])

  const handleLogout = async () => {
    // Real bug, 2026-12-22: router.push + router.refresh left the next
    // sign-in's sidebar showing this session's cached profile fields
    // (e.g. a previous driver's name next to the new fleet owner's own
    // phone number) — same stale-singleton/router-cache issue already
    // fixed for the login pages (see src/app/portal/login/page.tsx) by
    // hard-navigating instead. Sign-out needs the same hard reload so
    // nothing from this session survives into the next sign-in.
    await supabase.auth.signOut()
    window.location.href = '/portal/login'
  }

  const isLeafVisible = (item: LeafItem) =>
    (!item.requiresConsumer || user?.consumer_id) && (!item.requiresShopKeeper || hasShop) && (!item.requiresVehicleKeeper || hasVehicle) && (!item.requiresManagedFunds || hasManagedFunds) && (!item.requiresCommitteeLink || hasCommitteeLink)

  // A group shows the moment at least one child would have on its own, and
  // carries only the children that actually passed — same derivation as
  // AdminSidebar, nothing about who sees which leaf changes.
  // Real gap found live, 2026-11-09, since reverted 2026-12-09: "My
  // Vehicle" used to swap to "Register as a Driver" when a user had no
  // vehicle yet, since there was no other way to find the registration
  // form. That standalone duplicate entry is now removed -- "Become Our
  // Partner" (ungated, links to the same /my-vehicle/register form) is
  // the one real discovery path for this now, so My Vehicle goes back to
  // simply being hidden via requiresVehicleKeeper until a vehicle exists.
  // D3, Dec 27 fix order: the fleet name shown here was always the
  // English fleets.name, even in Urdu mode -- fleets.name_ur exists,
  // fetched above as fleetNameUr, just never preferred here.
  const displayFleetName = (isUrdu && fleetNameUr) || fleetName
  const visibleMenuItems: MenuEntry[] = (fleetRole === 'driver' ? DRIVER_MENU : menuItems)
    .map((entry) => {
      // 860: a fleet owner/staff member with no personal vehicle of their
      // own gets sent straight to the new separate fleet shell, never
      // into the single-driver my-vehicle one (that redirect was the
      // actual bug — see fleet/layout.tsx and my-vehicle/layout.tsx).
      // Labeled with the real fleet name now (real ask: "the naming of
      // fleet from where admin and fleet manager can navigate to there
      // dashboard"), not a generic "My Fleet".
      // L23, Dec 27 fix order: a fleet employee-driver has hasOwnVehicle
      // = true too (vehicles.portal_user_id is them, same column a solo
      // owner uses) — so this sidebar's "My Vehicle" link pointed them
      // at /portal/my-vehicle, which my-vehicle/layout.tsx's own guard
      // immediately bounces a non-owner driver away from, straight to
      // /portal/drive. Real clutter: a link whose only behavior is to
      // redirect somewhere else. Points directly at the real page now.
      if (!isGroup(entry) && entry.href === '/portal/my-vehicle' && fleetRole === 'driver') {
        return { ...entry, href: '/portal/drive', label: 'My Driving Job', tKey: 'portal.myDrivingJob' }
      }
      if (!isGroup(entry) && entry.href === '/portal/my-vehicle' && hasFleet && !hasOwnVehicle) {
        // 2026-11-16: was a single dead-end link to the dashboard; every
        // other fleet module (Routes/Terminals/Staff/Bookings/Cash/
        // Reports) only ever lived on scattered quick-link cards with
        // no path here at all. Now a real expandable group, same
        // mechanism the other nav groups already use.
        const group: GroupItem = { groupKey: 'fleet', label: displayFleetName || t('mv.myFleetFallbackLabel'), tKey: 'portal.myFleetNamed', icon: Users2, children: fleetChildrenForRole(fleetRole, displayFleetName || t('mv.myFleetFallbackLabel'), fleetHasRouteVehicles, fleetHasEquipment, fleetHelpLink) }
        return group
      }
      return isGroup(entry) ? { ...entry, children: entry.children.filter(isLeafVisible) } : entry
    })
    .filter((entry) => (isGroup(entry) ? entry.children.length > 0 : isLeafVisible(entry)))

  // Real gap reported live: someone who BOTH owns/staffs a fleet AND
  // personally drives one of its vehicles had NO direct sidebar link to
  // their fleet at all — only to "My Vehicle", with the fleet dashboard
  // one extra, generically-labeled tap away. Inserted right after "My
  // Vehicle" rather than overloading that one slot, so both stay
  // independently visible.
  // L23, Dec 27 fix order: fleetChildrenForRole returns [] for a plain
  // driver (and would for any future role with no fleet-admin access) —
  // this used to splice the group in regardless, so a driver saw an
  // expandable "<Fleet Name>" section that opened to nothing at all.
  const fleetEntryChildren = fleetChildrenForRole(fleetRole, displayFleetName || t('mv.myFleetFallbackLabel'), fleetHasRouteVehicles, fleetHasEquipment, fleetHelpLink)
  if (hasFleet && hasOwnVehicle && fleetEntryChildren.length > 0) {
    const myVehicleIdx = visibleMenuItems.findIndex((e) => !isGroup(e) && e.href === '/portal/my-vehicle')
    const fleetEntry: GroupItem = { groupKey: 'fleet', label: displayFleetName || t('mv.myFleetFallbackLabel'), tKey: 'portal.myFleetNamed', icon: Users2, children: fleetEntryChildren }
    if (myVehicleIdx >= 0) visibleMenuItems.splice(myVehicleIdx + 1, 0, fleetEntry)
    else visibleMenuItems.push(fleetEntry)
  }

  const flatVisibleItems = visibleMenuItems.flatMap((entry) => (isGroup(entry) ? entry.children : [entry]))

  // Real complaint from live testing, 2026-12-23: the Marketplace/My Shop
  // groups above were turned into full 6-item accordions on 2026-12-22
  // purely so a DESKTOP user (no bottom nav there, it's md:hidden) had
  // somewhere to reach Sharing/Machinery/Bookings/Chat/Account. Reusing
  // this same sidebarContent JSX for the phone drawer too meant those
  // identical 6 links also started showing up there -- right on top of
  // (visible, dimmed, through the overlay) the bottom nav bar that
  // already carries those exact destinations on phones
  // (MobilityBottomNav/ShopBottomNav). The phone drawer collapses both
  // groups back to one link to their hub page, same as every other
  // standalone item here; the permanent desktop sidebar keeps the full
  // accordion since it has no bottom bar of its own to fall back on.
  const collapseForMobile = (items: MenuEntry[]): MenuEntry[] =>
    items.map((entry) => {
      if (isGroup(entry) && (entry.groupKey === 'marketplace' || entry.groupKey === 'my-shop')) {
        const hubHref = entry.groupKey === 'marketplace' ? '/portal/marketplace' : '/portal/my-shop'
        const badgeOverride = entry.children.reduce((sum, c) => sum + (badges[badgeKeyFor(c.href)] ?? 0), 0)
        return { href: hubHref, label: entry.label, tKey: entry.tKey, icon: entry.icon, badgeOverride } as LeafItem
      }
      return entry
    })

  // Longest-match so exactly one item highlights — same fix as AdminSidebar,
  // where plain startsWith() lit a parent and its child simultaneously. No
  // portal route collides today; this keeps it that way when one is added.
  const activeHref = (() => {
    const matches = flatVisibleItems
      .map((i) => ({ href: i.href, matchKey: i.activeMatch ?? i.href }))
      .filter(({ matchKey }) => (matchKey === '/portal' ? pathname === '/portal' : pathname === matchKey || pathname.startsWith(matchKey + '/')))
    return matches.sort((a, b) => b.matchKey.length - a.matchKey.length)[0]?.href ?? null
  })()

  // Whichever group holds the current page expands automatically; a manual
  // toggle (a button, not a Link) holds until the next real navigation,
  // exactly as AdminSidebar's own group behavior works.
  const activeGroupKey = visibleMenuItems.find((e) => isGroup(e) && e.children.some((c) => c.href === activeHref)) as GroupItem | undefined
  const [openGroupOverride, setOpenGroupOverride] = useState<string | null | undefined>(undefined)
  useEffect(() => { setOpenGroupOverride(undefined) }, [pathname])
  const openGroup = openGroupOverride !== undefined ? openGroupOverride : (activeGroupKey?.groupKey ?? null)
  const toggleGroup = (key: string) => setOpenGroupOverride(openGroup === key ? null : key)

  // The sidebar itself stays pinned to the left edge of the screen in Urdu
  // too — RTL_READY is deliberately off, so nobody has to relearn where the
  // menu lives just for switching language (see LocaleProvider). What does
  // change: each row's own icon/text order and margins, via a plain `dir`
  // on the row — every one of these already uses logical spacing (me-*,
  // ms-auto), so that alone is enough to put the icon on the reading
  // "start" side (the right, in Urdu) without moving the menu itself.
  // 2026-11-25: dedicated admin-shell pass — a fleet owner/staff member
  // inside /portal/fleet/* used to see their ~15 operational links as
  // one expanded accordion group sitting among every unrelated consumer
  // module (Giving & Welfare, Community & Education, etc.), which never
  // reads as a real back-office console the way the SAFAR reference
  // does (its sidebar holds nothing but the operator's own clusters).
  // While actually inside the fleet shell, the nav now shows ONLY the
  // fleet sections (flattened, no accordion needed since there's
  // nothing else to hide them from) plus one link back to the full
  // portal menu — leaving every other portal page's sidebar completely
  // untouched, since this only applies when isInFleetShell is true.
  // G4, Dec 27 fix order: "Routes" (fleetChildren's own entry, line
  // ~253) deliberately points at /portal/my-vehicle/routes -- the real
  // per-vehicle editor, reused fleet-wide via its own vehicle-switcher
  // bypass for anyone with no single vehicle of their own (line ~576's
  // exact same hasFleet && !hasOwnVehicle condition). isInFleetShell
  // only ever checked the /portal/fleet prefix, so clicking "Routes"
  // (or any other /portal/my-vehicle/* page reached this same way)
  // dropped back to the full generic consumer menu with the fleet
  // group just nested inside it, instead of staying in the clean
  // fleet-only shell.
  const isInFleetShell = pathname.startsWith('/portal/fleet')
    || (pathname.startsWith('/portal/my-vehicle') && hasFleet && !hasOwnVehicle)
  const rowDir = isUrdu ? 'rtl' : 'ltr'
  // Profile + language used to sit at the very bottom, under a plain
  // "Donor Portal" title at the top — same restructuring as AdminSidebar:
  // moved to the top, in the same row/logical-spacing pattern used
  // everywhere else here, so the avatar mirrors to the reading-start side
  // (left in English, right in Urdu) with no extra flip logic of its own.
  const profileBlock = (
    <div className="shrink-0" dir={rowDir}>
      <Link href="/portal/profile" onClick={onMobileClose} className="bg-dp2-primary-dark p-3 rounded-xl flex items-center hover:opacity-90 transition-opacity">
        {user?.avatar_url ? (
          <Image src={user.avatar_url} alt="" width={32} height={32} className="w-8 h-8 rounded-full object-cover me-2 shrink-0" />
        ) : (
          <div className="w-8 h-8 rounded-full bg-dp2-gold text-dp2-primary-dark flex items-center justify-center font-bold text-[13px] font-sans me-2 shrink-0">
            {(user?.full_name ?? '?').charAt(0).toUpperCase()}
          </div>
        )}
        <div className="min-w-0">
          {/* 2026-12-23: second fix-list item 2 -- a name/phone number is
              always LTR content; under the Urdu row's dir="rtl", the
              browser's own truncate ellipsis clips from the visual left
              instead of the right ("f Karachi Counter" missing its own
              "Staf" prefix). Forcing ltr on just these two lines fixes
              that without touching the row's own icon/spacing mirroring.
              D3, Dec 27 fix order: that LTR-forcing assumed full_name is
              always the only name available -- when name_ur holds a real
              Urdu-script name, it's itself RTL content, so the dir/align
              here now follow whichever name is actually being shown. */}
          <p dir={isUrdu && user?.name_ur ? 'rtl' : 'ltr'} className={`text-white text-[14px] font-sans font-semibold truncate ${isUrdu && user?.name_ur ? 'text-right' : 'text-left'}`}>{(isUrdu && user?.name_ur) || user?.full_name || t('action.loading')}</p>
          <p dir="ltr" className="text-white/60 text-[12px] font-sans text-left">{user?.mobile ?? ''}</p>
          {fleetRoleLabel && <p className="text-dp2-gold text-[10.5px] font-sans font-bold mt-0.5">{t(fleetRoleLabel)}</p>}
        </div>
      </Link>
      <div className="pt-3">
        <LanguageToggle compact />
      </div>
    </div>
  )
  // Takes the nav items as a parameter (rather than closing over
  // visibleMenuItems directly) so the phone drawer can pass
  // collapseForMobile(visibleMenuItems) and the desktop sidebar can pass
  // visibleMenuItems itself -- same JSX either way, just a different
  // Marketplace/My Shop shape per caller.
  const renderSidebarNav = (items: MenuEntry[]) => (
    <>
      <nav className="flex-1 space-y-1 overflow-y-auto" dir={rowDir}>
        {isInFleetShell ? (
          <>
            <Link href="/portal" onClick={onMobileClose}
              className="flex items-center px-4 py-2.5 mx-2 mb-1 rounded-xl transition-all text-[13px] font-sans text-white/55 hover:bg-dp2-primary-dark hover:text-white">
              <ArrowLeftCircle size={15} className="me-3 shrink-0" />
              <span className="min-w-0 truncate">{t('nav.backToPortalMenu')}</span>
            </Link>
            {/* P25, 2026-12-24: fleetChildren's own "Overview" fallback
                (used whenever fleetName hasn't loaded yet) was a raw
                English literal -- resolved to the same translated
                mv.myFleetFallbackLabel the group label above already
                uses, before it ever reaches fleetChildren. */}
            {fleetChildrenForRole(fleetRole, displayFleetName || t('mv.myFleetFallbackLabel'), fleetHasRouteVehicles, fleetHasEquipment, fleetHelpLink).map((item, idx) => {
              const Icon = item.icon
              const isActive = item.href === activeHref
              const count = badges[badgeKeyFor(item.href)] ?? 0
              const liveCount = item.href === '/portal/fleet/live-map' ? fleetLiveCounts?.transmitting
                : item.href === '/portal/fleet/dispatch' ? fleetLiveCounts?.departuresToday
                : undefined
              return (
                <div key={item.href}>
                  {item.sectionTKey && (
                    <p className={`font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-white/35 px-4 ${idx === 0 ? 'pt-1 pb-1.5' : 'pt-3 pb-1.5'}`}>
                      {t(item.sectionTKey)}
                    </p>
                  )}
                  <Link href={item.href} onClick={onMobileClose}
                    {...(item.href.startsWith('http') ? { target: '_blank', rel: 'noopener noreferrer' } : {})}
                    className={`flex items-center px-4 py-3 mx-2 rounded-xl transition-all text-[15px] font-sans ${
                      isActive ? 'bg-[#166534] text-white font-bold' : 'text-white/80 hover:bg-dp2-primary-dark hover:text-white'
                    }`}>
                    <Icon size={18} className="me-3 shrink-0" />
                    <span className="min-w-0 truncate" dir={item.href === '/portal/fleet' ? 'ltr' : undefined}>{item.tKey ? t(item.tKey, item.label) : item.label}</span>
                    {count > 0 ? (
                      <span className="ms-auto shrink-0 bg-red-600 text-white text-[12px] font-bold font-sans rounded-full min-w-[20px] h-5 px-1.5 flex items-center justify-center" aria-label={`${count} new`}>
                        {count > 99 ? '99+' : count}
                      </span>
                    ) : liveCount != null && (
                      <span className={`ms-auto shrink-0 text-[11px] font-bold font-sans rounded-full min-w-[20px] h-5 px-1.5 flex items-center justify-center ltr-num ${isActive ? 'bg-slate-900/10 text-slate-900' : 'bg-white/15 text-white/80'}`}>
                        {liveCount}
                      </span>
                    )}
                  </Link>
                </div>
              )
            })}
          </>
        ) : items.map((entry) => {
          if (isGroup(entry)) {
            const GroupIcon = entry.icon
            const expanded = openGroup === entry.groupKey
            const groupIsActiveCollapsed = !expanded && entry.children.some((c) => c.href === activeHref)
            const groupBadgeTotal = entry.children.reduce((sum, c) => sum + (badges[badgeKeyFor(c.href)] ?? 0), 0)
            return (
              <div key={entry.groupKey}>
                <button
                  type="button"
                  onClick={() => toggleGroup(entry.groupKey)}
                  className={`w-full flex items-center px-4 py-3 mx-2 rounded-xl transition-all text-[15px] font-sans cursor-pointer ${
                    groupIsActiveCollapsed ? 'bg-dp2-gold text-slate-900 font-bold' : 'text-white/80 hover:bg-dp2-primary-dark hover:text-white'
                  }`}
                  style={{ width: 'calc(100% - 1rem)' }}
                  aria-expanded={expanded}
                >
                  <GroupIcon size={18} className="me-3 shrink-0" />
                  <span className="min-w-0 truncate" dir={entry.groupKey === 'fleet' ? 'ltr' : undefined}>{t(entry.tKey, entry.label)}</span>
                  {groupBadgeTotal > 0 && (
                    <span className="ms-auto me-1.5 shrink-0 bg-red-600 text-white text-[12px] font-bold font-sans rounded-full min-w-[20px] h-5 px-1.5 flex items-center justify-center" aria-label={`${groupBadgeTotal} new`}>
                      {groupBadgeTotal > 99 ? '99+' : groupBadgeTotal}
                    </span>
                  )}
                  <ChevronDown size={15} className={`shrink-0 transition-transform ${groupBadgeTotal > 0 ? '' : 'ms-auto'} ${expanded ? 'rotate-180' : ''}`} />
                </button>
                {expanded && (
                  <div className="mt-1 space-y-1">
                    {entry.children.map((item, idx) => {
                      const Icon = item.icon
                      const isActive = item.href === activeHref
                      const count = badges[badgeKeyFor(item.href)] ?? 0
                      // 2026-11-18: the mockup shows a live-looking count
                      // next to "Live fleet map" and "Schedules &
                      // dispatch" specifically — a real, non-alarm pill
                      // (not the red "unread" badge above), since these
                      // numbers mean "this many right now," not "this
                      // many need your attention."
                      const liveCount = item.href === '/portal/fleet/live-map' ? fleetLiveCounts?.transmitting
                        : item.href === '/portal/fleet/dispatch' ? fleetLiveCounts?.departuresToday
                        : undefined
                      return (
                        <div key={item.href}>
                          {item.sectionTKey && (
                            <p className={`font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-white/35 ps-8 pe-4 ${idx === 0 ? 'pt-0 pb-1.5' : 'pt-3 pb-1.5'}`}>
                              {t(item.sectionTKey)}
                            </p>
                          )}
                          <Link href={item.href} onClick={onMobileClose}
                            className={`flex items-center ps-8 pe-4 py-2.5 mx-2 rounded-xl transition-all text-[14.5px] font-sans ${
                              isActive ? 'bg-dp2-gold text-slate-900 font-bold' : 'text-white/70 hover:bg-dp2-primary-dark hover:text-white'
                            }`}>
                            <Icon size={16} className="me-3 shrink-0" />
                            <span className="min-w-0 truncate" dir={item.href === '/portal/fleet' ? 'ltr' : undefined}>{item.tKey ? t(item.tKey, item.label) : item.label}</span>
                            {count > 0 ? (
                              <span className="ms-auto shrink-0 bg-red-600 text-white text-[12px] font-bold font-sans rounded-full min-w-[20px] h-5 px-1.5 flex items-center justify-center" aria-label={`${count} new`}>
                                {count > 99 ? '99+' : count}
                              </span>
                            ) : liveCount != null && (
                              <span className={`ms-auto shrink-0 text-[11px] font-bold font-sans rounded-full min-w-[20px] h-5 px-1.5 flex items-center justify-center ltr-num ${isActive ? 'bg-slate-900/10 text-slate-900' : 'bg-white/15 text-white/80'}`}>
                                {liveCount}
                              </span>
                            )}
                          </Link>
                        </div>
                      )
                    })}
                  </div>
                )}
              </div>
            )
          }

          const item = entry
          const Icon = item.icon
          const isActive = item.href === activeHref
          const count = item.badgeOverride ?? (badges[badgeKeyFor(item.href)] ?? 0)
          return (
            <Link key={item.href} href={item.href} onClick={onMobileClose}
              className={`flex items-center px-4 py-3 mx-2 rounded-xl transition-all text-[15px] font-sans ${
                isActive ? 'bg-dp2-gold text-slate-900 font-bold' : 'text-white/80 hover:bg-dp2-primary-dark hover:text-white'
              }`}>
              <Icon size={18} className="me-3 shrink-0" />
              <span className="min-w-0 truncate">{item.tKey ? t(item.tKey, item.label) : item.label}</span>
              {count > 0 && (
                <span
                  className="ms-auto shrink-0 bg-red-600 text-white text-[12px] font-bold font-sans rounded-full min-w-[20px] h-5 px-1.5 flex items-center justify-center"
                  aria-label={`${count} new`}
                >
                  {count > 99 ? '99+' : count}
                </span>
              )}
            </Link>
          )
        })}
      </nav>

      <div className="px-2 pt-2 shrink-0" dir={rowDir}>
        <a href="/" className="flex items-center px-2 py-2.5 rounded-xl text-white/70 hover:bg-dp2-primary-dark hover:text-white transition-all text-[14.5px] font-sans">
          <ArrowLeftCircle size={17} className="me-3 shrink-0" /> {t('nav.backToWebsite')}
        </a>
      </div>

      {/* Logout -- a plain row like every other nav item, not a full-width
          red slab (recheck, 2026-12-23: read as an alarming "something's
          wrong" button rather than an ordinary menu action). */}
      <div className="px-2 pt-2 mt-auto border-t border-white/10 shrink-0">
        <button onClick={handleLogout} className="w-full flex items-center px-2 py-2.5 rounded-xl text-red-300 hover:bg-dp2-primary-dark hover:text-red-200 transition-all text-[14.5px] font-sans font-semibold cursor-pointer">
          <LogOut size={17} className="me-3 shrink-0" /> {t('nav.logout')}
        </button>
      </div>
    </>
  )

  return (
    <>
      {/* E, Dec 27 fix order: this fixed-position sidebar hardcoded
          left: 0, so under Urdu's RTL layout it still sat on the left
          instead of the right. */}
      <aside className="hidden md:flex flex-col h-screen py-6 bg-dp2-primary border-e border-dp2-card-border w-[210px] z-50 print:hidden"
        style={isUrdu ? { position: "fixed", top: 0, right: 0, left: "auto" } : { position: "fixed", top: 0, left: 0, right: "auto" }}>
        <div className="px-4 mb-6">{profileBlock}</div>
        {renderSidebarNav(visibleMenuItems)}
      </aside>

      {/* z-[10000]/[10001] — the app's own nav has to beat anything any
          individual page does with z-index (a full-bleed map page's own
          drawer went up to z-[9999] fighting Leaflet's internal layers;
          the primary navigation should always win over page content when
          it's open, not need to be re-tuned every time some page pushes
          its own stacking higher). */}
      {mobileOpen && <div className="bg-black/50 z-[10000] md:hidden" style={{ position: 'fixed', top: 0, right: 0, bottom: 0, left: 0 }} onClick={onMobileClose} />}

      {/* Real bug, live on the installed Android app: this drawer is
          `fixed, top: 0`, so it doesn't inherit the safe-area padding
          the rest of the page applies via its own sticky wrapper (fixed
          elements are positioned against the viewport directly, not an
          ancestor's padded box) — the profile block rendered flush under
          the phone's own status bar. paddingTop keeps the green
          background at true top: 0 (still covers behind the status bar,
          no mismatched gap) while pushing the actual content below it. */}
      <aside
        style={{
          position: 'fixed',
          top: 0,
          ...(isUrdu ? { right: 0, left: 'auto' } : { left: 0, right: 'auto' }),
          paddingTop: 'env(safe-area-inset-top, 0px)',
          transform: mobileOpen ? 'translateX(0)' : (isUrdu ? 'translateX(100%)' : 'translateX(-100%)'),
        }}
        className="h-screen w-[260px] bg-dp2-primary z-[10001] md:hidden flex flex-col py-6 transition-transform duration-300 ease-in-out"
      >
        <div className="px-4 mb-6 flex items-start justify-between gap-2">
          <div className="flex-1 min-w-0">{profileBlock}</div>
          <button onClick={onMobileClose} className="text-white/80 hover:text-white p-1 cursor-pointer shrink-0" aria-label={t('g.closeMenu')}><X size={22} /></button>
        </div>
        {renderSidebarNav(collapseForMobile(visibleMenuItems))}
      </aside>
    </>
  )
}
