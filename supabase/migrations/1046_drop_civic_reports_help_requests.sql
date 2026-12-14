-- Cleanup for migration 1045: civic_reports and help_requests are fully
-- replaced by community_reports -- data migrated, every portal/admin/
-- public page repointed (confirmed via a full source search: no code
-- reference to either table name remains anywhere, only two historical
-- comments). Dropping rather than leaving them as dead orphaned tables.
DROP TABLE IF EXISTS civic_reports;
DROP TABLE IF EXISTS help_requests;
