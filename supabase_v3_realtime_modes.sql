-- ====================================================================
-- KAIRON V3: REALTIME, DONANIM ANAHTARLARI, POMODORO VE YEREL AG (LAN)
-- ====================================================================

-- 1. robot_state tablosuna opsiyonel V3 alanlari (donanim ayarlari + IP + pomodoro)
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS mic_enabled boolean DEFAULT true;
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS speaker_enabled boolean DEFAULT true;
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS servo_enabled boolean DEFAULT true;
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS pomodoro_work_min int DEFAULT 25;
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS pomodoro_break_min int DEFAULT 5;
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS local_ip text DEFAULT '';

-- 2. pc_agent_state tablosuna LAN IP ve port bilgisi
ALTER TABLE pc_agent_state ADD COLUMN IF NOT EXISTS local_ip text DEFAULT '';
ALTER TABLE pc_agent_state ADD COLUMN IF NOT EXISTS local_port int DEFAULT 8765;

-- 3. app_inbox ve sensor_logs RLS guvencesi (robot anon ile alert/log yazabilsin)
ALTER TABLE app_inbox ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS app_inbox_anon_insert ON app_inbox;
CREATE POLICY app_inbox_anon_insert ON app_inbox FOR INSERT TO anon WITH CHECK (true);

-- 4. Realtime yayinina tum kritik tablolari ekle
DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE robot_state;
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE followups;
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE pc_commands;
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE sensor_logs;
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE app_inbox;
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE pc_agent_state;
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

-- 5. Varsayilan degerleri guncelle
UPDATE robot_state
SET
  mic_enabled = COALESCE(mic_enabled, true),
  speaker_enabled = COALESCE(speaker_enabled, true),
  servo_enabled = COALESCE(servo_enabled, true),
  pomodoro_work_min = COALESCE(pomodoro_work_min, 25),
  pomodoro_break_min = COALESCE(pomodoro_break_min, 5),
  local_ip = COALESCE(local_ip, '')
WHERE id = 1;
