-- Security review finding (Batch 1 item 4): shop_products_update's
-- USING clause was `(tenant_id = my_tenant_id()) AND (true)` -- no
-- ownership check at all -- while its own WITH CHECK clause requires
-- current_admin_permission('manage_parties') OR user_manages_shop
-- (shop_id). USING governs which EXISTING rows an UPDATE may target;
-- WITH CHECK only governs the resulting row. Since USING let anyone
-- in the tenant target ANY shop's product, a user managing shop A
-- could run UPDATE shop_products SET shop_id = '<shop A>' WHERE id =
-- '<shop B''s product>' -- WITH CHECK passes because the NEW row's
-- shop_id (shop A) is one they manage, silently stealing shop B's
-- product into shop A's inventory. Every sibling *_delete policy on
-- these same tables already has the correct ownership-aware USING;
-- this just brings each *_update policy's USING in line with its own
-- WITH CHECK (and its sibling _delete policy).
--
-- Grep across every "_update" policy with this USING (true) /
-- ownership-checked WITH CHECK asymmetry turned up two more real
-- instances beyond the four named in the review (packs, product
-- media, khata/shop_customers): vehicle_media_update and
-- weekend_share_offers_update have the exact same hole for vehicle
-- owners (steal another owner's vehicle photo/weekend-share-offer by
-- reassigning vehicle_id to a vehicle you own). Fixed here too.
--
-- Verified against LIVE policy text, not the migration files, which
-- had already drifted: vehicle_media_update's live USING is just
-- `true` (no tenant_id at all -- a user in tenant A could retarget
-- tenant B's vehicle_media rows) and its live WITH CHECK has gained
-- `OR can_manage_vehicle(vehicle_id)` that no migration file has
-- ever captured. Restored tenant scoping on both clauses here while
-- keeping that can_manage_vehicle addition; every other policy below
-- only has its USING clause changed, WITH CHECK is untouched.

ALTER POLICY "shop_products_update" ON shop_products
  USING ((tenant_id = my_tenant_id()) AND (current_admin_permission('manage_parties') OR user_manages_shop(shop_id)));

ALTER POLICY "shop_customers_owner_update" ON shop_customers
  USING ((tenant_id = my_tenant_id()) AND (current_admin_permission('manage_parties') OR user_manages_shop(shop_id)));

ALTER POLICY "shop_product_packs_update" ON shop_product_packs
  USING ((tenant_id = my_tenant_id()) AND (current_admin_permission('manage_parties') OR EXISTS (
    SELECT 1 FROM shop_products p WHERE p.id = shop_product_packs.shop_product_id AND user_manages_shop(p.shop_id)
  )));

ALTER POLICY "product_media_update" ON product_media
  USING ((tenant_id = my_tenant_id()) AND (current_admin_permission('manage_parties') OR EXISTS (
    SELECT 1 FROM shop_products p WHERE p.id = product_media.product_id AND user_manages_shop(p.shop_id)
  )));

ALTER POLICY "vehicle_media_update" ON vehicle_media
  USING ((tenant_id = my_tenant_id()) AND (current_admin_permission('manage_parties') OR EXISTS (
    SELECT 1 FROM vehicles v WHERE v.id = vehicle_media.vehicle_id AND v.portal_user_id = current_portal_user_id()
  ) OR can_manage_vehicle(vehicle_id)))
  WITH CHECK ((tenant_id = my_tenant_id()) AND (current_admin_permission('manage_parties') OR EXISTS (
    SELECT 1 FROM vehicles v WHERE v.id = vehicle_media.vehicle_id AND v.portal_user_id = current_portal_user_id()
  ) OR can_manage_vehicle(vehicle_id)));

ALTER POLICY "weekend_share_offers_update" ON weekend_share_offers
  USING ((tenant_id = my_tenant_id()) AND (current_admin_permission('manage_parties') OR EXISTS (
    SELECT 1 FROM vehicles v WHERE v.id = weekend_share_offers.vehicle_id AND v.portal_user_id = current_portal_user_id()
  )));
