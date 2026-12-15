-- ====================================================================
-- KAIRON V5: SAGLIK & REFAKATCI (SU ICME + ESNEME) AYRI ARALIK SUTUNLARI
-- ====================================================================
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS care_interval_min int DEFAULT 30;
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS care_water_min int DEFAULT 30;
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS care_stretch_min int DEFAULT 45;
