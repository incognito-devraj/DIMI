-- The app no longer stores or syncs merchant category rules. The remote table
-- is empty, so remove this obsolete schema object without touching finance
-- transactions or the historical migration that originally created it.
drop table if exists public.dim_merchant_category_rules;
