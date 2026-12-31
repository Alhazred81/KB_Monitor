-- ============================================================================
-- SUPABASE MIGRATION: HIVE BODY STATUS & UPDATE TIMESTAMP TRACKING
-- ============================================================================
-- Purpose: Adds `status_updated_at` and `updated_at` columns to `public.bodies`
-- to track elapsed durations for bee escapement (24h) and bottom-board
-- inspection (3-day) workflows, and backfills existing active/escapement rows.
-- Run in the Supabase Dashboard -> SQL Editor.
-- ============================================================================

-- Add timestamp columns for tracking body state changes and record updates
ALTER TABLE public.bodies
  ADD COLUMN IF NOT EXISTS status_updated_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT now();

-- Backfill start timestamps for existing active hive boxes or bee escapements
UPDATE public.bodies
SET status_updated_at = COALESCE(status_updated_at, created_at, updated_at, now())
WHERE status_updated_at IS NULL
  AND (body_function = 'escapement' OR is_active = true);
