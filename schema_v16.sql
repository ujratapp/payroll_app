-- UJRAT database update v16: separate update channel for the new "UJRAT Staff" app.
-- Supabase > SQL Editor > New query > paste > Run. Safe to run again.
alter table public.app_versions drop constraint if exists app_versions_platform_check;
alter table public.app_versions add constraint app_versions_platform_check
  check (platform in ('windows', 'android', 'android_staff'));
