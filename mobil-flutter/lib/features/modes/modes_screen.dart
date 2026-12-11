import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/supabase_service.dart';
import '../../core/constants.dart';
import '../../models/robot_state_model.dart';
import 'pc_power_card.dart';

class ModesScreen extends StatelessWidget {
  const ModesScreen({super.key});

  String _formatSeconds(int totalSec) {
    final m = (totalSec ~/ 60).toString().padLeft(2, '0');
    final s = (totalSec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<SupabaseService>();
    final state = service.robotState;
    final activeModes = state?.activeModesList ?? ['normal'];

    final modeKeys = [
      RobotModes.normal,
      RobotModes.office,
      RobotModes.focus,
      RobotModes.guard,
      RobotModes.care,
      RobotModes.sleep,
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('AKILLI MODLAR'),
        actions: [
          TextButton.icon(
            onPressed: () => service.setModes([RobotModes.normal]),
            icon: const Icon(Icons.restart_alt, size: 16, color: Colors.grey),
            label: const Text('Sıfırla', style: TextStyle(color: Colors.grey, fontSize: 12)),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Çoklu Çalışma Modları',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF00E5FF).withAlpha(30),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF00E5FF).withAlpha(80)),
                ),
                child: Text(
                  '${activeModes.length} Mod Aktif',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF00E5FF),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'İstediğiniz modları aynı anda etkinleştirebilirsiniz. Değişiklikler LAN ve Realtime üzerinden anında robota iletilir.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
          const SizedBox(height: 16),
          ...modeKeys.map((mode) {
            final isSelected = activeModes.contains(mode);
            final title = RobotModes.titles[mode] ?? mode;
            final desc = RobotModes.descriptions[mode] ?? '';
            final color = RobotModes.colors[mode] ?? Colors.cyan;
            final icon = RobotModes.icons[mode] ?? Icons.settings;

            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                  color: isSelected ? color : Colors.white.withAlpha(20),
                  width: isSelected ? 2 : 1,
                ),
              ),
              child: Column(
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => service.toggleMode(mode),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: color.withAlpha(isSelected ? 60 : 30),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(icon, color: color, size: 26),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                    color: isSelected ? color : Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  desc,
                                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Switch(
                            value: isSelected,
                            activeColor: color,
                            onChanged: (_) => service.toggleMode(mode),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // SIBER OFIS & PC (OFFLINE KUYRUK + WAKE-ON-LAN) KONTROLLERI
                  if (mode == RobotModes.office) ...[
                    const Divider(height: 1, color: Colors.white12),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 12, 16, 14),
                      child: PcPowerSection(),
                    ),
                  ],

                  // DERIN ODAK (POMODORO + CIFT SONAR POSTUR) OZEL KONTROLLERI
                  if (mode == RobotModes.focus && state != null) ...[
                    const Divider(height: 1, color: Colors.white12),
                    _buildFocusControls(context, service, state, color, isSelected),
                  ],

                  // SAGLIK & REFAKATCI MODU ARALIK AYARI
                  if (mode == RobotModes.care && isSelected && state != null) ...[
                    const Divider(height: 1, color: Colors.white12),
                    _buildCareControls(service, state, color),
                  ],

                  // BEKCI MODU DURUM ROZETI
                  if (mode == RobotModes.guard && isSelected) ...[
                    const Divider(height: 1, color: Colors.white12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      child: Row(
                        children: [
                          Icon(Icons.notifications_active, size: 16, color: color),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'PIR + Çift Sonar nöbette. Algılanan hareketler anlık bildirim ve Özetler kutusuna düşer.',
                              style: TextStyle(fontSize: 11, color: Colors.white70),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // GECE & UYKU MODU DURUM ROZETI
                  if (mode == RobotModes.sleep && isSelected) ...[
                    const Divider(height: 1, color: Colors.white12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      child: Row(
                        children: [
                          Icon(Icons.nightlight_round, size: 16, color: color),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Gece saati kısık ışıkta aktif, servolar uykuda. Gece hareketleri sessizce telemetriye işlenir.',
                              style: TextStyle(fontSize: 11, color: Colors.white70),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildFocusControls(
    BuildContext context,
    SupabaseService service,
    RobotStateModel state,
    Color color,
    bool isSelected,
  ) {
    final phaseLabel = state.pomodoroPhase == 1
        ? (state.pomodoroPaused ? 'DURAKLATILDI' : 'ÇALIŞMA AKTİF')
        : (state.pomodoroPhase == 2 ? 'DİNLENME (GÖZLER AÇIK)' : 'HAZIR');

    final pcSideTxt = state.pcSensorSide == 1
        ? 'SOL Sensör (PC) | SAĞ Sensör (Siz)'
        : (state.pcSensorSide == 2 ? 'SAĞ Sensör (PC) | SOL Sensör (Siz)' : 'Otomatik algılanıyor...');

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isSelected) ...[
            // Canli Pomodoro ve Postur Paneli
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: (state.postureBad ? Colors.redAccent : color).withAlpha(25),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: (state.postureBad ? Colors.redAccent : color).withAlpha(110)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _formatSeconds(state.pomodoroRemSec),
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'monospace',
                          color: state.postureBad ? Colors.redAccent : color,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.black38,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          phaseLabel,
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: color),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        state.postureBad ? Icons.warning_amber_rounded : Icons.accessibility_new,
                        size: 16,
                        color: state.postureBad ? Colors.redAccent : Colors.greenAccent,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          state.postureBad
                              ? 'DİKKAT: Ekrana çok yaklaştınız (${state.humanCm ?? "<35"} cm)! Uzaklaşana kadar robot uyarır.'
                              : 'Mesafe: ${state.humanCm != null ? "${state.humanCm} cm" : "Bekleniyor"} • $pcSideTxt',
                          style: TextStyle(
                            fontSize: 11,
                            color: state.postureBad ? Colors.redAccent : Colors.white70,
                            fontWeight: state.postureBad ? FontWeight.bold : FontWeight.normal,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: color,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: Icon(
                          state.pomodoroPaused || state.pomodoroPhase != 1 ? Icons.play_arrow : Icons.pause,
                          size: 16,
                        ),
                        label: Text(
                          state.pomodoroPhase != 1
                              ? 'Çalışmayı Başlat'
                              : (state.pomodoroPaused ? 'Devam Et' : 'Duraklat'),
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                        ),
                        onPressed: () {
                          final cmd = state.pomodoroPhase != 1
                              ? 'start'
                              : (state.pomodoroPaused ? 'resume' : 'pause');
                          service.setPomodoroSettings(command: cmd);
                        },
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.greenAccent,
                          side: BorderSide(color: Colors.greenAccent.withAlpha(120)),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: const Icon(Icons.visibility, size: 15),
                        label: const Text('Dinlenmeye Geç', style: TextStyle(fontSize: 11)),
                        onPressed: () => service.setPomodoroSettings(command: 'break'),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: const Icon(Icons.sensors, size: 15),
                        label: const Text('Sensör Kalibre', style: TextStyle(fontSize: 11)),
                        onPressed: () => service.recalibrateSonar(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],

          // Sure Ayarlari (her zaman ayarlanabilir)
          Row(
            children: [
              Text('Çalışma: ${state.pomodoroWorkMin} dk', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              Expanded(
                child: Slider(
                  value: state.pomodoroWorkMin.toDouble(),
                  min: 5,
                  max: 60,
                  divisions: 11,
                  activeColor: color,
                  label: '${state.pomodoroWorkMin} dk',
                  onChanged: (v) => service.setPomodoroSettings(workMin: v.round()),
                ),
              ),
            ],
          ),
          Row(
            children: [
              Text('Dinlenme: ${state.pomodoroBreakMin} dk', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              Expanded(
                child: Slider(
                  value: state.pomodoroBreakMin.toDouble(),
                  min: 1,
                  max: 20,
                  divisions: 19,
                  activeColor: Colors.greenAccent,
                  label: '${state.pomodoroBreakMin} dk',
                  onChanged: (v) => service.setPomodoroSettings(breakMin: v.round()),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCareControls(SupabaseService service, RobotStateModel state, Color color) {
    final options = [15, 30, 45, 60];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Su içme ve esneme hatırlatma sıklığı:',
            style: TextStyle(fontSize: 12, color: Colors.white70),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: options.map((min) {
              final active = state.careIntervalMin == min;
              return ChoiceChip(
                label: Text('$min dk'),
                selected: active,
                selectedColor: color.withAlpha(80),
                onSelected: (_) => service.setCareInterval(min),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}
