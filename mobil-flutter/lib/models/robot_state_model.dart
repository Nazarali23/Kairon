class RobotStateModel {
  final int id;
  final int configVersion;
  final bool powerOn;
  final int volume;
  final double ttsSpeed;
  final double ttsPitch;
  final double robotMix;
  final String styleMode;
  final String activeMode;
  final String faceStyle;
  final bool builtinDaysOn;
  final int quietUntilEpoch;
  final int lastSeenEpoch;
  final String eyeColor;
  final bool aiColorMode;
  final String pendingSay;
  final bool roomOccupied;
  final String consoleCmd;
  final String consoleOutput;
  final int screenBrightness;

  // V3: Donanim modulu kapatma anahtarlari, Pomodoro, Care ve Canli Telemetri
  final bool micEnabled;
  final bool speakerEnabled;
  final bool servoEnabled;
  final bool autoWakePc;
  final bool presentationMode;
  final int presentationHoldAction; // 0: Sunumu durdur (ESC), 1: Siyah ekran (B), 2: PC kilitle
  final bool gestureSwapDir;
  final int sleepAlarmRepeatMin; // 5..10 dk (gece uyku modu alarm tekrari)
  final int gestureType; // 0: yok, 1: sonraki slayt, 2: onceki slayt, 3: 1sn hold
  final int gestureDtMs;
  final int gestureSeq;
  final int pomodoroWorkMin;
  final int pomodoroBreakMin;
  final int pomodoroPhase; // 0: idle, 1: work, 2: break
  final int pomodoroRemSec;
  final bool pomodoroPaused;
  final bool pomodoroAutoPaused;
  final String ownerId;
  final int careIntervalMin;
  final int careWaterMin;
  final int careStretchMin;
  final int careWaterRemSec;
  final int careStretchRemSec;
  final int careAlertType; // 0: yok, 1: su, 2: esneme
  final int pcSensorSide; // 0: otomatik, 1: sol, 2: sag
  final bool postureBad;
  final int? humanCm;
  final int? pcCm;
  final int? sonarLeftCm;
  final int? sonarRightCm;
  final String localIp;
  final int lastLiveMs;
  final int? core0Pct;
  final int? core1Pct;
  final bool rmtHw;
  final int? rmtLeftUs;
  final int? rmtRightUs;
  final int? heapIntBytes;

  RobotStateModel({
    required this.id,
    required this.configVersion,
    required this.powerOn,
    required this.volume,
    required this.ttsSpeed,
    required this.ttsPitch,
    required this.robotMix,
    required this.styleMode,
    required this.activeMode,
    required this.faceStyle,
    required this.builtinDaysOn,
    required this.quietUntilEpoch,
    required this.lastSeenEpoch,
    required this.eyeColor,
    required this.aiColorMode,
    required this.pendingSay,
    required this.roomOccupied,
    this.consoleCmd = '',
    this.consoleOutput = '',
    this.screenBrightness = 100,
    this.micEnabled = true,
    this.speakerEnabled = true,
    this.servoEnabled = true,
    this.autoWakePc = false,
    this.presentationMode = false,
    this.presentationHoldAction = 0,
    this.gestureSwapDir = false,
    this.sleepAlarmRepeatMin = 5,
    this.gestureType = 0,
    this.gestureDtMs = 0,
    this.gestureSeq = 0,
    this.pomodoroWorkMin = 25,
    this.pomodoroBreakMin = 5,
    this.pomodoroPhase = 0,
    this.pomodoroRemSec = 25 * 60,
    this.pomodoroPaused = false,
    this.pomodoroAutoPaused = false,
    this.ownerId = '',
    this.careIntervalMin = 30,
    this.careWaterMin = 30,
    this.careStretchMin = 45,
    this.careWaterRemSec = 30 * 60,
    this.careStretchRemSec = 45 * 60,
    this.careAlertType = 0,
    this.pcSensorSide = 0,
    this.postureBad = false,
    this.humanCm,
    this.pcCm,
    this.sonarLeftCm,
    this.sonarRightCm,
    this.localIp = '',
    this.lastLiveMs = 0,
    this.core0Pct,
    this.core1Pct,
    this.rmtHw = true,
    this.rmtLeftUs,
    this.rmtRightUs,
    this.heapIntBytes,
  });

  factory RobotStateModel.fromJson(Map<String, dynamic> json, {RobotStateModel? prev}) {
    String parseStyle(dynamic val) {
      if (val == null) return prev?.styleMode ?? 'otomatik';
      if (val is int) {
        const styles = ['komik', 'ciddi', 'zeki', 'soguk', 'sevimli', 'otomatik'];
        if (val >= 0 && val < styles.length) return styles[val];
        return 'otomatik';
      }
      return val.toString();
    }

    int parseVolume(dynamic val) {
      if (val == null) return prev?.volume ?? 80;
      if (val is num) {
        if (val <= 1.0 && val > 0) return (val * 100).round();
        return val.toInt().clamp(0, 100);
      }
      return prev?.volume ?? 80;
    }

    bool mic = prev?.micEnabled ?? true;
    bool spk = prev?.speakerEnabled ?? true;
    bool srv = prev?.servoEnabled ?? true;
    bool autoWake = prev?.autoWakePc ?? false;
    bool presMode = prev?.presentationMode ?? false;
    int presHoldAct = prev?.presentationHoldAction ?? 0;
    bool swapDir = prev?.gestureSwapDir ?? false;
    int sleepAlarmMin = prev?.sleepAlarmRepeatMin ?? 5;
    int pomoW = prev?.pomodoroWorkMin ?? 25;
    int pomoB = prev?.pomodoroBreakMin ?? 5;

    String parseActiveMode(dynamic val) {
      if (val == null) return prev?.activeMode ?? 'normal';
      if (val is int) {
        if (val >= 64) {
          final active = <String>[];
          if ((val & 1) != 0) active.add('normal');
          if ((val & 2) != 0) active.add('focus');
          if ((val & 4) != 0) active.add('sleep');
          if ((val & 8) != 0) active.add('guard');
          if ((val & 16) != 0) active.add('care');
          if ((val & 32) != 0) active.add('office');

          mic = (val & 256) == 0;
          spk = (val & 512) == 0;
          srv = (val & 1024) == 0;
          autoWake = (val & (1 << 22)) != 0;
          presMode = (val & (1 << 23)) != 0;
          presHoldAct = (val >> 24) & 0x03;
          swapDir = (val & (1 << 26)) != 0;
          final sar = (val >> 27) & 0x0F;
          if (sar >= 5 && sar <= 10) sleepAlarmMin = sar;
          final pw = (val >> 11) & 0x3F;
          if (pw >= 1 && pw <= 60) pomoW = pw;
          final pb = (val >> 17) & 0x1F;
          if (pb >= 1 && pb <= 30) pomoB = pb;
          return active.isEmpty ? 'normal' : active.join(',');
        }
        const modes = ['normal', 'focus', 'sleep', 'guard', 'care', 'office'];
        if (val >= 0 && val < modes.length) return modes[val];
        return 'normal';
      }
      return val.toString();
    }

    final parsedModes = json['modes']?.toString() ?? parseActiveMode(json['active_mode']);

    final bool hasBitmask = (json['active_mode'] is int) && ((json['active_mode'] as int) >= 64);
    final bool isLiveSource = json.containsKey('up_s') ||
        json.containsKey('op_id') ||
        json.containsKey('mic') ||
        json.containsKey('spk') ||
        json.containsKey('srv');

    // Acik donanim alanlari sadece bitmask olmayan eski satirlarda veya canli ESP32 paketinde kullanilir;
    // aksi halde veritabanindaki eski boolean sutunlar bitmaski geri cevirmez!
    if (!hasBitmask || isLiveSource) {
      if (json['mic_enabled'] is bool) mic = json['mic_enabled'] as bool;
      if (json['mic'] is bool) mic = json['mic'] as bool;
      if (json['speaker_enabled'] is bool) spk = json['speaker_enabled'] as bool;
      if (json['spk'] is bool) spk = json['spk'] as bool;
      if (json['servo_enabled'] is bool) srv = json['servo_enabled'] as bool;
      if (json['srv'] is bool) srv = json['srv'] as bool;
    }
    if (json['active_mode'] is int) {
      final mv = json['active_mode'] as int;
      if (mv >= 64) {
        autoWake = (mv & (1 << 22)) != 0;
        presMode = (mv & (1 << 23)) != 0;
        presHoldAct = (mv >> 24) & 0x03;
        swapDir = (mv & (1 << 26)) != 0;
        final sar = (mv >> 27) & 0x0F;
        if (sar >= 5 && sar <= 10) sleepAlarmMin = sar;
      }
    }
    if (json['sleep_alarm_min'] is num) {
      sleepAlarmMin = (json['sleep_alarm_min'] as num).toInt().clamp(5, 10);
    }
    if (json['auto_wake_pc'] is bool) autoWake = json['auto_wake_pc'] as bool;
    if (json['presentation_mode'] is bool) presMode = json['presentation_mode'] as bool;
    if (json['pres'] is bool) presMode = json['pres'] as bool;
    if (json['presentation_hold_action'] is num) {
      presHoldAct = (json['presentation_hold_action'] as num).toInt().clamp(0, 2);
    }
    if (json['g_hold_act'] is num) {
      presHoldAct = (json['g_hold_act'] as num).toInt().clamp(0, 2);
    }
    if (json['gesture_swap_dir'] is bool) swapDir = json['gesture_swap_dir'] as bool;
    if (json['g_swap'] is bool) swapDir = json['g_swap'] as bool;
    if (json['pomodoro_work_min'] is num) pomoW = (json['pomodoro_work_min'] as num).toInt().clamp(1, 60);
    if (json['pomodoro_break_min'] is num) pomoB = (json['pomodoro_break_min'] as num).toInt().clamp(1, 30);

    return RobotStateModel(
      id: json['id'] as int? ?? prev?.id ?? 1,
      configVersion: json['config_version'] as int? ?? prev?.configVersion ?? 0,
      powerOn: json['power_on'] as bool? ?? prev?.powerOn ?? true,
      volume: parseVolume(json['volume']),
      ttsSpeed: (json['tts_speed'] as num?)?.toDouble() ?? prev?.ttsSpeed ?? 1.0,
      ttsPitch: (json['tts_pitch'] as num?)?.toDouble() ?? prev?.ttsPitch ?? 1.0,
      robotMix: (json['robot_mix'] as num?)?.toDouble() ?? prev?.robotMix ?? 0.0,
      styleMode: parseStyle(json['style_mode']),
      activeMode: parsedModes,
      faceStyle: json['face_style']?.toString() ?? prev?.faceStyle ?? 'cute',
      builtinDaysOn: json['builtin_days_on'] as bool? ?? prev?.builtinDaysOn ?? true,
      quietUntilEpoch: json['quiet_until_epoch'] as int? ?? prev?.quietUntilEpoch ?? 0,
      lastSeenEpoch: json['last_seen_epoch'] as int? ?? prev?.lastSeenEpoch ?? 0,
      eyeColor: json['eye_color']?.toString() ?? prev?.eyeColor ?? '#00FFFF',
      aiColorMode: json['ai_color_mode'] as bool? ?? prev?.aiColorMode ?? false,
      pendingSay: json['pending_say']?.toString() ?? prev?.pendingSay ?? '',
      roomOccupied: (json['room_occupied'] as bool?) ?? (json['occ'] as bool?) ?? prev?.roomOccupied ?? false,
      consoleCmd: json['console_cmd']?.toString() ?? prev?.consoleCmd ?? '',
      consoleOutput: json['console_output']?.toString() ?? prev?.consoleOutput ?? '',
      screenBrightness: (json['screen_brightness'] as num?)?.toInt() ??
          (json['bright'] as num?)?.toInt() ??
          prev?.screenBrightness ??
          100,
      micEnabled: mic,
      speakerEnabled: spk,
      servoEnabled: srv,
      autoWakePc: autoWake,
      presentationMode: presMode,
      presentationHoldAction: presHoldAct,
      gestureSwapDir: swapDir,
      sleepAlarmRepeatMin: sleepAlarmMin,
      gestureType: (json['gesture_type'] as num?)?.toInt() ??
          (json['g_type'] as num?)?.toInt() ??
          prev?.gestureType ??
          0,
      gestureDtMs: (json['gesture_dt_ms'] as num?)?.toInt() ??
          (json['g_dt'] as num?)?.toInt() ??
          prev?.gestureDtMs ??
          0,
      gestureSeq: (json['gesture_seq'] as num?)?.toInt() ??
          (json['g_seq'] as num?)?.toInt() ??
          prev?.gestureSeq ??
          0,
      pomodoroWorkMin: pomoW,
      pomodoroBreakMin: pomoB,
      pomodoroPhase: (json['pomodoro_phase'] as num?)?.toInt() ??
          (json['pomo_phase'] as num?)?.toInt() ??
          prev?.pomodoroPhase ??
          0,
      pomodoroRemSec: (json['pomodoro_rem_sec'] as num?)?.toInt() ??
          (json['pomo_rem'] as num?)?.toInt() ??
          prev?.pomodoroRemSec ??
          (pomoW * 60),
      pomodoroPaused: (json['pomodoro_paused'] as bool?) ??
          (json['pomo_paused'] as bool?) ??
          prev?.pomodoroPaused ??
          false,
      pomodoroAutoPaused: (json['pomo_auto_paused'] as bool?) ??
          prev?.pomodoroAutoPaused ??
          false,
      ownerId: json.containsKey('owner_id')
          ? (json['owner_id']?.toString() ?? '')
          : (prev?.ownerId ?? ''),
      careIntervalMin: (json['care_water_min'] as num?)?.toInt() ??
          (json['care_interval_min'] as num?)?.toInt() ??
          prev?.careWaterMin ??
          prev?.careIntervalMin ??
          30,
      careWaterMin: (json['care_water_min'] as num?)?.toInt() ??
          (json['care_interval_min'] as num?)?.toInt() ??
          prev?.careWaterMin ??
          30,
      careStretchMin: (json['care_stretch_min'] as num?)?.toInt() ??
          prev?.careStretchMin ??
          45,
      careWaterRemSec: (json['care_water_rem_sec'] as num?)?.toInt() ??
          prev?.careWaterRemSec ??
          (((json['care_water_min'] as num?)?.toInt() ?? prev?.careWaterMin ?? 30) * 60),
      careStretchRemSec: (json['care_stretch_rem_sec'] as num?)?.toInt() ??
          prev?.careStretchRemSec ??
          (((json['care_stretch_min'] as num?)?.toInt() ?? prev?.careStretchMin ?? 45) * 60),
      careAlertType: (json['care_alert_type'] as num?)?.toInt() ??
          prev?.careAlertType ??
          0,
      pcSensorSide: (json['pc_sensor_side'] as num?)?.toInt() ??
          (json['pc_side'] as num?)?.toInt() ??
          prev?.pcSensorSide ??
          0,
      postureBad: (json['posture_bad'] as bool?) ?? prev?.postureBad ?? false,
      humanCm: (json['human_cm'] as num?)?.toInt() ?? prev?.humanCm,
      pcCm: (json['pc_cm'] as num?)?.toInt() ?? prev?.pcCm,
      sonarLeftCm: (json['sonar_l_cm'] as num?)?.toInt() ?? prev?.sonarLeftCm,
      sonarRightCm: (json['sonar_r_cm'] as num?)?.toInt() ?? prev?.sonarRightCm,
      localIp: (json['local_ip'] ?? json['ip'])?.toString() ?? prev?.localIp ?? '',
      lastLiveMs: (json['ip'] != null || json['pomo_phase'] != null || json['up_s'] != null)
          ? DateTime.now().millisecondsSinceEpoch
          : (prev?.lastLiveMs ?? 0),
      core0Pct: (json['core0_pct'] as num?)?.toInt() ?? prev?.core0Pct,
      core1Pct: (json['core1_pct'] as num?)?.toInt() ?? prev?.core1Pct,
      rmtHw: (json['rmt_hw'] as bool?) ?? prev?.rmtHw ?? true,
      rmtLeftUs: (json['rmt_l_us'] as num?)?.toInt() ?? prev?.rmtLeftUs,
      rmtRightUs: (json['rmt_r_us'] as num?)?.toInt() ?? prev?.rmtRightUs,
      heapIntBytes: (json['heap_int'] as num?)?.toInt() ?? prev?.heapIntBytes,
    );
  }

  static int encodeActiveModeInt({
    required List<String> modes,
    required bool micEnabled,
    required bool speakerEnabled,
    required bool servoEnabled,
    required int pomodoroWorkMin,
    required int pomodoroBreakMin,
    bool autoWakePc = false,
    bool presentationMode = false,
    int presentationHoldAction = 0,
    bool gestureSwapDir = false,
    int sleepAlarmRepeatMin = 5,
  }) {
    final clean = modes.toSet();
    if (clean.isEmpty) clean.add('normal');
    int val = 64;
    if (clean.contains('normal')) val |= 1;
    if (clean.contains('focus')) val |= 2;
    if (clean.contains('sleep')) val |= 4;
    if (clean.contains('guard')) val |= 8;
    if (clean.contains('care')) val |= 16;
    if (clean.contains('office')) val |= 32;
    if (!micEnabled) val |= 256;
    if (!speakerEnabled) val |= 512;
    if (!servoEnabled) val |= 1024;
    val |= (pomodoroWorkMin.clamp(1, 60) & 0x3F) << 11;
    val |= (pomodoroBreakMin.clamp(1, 30) & 0x1F) << 17;
    if (autoWakePc) val |= (1 << 22);
    if (presentationMode) val |= (1 << 23);
    val |= (presentationHoldAction.clamp(0, 2) & 0x03) << 24;
    if (gestureSwapDir) val |= (1 << 26);
    val |= (sleepAlarmRepeatMin.clamp(5, 10) & 0x0F) << 27;
    return val;
  }

  RobotStateModel copyWith({
    int? configVersion,
    bool? powerOn,
    int? volume,
    String? styleMode,
    String? activeMode,
    int? screenBrightness,
    bool? micEnabled,
    bool? speakerEnabled,
    bool? servoEnabled,
    bool? autoWakePc,
    bool? presentationMode,
    int? presentationHoldAction,
    bool? gestureSwapDir,
    int? sleepAlarmRepeatMin,
    int? gestureType,
    int? gestureDtMs,
    int? gestureSeq,
    int? pomodoroWorkMin,
    int? pomodoroBreakMin,
    int? pomodoroPhase,
    int? pomodoroRemSec,
    bool? pomodoroPaused,
    bool? pomodoroAutoPaused,
    String? ownerId,
    int? careIntervalMin,
    int? careWaterMin,
    int? careStretchMin,
    int? careWaterRemSec,
    int? careStretchRemSec,
    int? careAlertType,
    int? pcSensorSide,
    bool? postureBad,
    int? humanCm,
    int? pcCm,
    bool clearSonarDistances = false,
    String? localIp,
    int? lastLiveMs,
    bool? roomOccupied,
    String? consoleOutput,
  }) {
    return RobotStateModel(
      id: id,
      configVersion: configVersion ?? this.configVersion,
      powerOn: powerOn ?? this.powerOn,
      volume: volume ?? this.volume,
      ttsSpeed: ttsSpeed,
      ttsPitch: ttsPitch,
      robotMix: robotMix,
      styleMode: styleMode ?? this.styleMode,
      activeMode: activeMode ?? this.activeMode,
      faceStyle: faceStyle,
      builtinDaysOn: builtinDaysOn,
      quietUntilEpoch: quietUntilEpoch,
      lastSeenEpoch: lastSeenEpoch,
      eyeColor: eyeColor,
      aiColorMode: aiColorMode,
      pendingSay: pendingSay,
      roomOccupied: roomOccupied ?? this.roomOccupied,
      consoleCmd: consoleCmd,
      consoleOutput: consoleOutput ?? this.consoleOutput,
      screenBrightness: screenBrightness ?? this.screenBrightness,
      micEnabled: micEnabled ?? this.micEnabled,
      speakerEnabled: speakerEnabled ?? this.speakerEnabled,
      servoEnabled: servoEnabled ?? this.servoEnabled,
      autoWakePc: autoWakePc ?? this.autoWakePc,
      presentationMode: presentationMode ?? this.presentationMode,
      presentationHoldAction: presentationHoldAction ?? this.presentationHoldAction,
      gestureSwapDir: gestureSwapDir ?? this.gestureSwapDir,
      sleepAlarmRepeatMin: sleepAlarmRepeatMin ?? this.sleepAlarmRepeatMin,
      gestureType: gestureType ?? this.gestureType,
      gestureDtMs: gestureDtMs ?? this.gestureDtMs,
      gestureSeq: gestureSeq ?? this.gestureSeq,
      pomodoroWorkMin: pomodoroWorkMin ?? this.pomodoroWorkMin,
      pomodoroBreakMin: pomodoroBreakMin ?? this.pomodoroBreakMin,
      pomodoroPhase: pomodoroPhase ?? this.pomodoroPhase,
      pomodoroRemSec: pomodoroRemSec ?? this.pomodoroRemSec,
      pomodoroPaused: pomodoroPaused ?? this.pomodoroPaused,
      pomodoroAutoPaused: pomodoroAutoPaused ?? this.pomodoroAutoPaused,
      ownerId: ownerId ?? this.ownerId,
      careIntervalMin: careWaterMin ?? careIntervalMin ?? this.careIntervalMin,
      careWaterMin: careWaterMin ?? careIntervalMin ?? this.careWaterMin,
      careStretchMin: careStretchMin ?? this.careStretchMin,
      careWaterRemSec: careWaterRemSec ?? this.careWaterRemSec,
      careStretchRemSec: careStretchRemSec ?? this.careStretchRemSec,
      careAlertType: careAlertType ?? this.careAlertType,
      pcSensorSide: pcSensorSide ?? this.pcSensorSide,
      postureBad: postureBad ?? this.postureBad,
      humanCm: clearSonarDistances ? null : (humanCm ?? this.humanCm),
      pcCm: clearSonarDistances ? null : (pcCm ?? this.pcCm),
      sonarLeftCm: clearSonarDistances ? null : sonarLeftCm,
      sonarRightCm: clearSonarDistances ? null : sonarRightCm,
      localIp: localIp ?? this.localIp,
      lastLiveMs: lastLiveMs ?? this.lastLiveMs,
      core0Pct: core0Pct,
      core1Pct: core1Pct,
      rmtHw: rmtHw,
      rmtLeftUs: rmtLeftUs,
      rmtRightUs: rmtRightUs,
      heapIntBytes: heapIntBytes,
    );
  }

  /// Aktif modlar listesi (virgülle ayrılmış çoklu mod desteği)
  List<String> get activeModesList {
    if (activeMode.isEmpty) return ['normal'];
    return activeMode
        .split(',')
        .map((m) => m.trim())
        .where((m) => m.isNotEmpty)
        .toList();
  }

  bool isModeActive(String mode) => activeModesList.contains(mode);

  bool get isPresentationActive => presentationMode && isModeActive('focus');

  /// Robot son 60 sn DB sinyali VEYA son 35 sn Realtime/LAN pingi verdiyse cevrimici
  bool get isOnline {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (lastLiveMs > 0 && (nowMs - lastLiveMs) < 35000) return true;
    final nowEpoch = nowMs ~/ 1000;
    return (nowEpoch - lastSeenEpoch) < 60;
  }
}
