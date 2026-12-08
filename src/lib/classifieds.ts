// Shared by the classifieds list page and the per-listing detail page —
// same category-specific "second line" (cow's age/weight, a phone's
// brand/model/condition, land's size) so both surfaces read it the
// same way.
export interface ClassifiedDetailFields {
  category: string
  animal_type: string | null; animal_age_stage: string | null; animal_weight_kg: number | null
  brand: string | null; model: string | null; item_condition: string | null; specifications: string | null
  vehicle_year: number | null; vehicle_mileage_km: number | null
  land_size: number | null; land_size_unit: string | null
}

export function fmtNum(n: number) {
  return Number(n).toLocaleString()
}

export function classifiedDetailLine(t: (key: string) => string, l: ClassifiedDetailFields): string | null {
  if (l.category === 'animals') {
    const parts = [l.animal_type && t(`cl.animal.${l.animal_type}`), l.animal_age_stage && t(`cl.ageStage.${l.animal_age_stage}`), l.animal_weight_kg != null && `${fmtNum(l.animal_weight_kg)} kg`]
    return parts.filter(Boolean).join(' · ') || null
  }
  if (l.category === 'electronics' || l.category === 'vehicles') {
    const parts = [l.brand, l.model, l.vehicle_year, l.item_condition && t(`cl.condition.${l.item_condition}`), l.vehicle_mileage_km != null && `${fmtNum(l.vehicle_mileage_km)} km`]
    return parts.filter(Boolean).join(' · ') || null
  }
  if (l.category === 'land' && l.land_size != null) {
    return `${fmtNum(l.land_size)} ${t(`cl.unit.${l.land_size_unit}`)}`
  }
  return null
}
