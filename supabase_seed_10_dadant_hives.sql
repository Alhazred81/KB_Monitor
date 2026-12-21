-- ============================================================================
-- 10 db tiszta Dadant kaptár beszúrása a Supabase-be (idempotens szkript)
-- Torony minden kaptárnál:
--   1. Aljdeszka (bottom)
--   2. Pollengyűjtő (pollen_trap, dadant)
--   3. Fészekfiók (brood_box, dadant)
--   4. Tető (roof, dadant)
-- ============================================================================

INSERT INTO public.monitors (
  mac_address,
  hive_number,
  status,
  family_function,
  latitude,
  longitude,
  entrance_heading,
  feeding_mode,
  feeder_level_percent,
  updated_at,
  tower_updated_at
)
VALUES
  ('AA:BB:CC:DD:EE:01', '1. Család',  'green', 'tartalék', 37.422500, -122.084500, 180, 'off', 0, NOW(), NOW()),
  ('AA:BB:CC:DD:EE:02', '2. Család',  'green', 'tartalék', 37.422500, -122.084380, 180, 'off', 0, NOW(), NOW()),
  ('AA:BB:CC:DD:EE:03', '3. Család',  'green', 'tartalék', 37.422500, -122.084260, 180, 'off', 0, NOW(), NOW()),
  ('AA:BB:CC:DD:EE:04', '4. Család',  'green', 'tartalék', 37.422500, -122.084140, 180, 'off', 0, NOW(), NOW()),
  ('AA:BB:CC:DD:EE:05', '5. Család',  'green', 'tartalék', 37.422500, -122.084020, 180, 'off', 0, NOW(), NOW()),
  ('AA:BB:CC:DD:EE:06', '6. Család',  'green', 'tartalék', 37.422640, -122.084500, 180, 'off', 0, NOW(), NOW()),
  ('AA:BB:CC:DD:EE:07', '7. Család',  'green', 'tartalék', 37.422640, -122.084380, 180, 'off', 0, NOW(), NOW()),
  ('AA:BB:CC:DD:EE:08', '8. Család',  'green', 'tartalék', 37.422640, -122.084260, 180, 'off', 0, NOW(), NOW()),
  ('AA:BB:CC:DD:EE:09', '9. Család',  'green', 'tartalék', 37.422640, -122.084140, 180, 'off', 0, NOW(), NOW()),
  ('AA:BB:CC:DD:EE:0A', '10. Család', 'green', 'tartalék', 37.422640, -122.084020, 180, 'off', 0, NOW(), NOW())
ON CONFLICT (mac_address) DO UPDATE SET
  hive_number      = EXCLUDED.hive_number,
  status           = EXCLUDED.status,
  family_function  = EXCLUDED.family_function,
  latitude         = EXCLUDED.latitude,
  longitude        = EXCLUDED.longitude,
  entrance_heading = EXCLUDED.entrance_heading,
  feeding_mode     = EXCLUDED.feeding_mode,
  updated_at       = NOW(),
  tower_updated_at = NOW();

-- Régi torony-elemek cseréje ezen a 10 tesztkaptáron
DELETE FROM public.bodies
WHERE monitor_mac IN (
  'AA:BB:CC:DD:EE:01','AA:BB:CC:DD:EE:02','AA:BB:CC:DD:EE:03','AA:BB:CC:DD:EE:04','AA:BB:CC:DD:EE:05',
  'AA:BB:CC:DD:EE:06','AA:BB:CC:DD:EE:07','AA:BB:CC:DD:EE:08','AA:BB:CC:DD:EE:09','AA:BB:CC:DD:EE:0A'
);

INSERT INTO public.bodies (monitor_mac, name, code, body_type, body_function, position_index, status, is_active)
SELECT
  m.mac_address,
  e.name,
  m.mac_address || '_' || e.code_suffix,
  e.body_type,
  e.body_function,
  e.pos,
  'green',
  e.is_active
FROM (
  VALUES
    ('AA:BB:CC:DD:EE:01'),
    ('AA:BB:CC:DD:EE:02'),
    ('AA:BB:CC:DD:EE:03'),
    ('AA:BB:CC:DD:EE:04'),
    ('AA:BB:CC:DD:EE:05'),
    ('AA:BB:CC:DD:EE:06'),
    ('AA:BB:CC:DD:EE:07'),
    ('AA:BB:CC:DD:EE:08'),
    ('AA:BB:CC:DD:EE:09'),
    ('AA:BB:CC:DD:EE:0A')
) AS m(mac_address)
CROSS JOIN (
  VALUES
    (1, 'Aljdeszka',    'BOT',    'bottom',  'bottom',      false),
    (2, 'Pollengyűjtő', 'POLLEN', 'dadant',  'pollen_trap', false),
    (3, 'Fészekfiók',   'BROOD',  'dadant',  'brood_box',   true),
    (4, 'Tető',         'ROOF',   'dadant',  'roof',        false)
) AS e(pos, name, code_suffix, body_type, body_function, is_active);
