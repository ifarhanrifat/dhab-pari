-- Migration 1006: let a super admin exempt a specific publisher from the
-- new content-approval gate (migration 1003), 2026-12-08.
--
-- Real ask: "can super admin allow the publishers to post without
-- approval too?" -- a per-account override, not a blanket one, since
-- the whole point of 1003 was that a publisher's content needs review
-- by default.
ALTER TABLE admin_users ADD COLUMN IF NOT EXISTS trusted_publisher boolean NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION gate_publisher_content() RETURNS trigger AS $$
DECLARE v_admin_id uuid; v_trusted boolean;
BEGIN
  SELECT id, (role IN ('super_admin', 'admin') OR secondary_role IN ('super_admin', 'admin') OR trusted_publisher)
    INTO v_admin_id, v_trusted
    FROM admin_users WHERE auth_user_id = auth.uid() AND is_active = true LIMIT 1;

  NEW.created_by_admin_user_id := v_admin_id;

  IF v_trusted IS DISTINCT FROM true THEN
    NEW.moderation_status := 'pending';
    IF TG_TABLE_NAME = 'village_events' THEN
      NEW.is_active := false;
    ELSE
      NEW.is_published := false;
    END IF;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Real gap found while building this: trg_admin_users_guard() (its self-
-- edit block list, last touched migration 367) never covered
-- can_publish_news/videos/gallery/ticker/jobs/poetry/blog at all -- any
-- publisher could already self-grant their own publishing areas via a
-- direct table write, RLS alone never having blocked it (update_admin_users'
-- WITH CHECK only ever restricted escalating to super_admin). trusted_publisher
-- is the same class of grant and would have inherited the identical hole, so
-- both are closed here together rather than leaving the old gap half-fixed.
CREATE OR REPLACE FUNCTION trg_admin_users_guard() RETURNS trigger AS $$
BEGIN
  IF NEW.role = 'super_admin' AND OLD.role IS DISTINCT FROM 'super_admin' AND current_admin_role() != 'super_admin' THEN
    RAISE EXCEPTION 'Only a super admin can grant the super_admin role.';
  END IF;

  IF NEW.auth_user_id = auth.uid() AND (
    NEW.role IS DISTINCT FROM OLD.role
    OR NEW.can_post_transactions IS DISTINCT FROM OLD.can_post_transactions
    OR NEW.can_edit_transactions IS DISTINCT FROM OLD.can_edit_transactions
    OR NEW.can_delete_transactions IS DISTINCT FROM OLD.can_delete_transactions
    OR NEW.can_view_reports IS DISTINCT FROM OLD.can_view_reports
    OR NEW.can_approve_transactions IS DISTINCT FROM OLD.can_approve_transactions
    OR NEW.can_manage_parties IS DISTINCT FROM OLD.can_manage_parties
    OR NEW.can_manage_accounts IS DISTINCT FROM OLD.can_manage_accounts
    OR NEW.can_edit_accounts IS DISTINCT FROM OLD.can_edit_accounts
    OR NEW.can_delete_accounts IS DISTINCT FROM OLD.can_delete_accounts
    OR NEW.can_restore_deleted IS DISTINCT FROM OLD.can_restore_deleted
    OR NEW.can_invite_users IS DISTINCT FROM OLD.can_invite_users
    OR NEW.access_water_supply IS DISTINCT FROM OLD.access_water_supply
    OR NEW.access_donors_projects IS DISTINCT FROM OLD.access_donors_projects
    OR NEW.can_collect_payments IS DISTINCT FROM OLD.can_collect_payments
    OR NEW.assigned_sectors IS DISTINCT FROM OLD.assigned_sectors
    OR NEW.assigned_training_program_ids IS DISTINCT FROM OLD.assigned_training_program_ids
    OR NEW.can_publish_news IS DISTINCT FROM OLD.can_publish_news
    OR NEW.can_publish_videos IS DISTINCT FROM OLD.can_publish_videos
    OR NEW.can_publish_gallery IS DISTINCT FROM OLD.can_publish_gallery
    OR NEW.can_publish_ticker IS DISTINCT FROM OLD.can_publish_ticker
    OR NEW.can_publish_jobs IS DISTINCT FROM OLD.can_publish_jobs
    OR NEW.can_publish_poetry IS DISTINCT FROM OLD.can_publish_poetry
    OR NEW.can_publish_blog IS DISTINCT FROM OLD.can_publish_blog
    OR NEW.trusted_publisher IS DISTINCT FROM OLD.trusted_publisher
  ) THEN
    RAISE EXCEPTION 'You cannot change your own role or permissions.';
  END IF;

  -- trusted_publisher specifically is a super-admin-only grant even when
  -- editing someone ELSE's row -- update_admin_users already lets a plain
  -- admin with invite_users edit another non-super-admin user, and this
  -- flag is a step beyond ordinary publishing areas (it waives the
  -- approval queue entirely), so it stays super-admin-only regardless of
  -- whose row is being edited.
  IF NEW.trusted_publisher IS DISTINCT FROM OLD.trusted_publisher AND current_admin_role() != 'super_admin' THEN
    RAISE EXCEPTION 'Only a super admin can exempt a publisher from content review.';
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
