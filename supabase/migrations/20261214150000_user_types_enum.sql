-- Hadera Next · user types (1 of 2): the new values of app_role, and nothing else.
-- A value added to an enum cannot be used in the transaction that adds it (Postgres: "unsafe use of new value"). Supabase's
-- migration runner applies each file in one transaction, so the values are added here and used only from the next file
-- (20261214160000_user_types.sql). ADD VALUE IF NOT EXISTS: safe to run again. Changes no data.
--   board         חבר הנהלה          (view only, all teams)
--   scout         סקאוטינג ואנליזה   (all teams)
--   sporting      מנהל מקצועי        (all teams)
--   team_manager  מנהל קבוצה         (scoped to teams)
--   medical       צוות רפואי         (all, or the teams set)
alter type public.app_role add value if not exists 'board';
alter type public.app_role add value if not exists 'scout';
alter type public.app_role add value if not exists 'sporting';
alter type public.app_role add value if not exists 'team_manager';
alter type public.app_role add value if not exists 'medical';

select public.lock_api();
