-- Part A item 4 (car route-sharing fixes, Dec 30 order): "QA: one QA
-- car owner (qatestrider2 + a test car on an is_test record, no
-- documents) so this can be tested live."
--
-- qatestrider2 ("QA Test Rider Two") already exists as a portal user
-- -- a car-share driver is just any portal_user with an approved,
-- active, non-fleet vehicle (vehicles.portal_user_id, no fleet_id),
-- same as the Part A order's own context note describes. This gives
-- that existing account a second role: a car to post trips from,
-- modeled on a real working non-fleet car already live (same category
-- -- "Economy Car — AC", vehicle_kind 'car' -- same tenant, same
-- is_online/allows_out_of_city/ride-eligible shape) so place_trip_offer
-- works for it with no further setup. is_test = true (the column
-- already exists, migration 1131); no vehicle_documents rows inserted
-- at all, matching "no documents" literally.
--
-- NOT applied by this file alone -- per the order ("write the QA car
-- owner setup as a migration and don't apply it"), this stays
-- unapplied with the rest of Round 7/Part A until Rizwan's go.
INSERT INTO vehicles (
  portal_user_id, tenant_id, vehicle_number, vehicle_type, model, color,
  category_id, total_seats, has_ac, is_electric, allows_out_of_city,
  is_online, is_active, is_test, owner_name, offers_hourly, offers_shadi
)
SELECT
  pu.id, pu.tenant_id, 'QA-CAR-01', 'Economy Car — AC', 'Toyota Corolla', 'White',
  '51d23222-d919-4813-9ab0-3d096eccf63b', 4, true, false, true,
  true, true, true, pu.full_name, false, false
FROM portal_users pu
WHERE pu.username = 'qatestrider2'
  AND NOT EXISTS (SELECT 1 FROM vehicles v WHERE v.vehicle_number = 'QA-CAR-01');
