// job_listings.category — one place every surface (post-job, admin jobs,
// the real public /jobs page, and Home2's job board preview) agrees on
// the category list and its Urdu translation. Real gap found 2026-12-09:
// the public /jobs page and the Home2 preview card both rendered the raw
// English enum value with no translation at all, even though post-job
// and admin/jobs already had this exact mapping — just duplicated, never
// shared, so the fix never reached the other two.
export const JOB_CATEGORIES = ['plumber', 'electrician', 'mason', 'carpenter', 'painter', 'laborer', 'driver', 'tailor', 'cook', 'tutor', 'mechanic', 'other']

export const JOB_CATEGORY_KEY: Record<string, string> = {
  plumber: 'p.catPlumber', electrician: 'p.catElectrician', mason: 'p.catMason', carpenter: 'p.catCarpenter',
  painter: 'p.catPainter', laborer: 'p.catLaborer', driver: 'p.catDriver', tailor: 'p.catTailor',
  cook: 'p.catCook', tutor: 'p.catTutor', mechanic: 'p.catMechanic', other: 'p.catOther',
}
