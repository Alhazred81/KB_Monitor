-- ============================================================================
-- SUPABASE DATABASE SCHEMA: ROOF FEEDER, SYRUP DOSING & ULTRASONIC CALIBRATION
-- ============================================================================
-- Purpose: Extends the `monitors` table with roof-feeder dosing, scheduling,
-- and ultrasonic level-calibration columns, creates supporting hive-management
-- tables (`bodies`, `treatments`, `history_logs`, `syrup_pumps`, `queens`),
-- enables Row Level Security (RLS), and cleans up legacy permissive policies.
-- ============================================================================

-- 1. Extend `monitors` with feeder configuration, dosing, and ultrasonic sensor calibration fields
-- (Stores feeding mode, dosing limits/intervals, sunset cutoff, and empty/full calibration distances)
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeding_mode TEXT DEFAULT 'off';
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeding_max_liters NUMERIC DEFAULT 1.0;
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeding_interval_hours INTEGER DEFAULT 6;
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeding_interval_days INTEGER DEFAULT 1;
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeding_stop_sunset_min INTEGER DEFAULT 90;
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeding_portion_liters NUMERIC DEFAULT 0.2;
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeder_level_percent NUMERIC DEFAULT 0.0;
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeder_calib_empty_mm INTEGER DEFAULT 200;
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeder_calib_full_mm INTEGER DEFAULT 30;
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS feeder_raw_distance_mm INTEGER DEFAULT 200;
ALTER TABLE public.monitors ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT TIMEZONE('utc'::text, NOW());

-- 2. Hive tower elements table (`bodies`)
-- Stores brood boxes, honey supers, roof feeders, bottom boards, vents, pollen traps, and roofs.
CREATE TABLE IF NOT EXISTS public.bodies (
    id BIGSERIAL PRIMARY KEY,
    monitor_mac TEXT REFERENCES public.monitors(mac_address) ON DELETE CASCADE,
    body_type TEXT NOT NULL DEFAULT 'dadant',       -- e.g. hunor, dadant, 1/2 dadant
    body_function TEXT NOT NULL DEFAULT 'honey',    -- brood_box, honey, feeder, roof_feeder, bottom, vent, roof, pollen_trap
    position_index INTEGER NOT NULL DEFAULT 1,     -- Vertical stack order from bottom to top
    is_active BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ DEFAULT TIMEZONE('utc'::text, NOW())
);

-- Index for fast per-hive tower lookups
CREATE INDEX IF NOT EXISTS idx_bodies_mac ON public.bodies(monitor_mac);

-- 3. Treatments and feeding schedule/history (`treatments`)
CREATE TABLE IF NOT EXISTS public.treatments (
    id BIGSERIAL PRIMARY KEY,
    monitor_mac TEXT REFERENCES public.monitors(mac_address) ON DELETE CASCADE,
    treatment_type TEXT NOT NULL,                  -- e.g. syrup feeding, oxalic acid treatment
    scheduled_date DATE NOT NULL DEFAULT CURRENT_DATE,
    is_completed BOOLEAN NOT NULL DEFAULT false,
    dosage TEXT,                                   -- e.g. '1.5 liter'
    notes TEXT,
    created_at TIMESTAMPTZ DEFAULT TIMEZONE('utc'::text, NOW())
);

-- 4. Apiary event audit log (`history_logs`)
CREATE TABLE IF NOT EXISTS public.history_logs (
    id BIGSERIAL PRIMARY KEY,
    monitor_mac TEXT REFERENCES public.monitors(mac_address) ON DELETE CASCADE,
    event_type TEXT NOT NULL,                      -- e.g. feeding, calibration, varroa check
    description TEXT NOT NULL,
    metadata JSONB DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ DEFAULT TIMEZONE('utc'::text, NOW())
);

-- 5. Central syrup pump and main tank state (`syrup_pumps`)
CREATE TABLE IF NOT EXISTS public.syrup_pumps (
    id TEXT PRIMARY KEY,
    tank_capacity_liters NUMERIC DEFAULT 100.0,
    total_pumped_liters NUMERIC DEFAULT 0.0,
    last_status TEXT DEFAULT 'Készenlét',
    updated_at TIMESTAMPTZ DEFAULT TIMEZONE('utc'::text, NOW())
);

-- Seed initial record for the central main syrup tank if not already present
INSERT INTO public.syrup_pumps (id, tank_capacity_liters, total_pumped_liters, last_status)
VALUES ('PUMP_MAIN', 100.0, 0.0, 'Készenlétben (100L tele)')
ON CONFLICT (id) DO NOTHING;

-- 6. Queen bee registry (`queens`)
CREATE TABLE IF NOT EXISTS public.queens (
    queen_number TEXT PRIMARY KEY,
    origin TEXT DEFAULT 'Ismeretlen',
    birth_year INTEGER DEFAULT 2026,
    status TEXT DEFAULT 'Aktív',
    created_at TIMESTAMPTZ DEFAULT TIMEZONE('utc'::text, NOW())
);

-- ============================================================================
-- PERMISSIONS & SECURITY (ROW LEVEL SECURITY - RLS)
-- ============================================================================
-- Enable RLS on all tables created/extended by this schema script.
-- Actual access policies are applied by the centralized hardening migration.

ALTER TABLE public.monitors ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bodies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.treatments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.history_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.syrup_pumps ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.queens ENABLE ROW LEVEL SECURITY;

-- Remove legacy open "Anon ... read/write" policies; RLS policies are managed by the central hardening migration
DO $$ 
BEGIN
    DROP POLICY IF EXISTS "Anon monitors read/write" ON public.monitors;
    DROP POLICY IF EXISTS "Anon bodies read/write" ON public.bodies;
    DROP POLICY IF EXISTS "Anon treatments read/write" ON public.treatments;
    DROP POLICY IF EXISTS "Anon history read/write" ON public.history_logs;
    DROP POLICY IF EXISTS "Anon pumps read/write" ON public.syrup_pumps;
    DROP POLICY IF EXISTS "Anon queens read/write" ON public.queens;
END $$;
