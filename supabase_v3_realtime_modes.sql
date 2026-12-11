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

-- 2. pc_agent_state tablosuna LAN IP, port ve Wake-on-LAN MAC adresi
ALTER TABLE pc_agent_state ADD COLUMN IF NOT EXISTS local_ip text DEFAULT '';
ALTER TABLE pc_agent_state ADD COLUMN IF NOT EXISTS local_port int DEFAULT 8765;
ALTER TABLE pc_agent_state ADD COLUMN IF NOT EXISTS mac_address text DEFAULT '';

-- 3. app_inbox ve pc_commands RLS guvencesi
ALTER TABLE app_inbox ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS app_inbox_anon_insert ON app_inbox;
CREATE POLICY app_inbox_anon_insert ON app_inbox FOR INSERT TO anon WITH CHECK (true);

ALTER TABLE pc_commands ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS pc_commands_auth_select ON pc_commands;
CREATE POLICY pc_commands_auth_select ON pc_commands
  FOR SELECT TO authenticated USING (user_id = auth.uid() OR user_id IS NULL);
DROP POLICY IF EXISTS pc_commands_auth_insert ON pc_commands;
CREATE POLICY pc_commands_auth_insert ON pc_commands
  FOR INSERT TO authenticated WITH CHECK (user_id = auth.uid() OR user_id IS NULL);
DROP POLICY IF EXISTS pc_commands_auth_update ON pc_commands;
CREATE POLICY pc_commands_auth_update ON pc_commands
  FOR UPDATE TO authenticated USING (user_id = auth.uid() OR user_id IS NULL);
DROP POLICY IF EXISTS pc_commands_auth_delete ON pc_commands;
CREATE POLICY pc_commands_auth_delete ON pc_commands
  FOR DELETE TO authenticated USING (user_id = auth.uid() OR user_id IS NULL);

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

-- 5. Varsayilan degerleri guncelle ve takili komutlari temizle
UPDATE robot_state
SET
  active_mode = COALESCE(NULLIF(active_mode, 0), 65),
  mic_enabled = COALESCE(mic_enabled, true),
  speaker_enabled = COALESCE(speaker_enabled, true),
  servo_enabled = COALESCE(servo_enabled, true),
  pomodoro_work_min = COALESCE(pomodoro_work_min, 25),
  pomodoro_break_min = COALESCE(pomodoro_break_min, 5),
  local_ip = COALESCE(local_ip, ''),
  pending_say = ''
WHERE id = 1;
