import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/supabase_service.dart';
import '../../services/push_bridge.dart';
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

                  // BEKCI MODU DURUM ROZETI & ARKA PLAN PUSH KONTROLU
                  if (mode == RobotModes.guard && isSelected) ...[
                    const Divider(height: 1, color: Colors.white12),
                    _GuardPushStatusBanner(color: color),
                  ],

                  // GECE & UYKU MODU DURUM ROZETI & ALARM TEKRAR SURESI
                  if (mode == RobotModes.sleep && isSelected) ...[
                    const Divider(height: 1, color: Colors.white12),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.nightlight_round, size: 16, color: color),
                              const SizedBox(width: 8),
                              const Expanded(
                                child: Text(
                                  'Gece saati kısık ışıkta aktif, servolar uykuda. Alarmlar sonar <28 cm olana dek kapanmaz.',
                                  style: TextStyle(fontSize: 11, color: Colors.white70),
                                ),
                              ),
                            ],
                          ),
                          if (state != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              'Uyku Alarmı Tekrar Süresi (${state.sleepAlarmRepeatMin} dk):',
                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white70),
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              children: [5, 6, 7, 8, 9, 10].map((m) {
                                return ChoiceChip(
                                  label: Text('$m dk', style: const TextStyle(fontSize: 11)),
                                  selected: state.sleepAlarmRepeatMin == m,
                                  selectedColor: color.withAlpha(85),
                                  onSelected: (_) => service.setSleepAlarmRepeatMin(m),
                                );
                              }).toList(),
                            ),
                          ],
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
        ? (state.pomodoroPaused
            ? (state.pomodoroAutoPaused ? 'UZAKLAŞTI (>70cm)' : 'DURAKLATILDI')
            : 'ÇALIŞMA AKTİF')
        : (state.pomodoroPhase == 2 ? 'DİNLENME (SENSÖR KAPALI)' : 'HAZIR');

    final pcSideTxt = state.pcSensorSide == 1
        ? 'SOL Sensör (PC) | SAĞ Sensör (Siz)'
        : (state.pcSensorSide == 2 ? 'SAĞ Sensör (PC) | SOL Sensör (Siz)' : 'Otomatik algılanıyor...');

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // SUNUM MODU (AIR-GESTURE CONTROLLER) ANAHTARI
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: (state.isPresentationActive ? const Color(0xFF00E5FF) : Colors.white10).withAlpha(
                state.isPresentationActive ? 28 : 14,
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: state.isPresentationActive ? const Color(0xFF00E5FF) : Colors.white12,
              ),
            ),
            child: SwitchListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              secondary: Icon(
                Icons.present_to_all,
                color: state.isPresentationActive ? const Color(0xFF00E5FF) : Colors.white70,
              ),
              title: const Text(
                'Sunum Modu (Air-Gesture)',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
              ),
              subtitle: Text(
                state.isPresentationActive
                    ? 'Zamanlayıcı ve duruş uyarısı kapatıldı — 90° Sonar Δt el hareketi aktif!'
                    : 'Açıldığında zamanlayıcı & duruş takibi durur, el hareketiyle slayt geçer.',
                style: const TextStyle(fontSize: 11, color: Colors.white70),
              ),
              value: state.isPresentationActive,
              activeColor: const Color(0xFF00E5FF),
              onChanged: (v) => service.setPresentationSettings(enabled: v),
            ),
          ),

          if (state.isPresentationActive) ...[
            _buildPresentationPanel(service, state),
          ] else ...[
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
                          state.pomodoroAutoPaused
                              ? 'Çalışmaya devam edin lütfen (>70 cm uzaklaştınız) — Masa başına dönünce sayaç devam eder.'
                              : (state.postureBad
                                  ? 'DİKKAT: Ekrana çok yaklaştınız (${state.humanCm ?? "<35"} cm)! Göz sağlığınız için uzaklaşın.'
                                  : (state.pomodoroPhase == 2
                                      ? 'Mola süresi: Robot gözleri açık dinleniyor, ultrasonik ölçüm kapalı.'
                                      : 'Siz: ${state.humanCm != null ? "${state.humanCm} cm" : "-"} • PC: ${state.pcCm != null ? "${state.pcCm} cm" : "-"} • $pcSideTxt')),
                          style: TextStyle(
                            fontSize: 11,
                            color: state.postureBad
                                ? Colors.redAccent
                                : (state.pomodoroAutoPaused ? Colors.amberAccent : Colors.white70),
                            fontWeight: (state.postureBad || state.pomodoroAutoPaused)
                                ? FontWeight.bold
                                : FontWeight.normal,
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
                        onPressed: () async {
                          final ok = await service.recalibrateSonar();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                ok
                                    ? '90° çift sensör yeniden kalibre ediliyor (yakın taraf = PC)...'
                                    : 'Kalibrasyon komutu gönderilemedi, bağlantıyı kontrol edin.',
                              ),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        },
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
          ], // end else (Pomodoro & Postur)
        ],
      ),
    );
  }

  Widget _buildPresentationPanel(SupabaseService service, RobotStateModel state) {
    final gType = state.gestureType;
    final dtMs = state.gestureDtMs;
    String lastActionTxt = 'El hareketi bekleniyor...';
    Color lastCol = const Color(0xFF00E5FF);
    if (gType == 1) {
      lastActionTxt = 'Sonraki Slayt >> (Δt: $dtMs ms)';
      lastCol = Colors.greenAccent;
    } else if (gType == 2) {
      lastActionTxt = '<< Önceki Slayt (Δt: $dtMs ms)';
      lastCol = Colors.lightBlueAccent;
    } else if (gType == 3) {
      lastActionTxt = state.presentationHoldAction == 2
          ? 'PC Ekranı Kilitlendi (${dtMs}ms)'
          : (state.presentationHoldAction == 1 ? 'Siyah Ekran (B) (${dtMs}ms)' : 'Sunum Durduruldu (ESC)');
      lastCol = Colors.amberAccent;
    }

    final holdOpts = <int, String>{
      0: 'Sunumu Durdur (ESC)',
      1: 'Siyah Ekran (B)',
      2: 'PC Ekranını Kilitle',
    };

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0E1726),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF00E5FF).withAlpha(90)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.waving_hand, color: lastCol, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  lastActionTxt,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: lastCol),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: (service.isPcOnline ? Colors.greenAccent : Colors.amberAccent).withAlpha(30),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  service.isPcOnline ? 'PC Hazır' : 'PC Kapalı',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: service.isPcOnline ? Colors.greenAccent : Colors.amberAccent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '• Elini robotun önünden sağa salla → Sonraki Slayt\n'
            '• Sola doğru salla → Önceki Slayt\n'
            '• Elini 1 sn yakında tut → Aşağıdaki aksiyon:',
            style: TextStyle(fontSize: 11, color: Colors.white70, height: 1.35),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: holdOpts.entries.map((e) {
              final sel = state.presentationHoldAction == e.key;
              return ChoiceChip(
                label: Text(e.value, style: const TextStyle(fontSize: 11)),
                selected: sel,
                selectedColor: const Color(0xFF00E5FF).withAlpha(75),
                onSelected: (_) => service.setPresentationSettings(holdAction: e.key),
              );
            }).toList(),
          ),
          const SizedBox(height: 6),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Sensör Yönünü Ters Çevir (Sağ ↔ Sol)',
              style: TextStyle(fontSize: 11, color: Colors.white70),
            ),
            value: state.gestureSwapDir,
            activeColor: const Color(0xFF00E5FF),
            onChanged: (v) => service.setPresentationSettings(swapDir: v),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.lightBlueAccent,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.arrow_back, size: 14),
                label: const Text('Önceki Test', style: TextStyle(fontSize: 11)),
                onPressed: () => service.triggerPresentationTest('slide_prev'),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00E5FF),
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.arrow_forward, size: 14),
                label: const Text('Sonraki Test', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                onPressed: () => service.triggerPresentationTest('slide_next'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.amberAccent,
                  side: BorderSide(color: Colors.amberAccent.withAlpha(120)),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.pan_tool_outlined, size: 14),
                label: const Text('Hold Test', style: TextStyle(fontSize: 11)),
                onPressed: () {
                  final act = state.presentationHoldAction == 2
                      ? 'lock_screen'
                      : (state.presentationHoldAction == 1 ? 'presentation_black' : 'presentation_stop');
                  service.triggerPresentationTest(act);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _fmtSec(int sec) {
    final s = sec.clamp(0, 36000);
    final mm = (s ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  Widget _buildCareControls(SupabaseService service, RobotStateModel state, Color color) {
    final waterOpts = [5, 15, 30, 45, 60, 90];
    final stretchOpts = [15, 30, 45, 60, 90, 120];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1) SU ICME HATIRLATICISI
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF0E1828),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.cyanAccent.withAlpha(80)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.water_drop, size: 17, color: Colors.cyanAccent),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        'Su İçme Hatırlatıcısı (Su Damlası)',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.cyanAccent),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.cyanAccent.withAlpha(30),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        state.careAlertType == 1 ? 'EKRANDA!' : 'Kalan: ${_fmtSec(state.careWaterRemSec)}',
                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.cyanAccent),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: waterOpts.map((min) {
                    final active = state.careWaterMin == min;
                    return ChoiceChip(
                      label: Text('$min dk', style: const TextStyle(fontSize: 11)),
                      selected: active,
                      selectedColor: Colors.cyanAccent.withAlpha(80),
                      onSelected: (_) => service.setCareSettings(waterMin: min),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.cyanAccent,
                    side: BorderSide(color: Colors.cyanAccent.withAlpha(110)),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.water_drop_outlined, size: 15),
                  label: const Text('Su Damlası Uyarısını Test Et', style: TextStyle(fontSize: 11)),
                  onPressed: () => service.triggerCareTest('water'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // 2) ESNEME & HAREKET HATIRLATICISI
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF0E1D17),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.greenAccent.withAlpha(80)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.accessibility_new, size: 17, color: Colors.greenAccent),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        'Esneme & Hareket Hatırlatıcısı',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.greenAccent),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.greenAccent.withAlpha(30),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        state.careAlertType == 2 ? 'EKRANDA!' : 'Kalan: ${_fmtSec(state.careStretchRemSec)}',
                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.greenAccent),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: stretchOpts.map((min) {
                    final active = state.careStretchMin == min;
                    return ChoiceChip(
                      label: Text('$min dk', style: const TextStyle(fontSize: 11)),
                      selected: active,
                      selectedColor: Colors.greenAccent.withAlpha(80),
                      onSelected: (_) => service.setCareSettings(stretchMin: min),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.greenAccent,
                    side: BorderSide(color: Colors.greenAccent.withAlpha(110)),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.directions_run, size: 15),
                  label: const Text('Esneme Animasyonunu Test Et', style: TextStyle(fontSize: 11)),
                  onPressed: () => service.triggerCareTest('stretch'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GuardPushStatusBanner extends StatefulWidget {
  final Color color;
  const _GuardPushStatusBanner({required this.color});

  @override
  State<_GuardPushStatusBanner> createState() => _GuardPushStatusBannerState();
}

class _GuardPushStatusBannerState extends State<_GuardPushStatusBanner> {
  PushStatus? _status;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final st = await PushBridge.instance.checkStatus();
    if (mounted) setState(() => _status = st);
  }

  @override
  Widget build(BuildContext context) {
    final st = _status;
    final permOk = st?.granted ?? false;
    final batOk = st?.batteryIgnored ?? false;
    final svcOk = st?.serviceRunning ?? false;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.notifications_active, size: 16, color: widget.color),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'PIR hareket nöbeti + ultrasonik mesafe ölçümü. Uygulamadan çıksanız bile sistem push bildirimi düşer.',
                  style: TextStyle(fontSize: 11, color: Colors.white70),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: (permOk && svcOk ? Colors.greenAccent : Colors.amberAccent).withAlpha(28),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  permOk ? (svcOk ? 'Push Servisi Aktif' : 'İzin Açık (Hazır)') : 'Bildirim İzni Kapalı',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: permOk && svcOk ? Colors.greenAccent : Colors.amberAccent,
                  ),
                ),
              ),
              if (!permOk)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.amberAccent,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.notifications_none, size: 14),
                  label: const Text('Bildirim İzni Ver', style: TextStyle(fontSize: 11)),
                  onPressed: () async {
                    await PushBridge.instance.requestPermission();
                    await PushBridge.instance.syncFromSession(guardActive: true);
                    await _refresh();
                  },
                ),
              if (!batOk && PushBridge.instance.isSupportedPlatform)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF00E5FF),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.battery_saver, size: 14),
                  label: const Text('Arka Plan Pil İzni', style: TextStyle(fontSize: 11)),
                  onPressed: () async {
                    await PushBridge.instance.openBatteryOptimizationSettings();
                    await Future.delayed(const Duration(milliseconds: 600));
                    await _refresh();
                  },
                ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: widget.color,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.send_to_mobile, size: 14),
                label: const Text('Push Test Et', style: TextStyle(fontSize: 11)),
                onPressed: () async {
                  final ok = await PushBridge.instance.showTestNotification();
                  await _refresh();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        ok
                            ? 'Test bildirimi telefonun bildirim çubuğuna gönderildi!'
                            : 'Önce bildirim izni vermeniz gerekiyor.',
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
