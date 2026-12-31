-- ============================================================================
-- SUPABASE DATABASE: FULL STANDARDIZATION AND REBUILD OF HIVE TOWERS
-- ============================================================================
-- Purpose: Ensures core tables exist, seeds baseline monitor records for the
-- four primary colonies, and rebuilds hive tower layer stacks (`bodies`) in a
-- standardized bottom-to-top order for both fixed and dynamic colonies.
--
-- Standardized hive tower layer order (bottom to top):
-- 1. Common base section for every hive tower:
--    - Layer 1: Bottom board (`bottom`)
--    - Layer 2: Pollen trap (`pollen_trap`, `dadant`) [initially inactive]
--    - Layer 3: Brood box (`brood_box`, `dadant`)
-- 2. Honey-collecting colony (Colony 1 / honey):
--    - 4x 1/2 Dadant honey supers (`honey`, `half_dadant`)
--    - Topped with roof (`roof`, `dadant`)
-- 3. Other colonies (Colonies 2, 3, 4 / nurse / reserve / propolis):
--    - Roof feeder (`feeder`, `dadant`) above the brood box
--    - Topped with roof (`roof`, `dadant`)
-- ============================================================================

-- 1. Ensure core `monitors` and `bodies` tables and indexes exist
CREATE TABLE IF NOT EXISTS public.monitors (
    mac_address TEXT PRIMARY KEY,
    hive_number TEXT NOT NULL,
    status TEXT DEFAULT 'green',
    family_function TEXT DEFAULT 'gyujto_mez',
    protocol TEXT,
    daily_varroa_drop NUMERIC DEFAULT 0.0,
    temp NUMERIC DEFAULT 34.5,
    humidity NUMERIC DEFAULT 60.0,
    weight NUMERIC DEFAULT 35.0,
    swarm_index NUMERIC DEFAULT 0.0,
    feeding_mode TEXT DEFAULT 'off',
    feeding_max_liters NUMERIC DEFAULT 1.0,
    feeding_interval_hours INTEGER DEFAULT 6,
    feeding_interval_days INTEGER DEFAULT 1,
    feeding_stop_sunset_min INTEGER DEFAULT 90,
    feeding_portion_liters NUMERIC DEFAULT 0.2,
    feeder_level_percent NUMERIC DEFAULT 0.0,
    feeder_calib_empty_mm INTEGER DEFAULT 200,
    feeder_calib_full_mm INTEGER DEFAULT 30,
    feeder_raw_distance_mm INTEGER DEFAULT 120,
    notes TEXT,
    updated_at TIMESTAMPTZ DEFAULT TIMEZONE('utc'::text, NOW())
);

CREATE TABLE IF NOT EXISTS public.bodies (
    id BIGSERIAL PRIMARY KEY,
    monitor_mac TEXT REFERENCES public.monitors(mac_address) ON DELETE CASCADE,
    body_type TEXT NOT NULL DEFAULT 'dadant',
    body_function TEXT NOT NULL DEFAULT 'honey',
    position_index INTEGER NOT NULL DEFAULT 1,
    is_active BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ DEFAULT TIMEZONE('utc'::text, NOW())
);

CREATE INDEX IF NOT EXISTS idx_bodies_mac ON public.bodies(monitor_mac);

-- 2. Seed baseline monitor records for the four primary colonies (idempotent upsert)
INSERT INTO public.monitors (mac_address, hive_number, status, family_function, feeding_mode, feeder_level_percent)
VALUES 
    ('AA:BB:CC:DD:EE:01', '1. Család (Méztermelő)', 'green', 'méz', 'off', 0.0),
    ('AA:BB:CC:DD:EE:02', '2. Család (Bővülő)', 'green', 'tartalék', 'auto_stim', 60.0),
    ('AA:BB:CC:DD:EE:03', '3. Család (Termelő)', 'green', 'propolisz', 'auto_stim', 60.0),
    ('AA:BB:CC:DD:EE:04', '4. Család (Dajka / Anyanevelő)', 'green', 'dajka', 'auto_stim', 60.0)
ON CONFLICT (mac_address) DO UPDATE SET 
    status = 'green',
    family_function = EXCLUDED.family_function;

-- 3. Delete existing `bodies` records for the target colonies to allow a clean rebuild
DELETE FROM public.bodies WHERE monitor_mac IN (
    'AA:BB:CC:DD:EE:01',
    'AA:BB:CC:DD:EE:02',
    'AA:BB:CC:DD:EE:03',
    'AA:BB:CC:DD:EE:04'
);

-- 4. Colony 1 (Honey Producer):
-- Bottom board + Pollen trap (dadant) + Brood box (dadant) + 4x Honey supers (1/2 dadant) + Roof (dadant)
INSERT INTO public.bodies (monitor_mac, body_type, body_function, position_index, is_active)
VALUES
    ('AA:BB:CC:DD:EE:01', 'bottom',      'bottom',      1, false),
    ('AA:BB:CC:DD:EE:01', 'dadant',      'pollen_trap', 2, false),
    ('AA:BB:CC:DD:EE:01', 'dadant',      'brood_box',   3, true),
    ('AA:BB:CC:DD:EE:01', 'half_dadant', 'honey',       4, true),
    ('AA:BB:CC:DD:EE:01', 'half_dadant', 'honey',       5, true),
    ('AA:BB:CC:DD:EE:01', 'half_dadant', 'honey',       6, true),
    ('AA:BB:CC:DD:EE:01', 'half_dadant', 'honey',       7, true),
    ('AA:BB:CC:DD:EE:01', 'dadant',      'roof',        8, false);

-- 5. Colony 2 (Expanding / Reserve):
-- Bottom board + Pollen trap (dadant) + Brood box (dadant) + Roof feeder (dadant) + Roof (dadant)
INSERT INTO public.bodies (monitor_mac, body_type, body_function, position_index, is_active)
VALUES
    ('AA:BB:CC:DD:EE:02', 'bottom', 'bottom',      1, false),
    ('AA:BB:CC:DD:EE:02', 'dadant', 'pollen_trap', 2, false),
    ('AA:BB:CC:DD:EE:02', 'dadant', 'brood_box',   3, true),
    ('AA:BB:CC:DD:EE:02', 'dadant', 'feeder',      4, true),
    ('AA:BB:CC:DD:EE:02', 'dadant', 'roof',        5, false);

-- 6. Colony 3 (Producer / Propolis):
-- Bottom board + Pollen trap (dadant) + Brood box (dadant) + Roof feeder (dadant) + Roof (dadant)
INSERT INTO public.bodies (monitor_mac, body_type, body_function, position_index, is_active)
VALUES
    ('AA:BB:CC:DD:EE:03', 'bottom', 'bottom',      1, false),
    ('AA:BB:CC:DD:EE:03', 'dadant', 'pollen_trap', 2, false),
    ('AA:BB:CC:DD:EE:03', 'dadant', 'brood_box',   3, true),
    ('AA:BB:CC:DD:EE:03', 'dadant', 'feeder',      4, true),
    ('AA:BB:CC:DD:EE:03', 'dadant', 'roof',        5, false);

-- 7. Colony 4 (Nurse / Queen Rearing):
-- Bottom board + Pollen trap (dadant) + Brood box (dadant) + Roof feeder (dadant) + Roof (dadant)
INSERT INTO public.bodies (monitor_mac, body_type, body_function, position_index, is_active)
VALUES
    ('AA:BB:CC:DD:EE:04', 'bottom', 'bottom',      1, false),
    ('AA:BB:CC:DD:EE:04', 'dadant', 'pollen_trap', 2, false),
    ('AA:BB:CC:DD:EE:04', 'dadant', 'brood_box',   3, true),
    ('AA:BB:CC:DD:EE:04', 'dadant', 'feeder',      4, true),
    ('AA:BB:CC:DD:EE:04', 'dadant', 'roof',        5, false);

-- 8. Dynamic block: automatically standardize tower layouts for any other monitors in the database
-- Classifies each remaining hive as a honey-producing colony or standard/feeding colony
-- based on `family_function` and `hive_number`, then rebuilds its `bodies` stack accordingly.
DO $$
DECLARE
    rec RECORD;
    is_honey_colony BOOLEAN;
BEGIN
    -- Iterate over all monitors outside the four hardcoded primary MAC addresses
    FOR rec IN SELECT mac_address, hive_number, family_function FROM public.monitors
               WHERE mac_address NOT IN ('AA:BB:CC:DD:EE:01', 'AA:BB:CC:DD:EE:02', 'AA:BB:CC:DD:EE:03', 'AA:BB:CC:DD:EE:04')
    LOOP
        -- Clear existing tower layers before inserting the standardized stack
        DELETE FROM public.bodies WHERE monitor_mac = rec.mac_address;

        -- Determine whether this colony should receive honey supers instead of a roof feeder
        is_honey_colony := (
            LOWER(COALESCE(rec.family_function, '')) IN ('méz', 'mez', 'gyujto_mez', 'méztermelő') OR
            LOWER(rec.hive_number) LIKE '%méz%' OR
            LOWER(rec.hive_number) LIKE '%termelő%'
        );

        -- Base tower stack (Bottom board + Pollen trap + Brood box)
        INSERT INTO public.bodies (monitor_mac, body_type, body_function, position_index, is_active)
        VALUES
            (rec.mac_address, 'bottom', 'bottom',      1, false),
            (rec.mac_address, 'dadant', 'pollen_trap', 2, false),
            (rec.mac_address, 'dadant', 'brood_box',   3, true);

        IF is_honey_colony THEN
            -- Honey colony upper stack: 4x 1/2 Dadant honey supers + Roof
            INSERT INTO public.bodies (monitor_mac, body_type, body_function, position_index, is_active)
            VALUES
                (rec.mac_address, 'half_dadant', 'honey', 4, true),
                (rec.mac_address, 'half_dadant', 'honey', 5, true),
                (rec.mac_address, 'half_dadant', 'honey', 6, true),
                (rec.mac_address, 'half_dadant', 'honey', 7, true),
                (rec.mac_address, 'dadant',      'roof',  8, false);
        ELSE
            -- Non-honey colony upper stack: Roof feeder + Roof
            INSERT INTO public.bodies (monitor_mac, body_type, body_function, position_index, is_active)
            VALUES
                (rec.mac_address, 'dadant', 'feeder', 4, true),
                (rec.mac_address, 'dadant', 'roof',   5, false);
        END IF;
    END LOOP;
END $$;
