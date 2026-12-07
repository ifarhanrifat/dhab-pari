-- Migration 997: Actually wire up connection_templates.
--
-- Found during the Inventory & Services backend audit: connection_templates/
-- connection_template_items (migration 027) were built with a stated purpose
-- — "the bundle of inventory items + services that gets auto-applied when a
-- new consumer's connection count is set" — and have a full CRUD UI (the
-- Inventory page's Templates tab, including a "default" bundle and a
-- per-connection cost total), but nothing anywhere ever reads them to apply
-- to a real connection or bill. A later, narrower mechanism
-- (is_connection_essential, migration 069) covers part of the same ground
-- for inventory items only and is the one actually wired into
-- /admin/connections today. This migration extends connection_request_items
-- (migration 068) to also carry service lines, so the default template's
-- lines — of either type — can be seeded onto a new connection request
-- alongside the existing essential-items checklist, same as the inventory
-- lines already can.
--
-- inventory_item_id was NOT NULL (inventory-only); relaxed to nullable with
-- a type-discriminated CHECK, exactly mirroring bill_line_items' own
-- item_type/inventory_item_id/service_item_id pattern (migration 028) so a
-- connection request's checklist and the bill it eventually produces agree
-- on how a line is shaped.

ALTER TABLE connection_request_items ALTER COLUMN inventory_item_id DROP NOT NULL;
ALTER TABLE connection_request_items ADD COLUMN IF NOT EXISTS item_type varchar NOT NULL DEFAULT 'inventory' CHECK (item_type IN ('inventory', 'service'));
ALTER TABLE connection_request_items ADD COLUMN IF NOT EXISTS service_item_id uuid REFERENCES service_items(id);
ALTER TABLE connection_request_items ADD CONSTRAINT connection_request_items_type_check CHECK (
  (item_type = 'inventory' AND inventory_item_id IS NOT NULL AND service_item_id IS NULL) OR
  (item_type = 'service' AND service_item_id IS NOT NULL AND inventory_item_id IS NULL)
);
