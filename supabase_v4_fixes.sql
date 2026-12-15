-- ====================================================================
-- KAIRON V4: CROSS-NETWORK PC KOMUT KUYRUGU, TELEMETRI VE RLS GUNCELLEMESI
-- ====================================================================

-- 1. PC Ajaninin (anon veya service_role) offline birakilan pc_commands gorevlerini
--    okuyabilmesi ve tamamlayabilmesi icin RLS politikalari
ALTER TABLE pc_commands ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS pc_commands_anon_select ON pc_commands;
CREATE POLICY pc_commands_anon_select ON pc_commands
  FOR SELECT TO anon USING (true);

DROP POLICY IF EXISTS pc_commands_anon_update ON pc_commands;
CREATE POLICY pc_commands_anon_update ON pc_commands
  FOR UPDATE TO anon USING (true) WITH CHECK (true);

-- 2. sensor_logs gercek uyku/mesafe sorgulari icin hizli indeksler
CREATE INDEX IF NOT EXISTS idx_sensor_logs_user_created ON sensor_logs (user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_followups_user_asked_due ON followups (user_id, asked, due);

-- 3. robot_state ve pc_agent_state ag sutunlarini garantiye al
ALTER TABLE robot_state ADD COLUMN IF NOT EXISTS local_ip text DEFAULT '';
ALTER TABLE pc_agent_state ADD COLUMN IF NOT EXISTS local_ip text DEFAULT '';
ALTER TABLE pc_agent_state ADD COLUMN IF NOT EXISTS local_port int DEFAULT 8765;
ALTER TABLE pc_agent_state ADD COLUMN IF NOT EXISTS mac_address text DEFAULT '';
