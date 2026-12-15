import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/robot_state_model.dart';
import '../models/reminder_model.dart';
import '../models/inbox_item_model.dart';
import '../models/sensor_log_model.dart';
import '../core/config.dart';
import 'push_bridge.dart';

class LiveAlertEvent {
  final String title;
  final String body;
  final String kind; // guard | alarm | posture | care | pomodoro
  final DateTime at;

  LiveAlertEvent({
    required this.title,
    required this.body,
    required this.kind,
    DateTime? at,
  }) : at = at ?? DateTime.now();
}

class SupabaseService extends ChangeNotifier {
  RobotStateModel? _robotState;
  bool _isPcOnline = false;
  bool _isLoading = false;
  String? _errorMessage;
  Timer? _safetyTimer;
  Timer? _localCountdownTimer;
  Timer? _aiPollTimer;
  StreamSubscription<AuthState>? _authSub;
  int _aiPollTicks = 0;
  int _lastPushVersion = 0;
  DateTime? _lastPushAt;
  DateTime? _lastGuardAlertAt;
  DateTime? _lastReportAlertAt;
  String _lastReportDedupKey = '';
  DateTime? _lastAlarmAlertAt;
  String _lastAlarmBodyKey = '';
  final Set<String> _firedLocalAlarmKeys = <String>{};
  int? _savedCareWaterMin;
  int? _savedCareStretchMin;

  RealtimeChannel? _liveChannel;
  RealtimeChannel? _dbChannel;
  bool _realtimeJoined = false;
  String _robotLanIp = '';
  String _pcLanHost = '';
  String _pcMac = '';
  String _pcName = '';
  List<Map<String, dynamic>> _pcCommands = [];
  bool _isPcCommandsLoading = false;
  String _lastPcNotice = '';

  String _lastAiQuestion = '';
  String _lastAiReply = '';
  bool _isAiWaiting = false;

  final List<LiveAlertEvent> _pendingAlerts = [];

  List<ReminderModel> _reminders = [];
  bool _isRemindersLoading = false;

  List<InboxItemModel> _inboxItems = [];
  bool _isInboxLoading = false;

  List<SensorLogModel> _sensorLogs = [];
  bool _isSensorLogsLoading = false;

  RobotStateModel? get robotState => _robotState;
  bool get isPcOnline => _isPcOnline;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  bool get isRealtimeConnected => _realtimeJoined;
  bool get isLanConnected => _robotLanIp.isNotEmpty;
  String get robotLanIp => _robotLanIp;
  String get pcMac => _pcMac;
  String get pcName => _pcName;
  String get pcLanHost => _pcLanHost;
  List<Map<String, dynamic>> get pcCommands => _pcCommands;
  bool get isPcCommandsLoading => _isPcCommandsLoading;
  String get lastPcNotice => _lastPcNotice;

  String get lastAiQuestion => _lastAiQuestion;
  String get lastAiReply => _lastAiReply;
  bool get isAiWaiting => _isAiWaiting;

  List<ReminderModel> get reminders => _reminders;
  bool get isRemindersLoading => _isRemindersLoading;

  List<InboxItemModel> get inboxItems => _inboxItems;
  int get unreadInboxCount => _inboxItems.where((i) => !i.isRead).length;
  bool get isInboxLoading => _isInboxLoading;

  List<SensorLogModel> get sensorLogs => _sensorLogs;
  bool get isSensorLogsLoading => _isSensorLogsLoading;

  LiveAlertEvent? consumeLatestAlert() {
    if (_pendingAlerts.isEmpty) return null;
    return _pendingAlerts.removeAt(0);
  }

  SupabaseService() {
    init();
  }

  String _normalizeMac(String raw) {
    final hex = raw.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
    if (hex.length != 12) return '';
    return List.generate(6, (i) => hex.substring(i * 2, i * 2 + 2)).join(':');
  }

  void _parsePcMeta({
    String? pcNameRaw,
    String? localIpRaw,
    int? localPortRaw,
    String? macRaw,
  }) {
    final cleanIp = (localIpRaw ?? '').trim();
    final port = localPortRaw ?? 8765;
    if (cleanIp.isNotEmpty) {
      _pcLanHost = '$cleanIp:$port';
    }
    final cleanMac = _normalizeMac(macRaw ?? '');
    if (cleanMac.isNotEmpty) {
      _pcMac = cleanMac;
    }
    final nameStr = (pcNameRaw ?? '').trim();
    if (nameStr.contains('|')) {
      final parts = nameStr.split('|');
      if (parts.isNotEmpty && parts[0].trim().isNotEmpty) {
        _pcName = parts[0].trim();
      }
      if (parts.length > 1 && cleanIp.isEmpty && parts[1].trim().isNotEmpty) {
        _pcLanHost = '${parts[1].trim()}:$port';
      }
      if (parts.length > 2 && cleanMac.isEmpty) {
        final m = _normalizeMac(parts[2]);
        if (m.isNotEmpty) _pcMac = m;
      }
    } else if (nameStr.isNotEmpty) {
      _pcName = nameStr;
    }
  }

  String _nextOpId() => 'mob_${DateTime.now().microsecondsSinceEpoch}';

  int _nextVersion() {
    final nowSec = (DateTime.now().millisecondsSinceEpoch ~/ 1000) % 2000000000;
    final cur = _robotState?.configVersion ?? 0;
    return nowSec > cur ? nowSec : cur + 1;
  }

  bool _isStaleIncoming(Map<String, dynamic> payload) {
    if (_lastPushAt == null) return false;
    if (DateTime.now().difference(_lastPushAt!).inMilliseconds > 4500) return false;
    final inVer = (payload['config_version'] as num?)?.toInt() ?? 0;
    return inVer < _lastPushVersion;
  }

  Future<void> init() async {
    if (!AppConfig.isConfigured) {
      _errorMessage = 'Supabase URL ve Anon Key henüz yapılandırılmadı.';
      notifyListeners();
      return;
    }

    _isLoading = true;
    notifyListeners();

    try {
      final carePrefs = await PushBridge.instance.loadCarePrefs();
      if (carePrefs != null) {
        _savedCareWaterMin = carePrefs['waterMin'];
        _savedCareStretchMin = carePrefs['stretchMin'];
      }
      await Future.wait([
        fetchRobotState(),
        fetchPcState(),
        fetchPcCommands(),
        fetchReminders(),
        fetchInbox(),
        fetchSensorLogs(),
      ]);

      _setupRealtimeChannels();

      _authSub?.cancel();
      _authSub = Supabase.instance.client.auth.onAuthStateChange.listen((_) {
        unawaited(_syncBackgroundPush());
      });
      unawaited(_syncBackgroundPush());

      // Eger robot LAN IP zaten belliyse canli durumu aninda cek
      unawaited(_pollLanStateOnce());

      // Yerel Pomodoro sayac akiciligi + acik uygulamada yerel hatirlatici kontrolu (her 1 sn)
      _localCountdownTimer?.cancel();
      _localCountdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        final st = _robotState;
        if (st != null && st.isModeActive('focus') && !st.presentationMode && st.pomodoroPhase > 0 && !st.pomodoroPaused && st.pomodoroRemSec > 0) {
          _robotState = st.copyWith(pomodoroRemSec: st.pomodoroRemSec - 1);
          notifyListeners();
        } else if (st != null && st.isModeActive('care') && !st.isModeActive('sleep') && st.careAlertType == 0) {
          final nextW = st.careWaterRemSec > 0 ? st.careWaterRemSec - 1 : 0;
          final nextS = st.careStretchRemSec > 0 ? st.careStretchRemSec - 1 : 0;
          _robotState = st.copyWith(careWaterRemSec: nextW, careStretchRemSec: nextS);
          notifyListeners();
        }
        final now = DateTime.now();
        if (now.second % 5 == 0 && _reminders.isNotEmpty) {
          for (final r in _reminders) {
            if (r.asked || r.due.trim().length < 16 || r.text.trim().isEmpty) continue;
            final dt = DateTime.tryParse(r.due.trim().replaceFirst(' ', 'T'));
            if (dt == null) continue;
            final diffSec = now.difference(dt).inSeconds;
            if (diffSec >= 0 && diffSec <= 35) {
              final localKey = 'local_${r.id}_${r.due.trim()}';
              if (!_firedLocalAlarmKeys.contains(localKey)) {
                _firedLocalAlarmKeys.add(localKey);
                _emitAlarmDeduped(r.text, dedupKey: 'alarm_${r.id}_${r.due.trim()}');
                notifyListeners();
              }
            }
          }
        }
      });

      // Yalnizca cok seyrek (45 sn) guvenlik kontrolu + online durumu tazeleme (sürekli DB yuku yok)
      _safetyTimer?.cancel();
      _safetyTimer = Timer.periodic(const Duration(seconds: 45), (_) {
        if (!_realtimeJoined) {
          fetchRobotState();
          fetchPcState();
          fetchPcCommands();
        } else {
          // Realtime canliysa bile UI'daki isOnline suresi tazelensin & LAN'i dogrula
          unawaited(_pollLanStateOnce());
          notifyListeners();
        }
      });
    } catch (e) {
      _errorMessage = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void _setupRealtimeChannels() {
    final client = Supabase.instance.client;

    _liveChannel?.unsubscribe();
    _liveChannel = client.channel(
      'kairon_live',
      opts: const RealtimeChannelConfig(self: false),
    );

    _liveChannel!
        .onBroadcast(
          event: 'robot_state_live',
          callback: (payload) {
            final ip = payload['ip']?.toString() ?? '';
            if (ip.isNotEmpty && ip != '0.0.0.0') _robotLanIp = ip;
            final pm = _normalizeMac(payload['pc_mac']?.toString() ?? '');
            if (pm.isNotEmpty) _pcMac = pm;
            if (_robotState != null && !_isStaleIncoming(payload)) {
              final prevGuard = _robotState!.activeModesList.contains('guard');
              _robotState = RobotStateModel.fromJson(payload, prev: _robotState);
              final curGuard = _robotState!.activeModesList.contains('guard');
              if (curGuard != prevGuard) unawaited(_syncBackgroundPush());
              notifyListeners();
            }
          },
        )
        .onBroadcast(
          event: 'ai_reply',
          callback: (payload) {
            final q = payload['q']?.toString() ?? '';
            final a = payload['a']?.toString() ?? '';
            if (q.isNotEmpty) _lastAiQuestion = q;
            if (a.isNotEmpty) _lastAiReply = a;
            _isAiWaiting = false;
            _aiPollTimer?.cancel();
            notifyListeners();
          },
        )
        .onBroadcast(
          event: 'console_out',
          callback: (payload) {
            final out = payload['console_output']?.toString() ?? '';
            if (out.isNotEmpty && _robotState != null) {
              _robotState = _robotState!.copyWith(consoleOutput: out);
              notifyListeners();
            }
          },
        )
        .onBroadcast(
          event: 'guard_alert',
          callback: (payload) {
            final pUid = payload['user_id']?.toString() ?? '';
            final myUid = Supabase.instance.client.auth.currentUser?.id ?? '';
            if (pUid.isNotEmpty && myUid.isNotEmpty && pUid != myUid) return;
            _lastGuardAlertAt = DateTime.now();
            final msg = payload['msg']?.toString() ?? 'Bekçi modunda hareket algılandı!';
            _dispatchLiveOrBgNotification(
              title: 'Bekçi Güvenlik Alarmı!',
              body: msg,
              kind: 'guard',
            );
            notifyListeners();
            fetchSensorLogs();
            fetchInbox();
          },
        )
        .onBroadcast(
          event: 'pc_report_ready',
          callback: (payload) {
            final pUid = payload['user_id']?.toString() ?? '';
            final myUid = Supabase.instance.client.auth.currentUser?.id ?? '';
            if (pUid.isNotEmpty && myUid.isNotEmpty && pUid != myUid) return;
            final title = payload['title']?.toString().trim().isNotEmpty == true
                ? payload['title'].toString().trim()
                : 'PC Rapor & Ekran Özeti';
            final body = payload['body']?.toString().trim() ?? 'Yeni özet raporu hazır.';
            final rawKind = payload['kind']?.toString() ?? 'summary';
            final preview = body.length > 150 ? '${body.substring(0, 150)}...' : body;
            _emitReportDeduped(title: title, body: preview, kind: rawKind == 'alert' ? 'guard' : 'report', dedupKey: 'bc_${title.hashCode}');
            notifyListeners();
            unawaited(fetchInbox());
          },
        )
        .onBroadcast(
          event: 'posture_warn',
          callback: (payload) {
            final bad = payload['bad'] == true;
            final cm = (payload['human_cm'] as num?)?.toInt();
            if (_robotState != null) {
              _robotState = _robotState!.copyWith(postureBad: bad, humanCm: cm);
            }
            if (bad) {
              _pendingAlerts.add(LiveAlertEvent(
                title: 'Göz Sağlığı & Ekran Uyarısı',
                body: 'Ekrana çok yaklaştınız (${cm ?? "<35"} cm). Göz sağlığınız için uzaklaşın!',
                kind: 'posture',
              ));
            }
            notifyListeners();
          },
        )
        .onBroadcast(
          event: 'pomodoro_paused',
          callback: (payload) {
            final away = payload['away'] == true;
            if (_robotState != null) {
              _robotState = _robotState!.copyWith(
                pomodoroPaused: true,
                pomodoroAutoPaused: away,
                postureBad: false,
              );
            }
            notifyListeners();
          },
        )
        .onBroadcast(
          event: 'pomodoro_resumed',
          callback: (payload) {
            if (_robotState != null) {
              _robotState = _robotState!.copyWith(
                pomodoroPaused: false,
                pomodoroAutoPaused: false,
              );
            }
            notifyListeners();
          },
        )
        .onBroadcast(
          event: 'pomodoro_done',
          callback: (payload) {
            if (_robotState != null) {
              _robotState = _robotState!.copyWith(
                pomodoroPhase: 2,
                pomodoroRemSec: _robotState!.pomodoroBreakMin * 60,
                pomodoroPaused: false,
                pomodoroAutoPaused: false,
                postureBad: false,
              );
            }
            _dispatchLiveOrBgNotification(
              title: 'Pomodoro Tamamlandı!',
              body: payload['msg']?.toString() ?? 'Çalışma bitti, dinlenme moduna geçildi.',
              kind: 'pomodoro',
            );
            notifyListeners();
          },
        )
        .onBroadcast(
          event: 'care_alert',
          callback: (payload) {
            final alertKind = payload['kind']?.toString() ?? '';
            final title = payload['title']?.toString().trim().isNotEmpty == true
                ? payload['title'].toString().trim()
                : (alertKind == 'stretch'
                    ? 'Esneme Molası Zamanı!'
                    : (alertKind == 'water' ? 'Su İçme Zamanı!' : 'Sağlık & Refakatçi'));
            _dispatchLiveOrBgNotification(
              title: title,
              body: payload['msg']?.toString() ??
                  (alertKind == 'stretch'
                      ? 'Ayağa kalk, omuzlarını ve belini esnet!'
                      : 'Sağlığın için bir bardak su içmeyi unutma.'),
              kind: 'care',
              dedupKey: 'care_${alertKind}_${DateTime.now().millisecondsSinceEpoch ~/ 15000}',
            );
            notifyListeners();
            fetchInbox();
          },
        )
        .onBroadcast(
          event: 'alarm_fired',
          callback: (payload) {
            final pUid = payload['user_id']?.toString() ?? '';
            final myUid = Supabase.instance.client.auth.currentUser?.id ?? '';
            if (pUid.isNotEmpty && myUid.isNotEmpty && pUid != myUid) return;
            final id = (payload['id'] as num?)?.toInt() ?? 0;
            final due = payload['due']?.toString().trim() ?? '';
            final text = payload['text']?.toString() ?? 'Hatırlatıcı zamanı geldi!';
            final key = (id > 0 && due.isNotEmpty) ? 'alarm_${id}_$due' : null;
            _emitAlarmDeduped(text, dedupKey: key);
            notifyListeners();
            fetchReminders();
          },
        )
        .onBroadcast(
          event: 'reminders_changed',
          callback: (_) {
            unawaited(fetchReminders());
          },
        )
        .onBroadcast(
          event: 'gesture_event',
          callback: (payload) {
            final gType = (payload['type'] as num?)?.toInt() ?? 0;
            final dtMs = (payload['dt_ms'] as num?)?.toInt() ?? 0;
            final seq = (payload['seq'] as num?)?.toInt() ?? 0;
            if (_robotState != null) {
              _robotState = _robotState!.copyWith(
                gestureType: gType,
                gestureDtMs: dtMs,
                gestureSeq: seq,
              );
              notifyListeners();
            }
          },
        )
        .onBroadcast(
          event: 'pc_hello',
          callback: (payload) {
            _parsePcMeta(
              pcNameRaw: payload['pc_name']?.toString(),
              localIpRaw: payload['ip']?.toString(),
              localPortRaw: (payload['port'] as num?)?.toInt(),
              macRaw: payload['mac']?.toString(),
            );
            _isPcOnline = true;
            notifyListeners();
            unawaited(fetchPcCommands());
          },
        )
        .onBroadcast(
          event: 'wol_sent',
          callback: (payload) {
            final ok = payload['ok'] == true;
            final msg = payload['msg']?.toString() ??
                (ok ? 'Robot PC\'ye Wake-on-LAN paketi gönderdi.' : 'Robot WoL paketi gönderemedi.');
            _lastPcNotice = msg;
            _pendingAlerts.add(LiveAlertEvent(
              title: ok ? 'Bilgisayar Uyandırılıyor' : 'Wake-on-LAN Hatası',
              body: msg,
              kind: 'office',
            ));
            notifyListeners();
          },
        )
        .onBroadcast(
          event: 'pc_task_update',
          callback: (payload) {
            final id = payload['id']?.toString() ?? '';
            final st = payload['status']?.toString() ?? 'done';
            final res = payload['result']?.toString() ?? '';
            final utt = payload['utterance']?.toString() ?? '';
            if (id.isNotEmpty) {
              final idx = _pcCommands.indexWhere((c) => c['id']?.toString() == id);
              if (idx >= 0) {
                _pcCommands[idx] = {
                  ..._pcCommands[idx],
                  'status': st,
                  if (res.isNotEmpty) 'result': res,
                };
              } else if (utt.isNotEmpty) {
                _pcCommands.insert(0, {
                  'id': id,
                  'utterance': utt,
                  'status': st,
                  'result': res,
                  'created_at': DateTime.now().toUtc().toIso8601String(),
                });
              }
            }
            if (st == 'done' && res.isNotEmpty) {
              _lastPcNotice = res;
            }
            notifyListeners();
            unawaited(fetchPcCommands());
            unawaited(fetchInbox());
          },
        )
        .subscribe((status, [error]) {
      _realtimeJoined = (status == RealtimeSubscribeStatus.subscribed);
      if (_realtimeJoined) {
        _liveChannel?.sendBroadcastMessage(event: 'who_is_there', payload: {});
      }
      notifyListeners();
    });

    _dbChannel?.unsubscribe();
    _dbChannel = client.channel('db_watch_mobile');
    _dbChannel!
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'robot_state',
          callback: (payload) {
            final rec = payload.newRecord;
            if (rec.isNotEmpty && (rec['id'] == 1 || rec['id'] == null)) {
              if (!_isStaleIncoming(rec)) {
                final prevGuard = _robotState?.activeModesList.contains('guard') ?? false;
                _robotState = RobotStateModel.fromJson(rec, prev: _robotState);
                final ip = _robotState?.localIp ?? '';
                if (ip.isNotEmpty) _robotLanIp = ip;
                if ((_robotState?.activeModesList.contains('guard') ?? false) != prevGuard) {
                  unawaited(_syncBackgroundPush());
                }
                notifyListeners();
              }
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'followups',
          callback: (_) => fetchReminders(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'app_inbox',
          callback: (payload) {
            final rec = payload.newRecord;
            final recUid = rec['user_id']?.toString() ?? '';
            final myUid = Supabase.instance.client.auth.currentUser?.id ?? '';
            if (recUid.isNotEmpty && myUid.isNotEmpty && recUid != myUid) return;

            final recKind = rec['kind']?.toString() ?? 'summary';
            final idStr = rec['id']?.toString() ?? '';
            if (recKind == 'alert') {
              final recentBc = _lastGuardAlertAt != null &&
                  DateTime.now().difference(_lastGuardAlertAt!).inSeconds < 6;
              if (!recentBc) {
                _lastGuardAlertAt = DateTime.now();
                _dispatchLiveOrBgNotification(
                  title: rec['title']?.toString() ?? 'Bekçi Güvenlik Alarmı!',
                  body: rec['body']?.toString() ?? 'Robot hareket algıladı!',
                  kind: 'guard',
                  dedupKey: idStr.isNotEmpty ? 'inbox_$idStr' : null,
                );
              }
            } else {
              final title = rec['title']?.toString().trim().isNotEmpty == true
                  ? rec['title'].toString().trim()
                  : 'Kairon Rapor & Özet';
              final rawBody = rec['body']?.toString().trim() ?? 'Yeni özet raporu hazır.';
              if (title.startsWith('Hatırlatıcı')) {
                _emitAlarmDeduped(
                  rawBody,
                  dedupKey: idStr.isNotEmpty ? 'inbox_$idStr' : null,
                );
                unawaited(fetchReminders());
              } else {
                final preview = rawBody.length > 150 ? '${rawBody.substring(0, 150)}...' : rawBody;
                _emitReportDeduped(
                  title: title,
                  body: preview,
                  kind: 'report',
                  dedupKey: idStr.isNotEmpty ? 'inbox_$idStr' : 'db_${title.hashCode}',
                );
              }
            }
            notifyListeners();
            fetchInbox();
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'sensor_logs',
          callback: (_) => fetchSensorLogs(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'pc_agent_state',
          callback: (payload) {
            final rec = payload.newRecord;
            if (rec.isNotEmpty) {
              _isPcOnline = rec['online'] == true;
              _parsePcMeta(
                pcNameRaw: rec['pc_name']?.toString(),
                localIpRaw: rec['local_ip']?.toString(),
                localPortRaw: (rec['local_port'] as num?)?.toInt(),
                macRaw: rec['mac_address']?.toString(),
              );
              notifyListeners();
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'pc_commands',
          callback: (_) => fetchPcCommands(),
        )
        .subscribe();
  }

  Future<Map<String, dynamic>?> _lanHttp(String method, String path, {Map<String, dynamic>? body}) async {
    if (kIsWeb) return null;
    final candidates = <String>[
      if (_robotLanIp.isNotEmpty) _robotLanIp,
      'kairon.local',
    ];
    for (final host in candidates) {
      final client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 650);
      try {
        final uri = Uri.parse('http://$host$path');
        final req = method == 'POST' ? await client.postUrl(uri) : await client.getUrl(uri);
        if (body != null) {
          req.headers.set('Content-Type', 'application/json; charset=utf-8');
          req.add(utf8.encode(jsonEncode(body)));
        }
        final resp = await req.close().timeout(const Duration(milliseconds: 900));
        final text = await resp.transform(utf8.decoder).join();
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          final parsed = jsonDecode(text);
          if (parsed is Map<String, dynamic>) {
            final ip = parsed['ip']?.toString() ?? '';
            if (ip.isNotEmpty && ip != '0.0.0.0') _robotLanIp = ip;
            return parsed;
          }
        }
      } catch (_) {
        // LAN disi veya farkli Wi-Fi: sessizce Bulut/Realtime'a gec
      } finally {
        client.close(force: true);
      }
    }
    return null;
  }

  Future<void> _pollLanStateOnce() async {
    final res = await _lanHttp('GET', '/api/state');
    if (res != null && _robotState != null) {
      final pm = _normalizeMac(res['pc_mac']?.toString() ?? '');
      if (pm.isNotEmpty) _pcMac = pm;
      if (!_isStaleIncoming(res)) {
        _robotState = RobotStateModel.fromJson(res, prev: _robotState);
      }
      final a = res['last_ai_a']?.toString() ?? '';
      final q = res['last_ai_q']?.toString() ?? '';
      if (a.isNotEmpty && _isAiWaiting && a != _lastAiReply) {
        _lastAiQuestion = q;
        _lastAiReply = a;
        _isAiWaiting = false;
        _aiPollTimer?.cancel();
      }
      notifyListeners();
    }
  }

  Future<void> fetchRobotState() async {
    if (!AppConfig.isConfigured) return;
    try {
      final res = await Supabase.instance.client
          .from('robot_state')
          .select()
          .eq('id', 1)
          .maybeSingle();

      if (res != null && !_isStaleIncoming(res)) {
        var parsed = RobotStateModel.fromJson(res, prev: _robotState);
        if (res['care_water_min'] == null && _savedCareWaterMin != null) {
          parsed = parsed.copyWith(
            careWaterMin: _savedCareWaterMin,
            careWaterRemSec: _robotState?.careWaterRemSec ?? (_savedCareWaterMin! * 60),
          );
        }
        if (res['care_stretch_min'] == null && _savedCareStretchMin != null) {
          parsed = parsed.copyWith(
            careStretchMin: _savedCareStretchMin,
            careStretchRemSec: _robotState?.careStretchRemSec ?? (_savedCareStretchMin! * 60),
          );
        }
        _robotState = parsed;
        if (_robotState!.localIp.isNotEmpty) _robotLanIp = _robotState!.localIp;
        _errorMessage = null;
        unawaited(_syncBackgroundPush());
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Robot state fetch error: $e');
    }
  }

  Future<void> fetchPcState() async {
    if (!AppConfig.isConfigured) return;
    try {
      final res = await Supabase.instance.client
          .from('pc_agent_state')
          .select()
          .eq('id', 1)
          .maybeSingle();

      if (res != null) {
        _parsePcMeta(
          pcNameRaw: res['pc_name']?.toString(),
          localIpRaw: res['local_ip']?.toString(),
          localPortRaw: (res['local_port'] as num?)?.toInt(),
          macRaw: res['mac_address']?.toString(),
        );
        final lastSeen = DateTime.tryParse(res['last_seen'] ?? '');
        if (lastSeen != null) {
          final diff = DateTime.now().toUtc().difference(lastSeen).inSeconds;
          _isPcOnline = (res['online'] == true) && diff < 75;
        } else {
          _isPcOnline = false;
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('PC state fetch error: $e');
    }
  }

  /// Tum ayar degisiklikleri icin ortak Anlik + Cakismasiz Motor (LAN + Realtime Broadcast + DB)
  Future<bool> _pushConfigUpdate({
    List<String>? modes,
    bool? micEnabled,
    bool? speakerEnabled,
    bool? servoEnabled,
    int? volume,
    int? screenBrightness,
    String? styleMode,
    int? pomodoroWorkMin,
    int? pomodoroBreakMin,
    int? careIntervalMin,
    int? careWaterMin,
    int? careStretchMin,
    int? careTestKind,
    String? pomodoroCmd,
    bool? recalibrateSonar,
    bool? autoWakePc,
    bool? presentationMode,
    int? presentationHoldAction,
    bool? gestureSwapDir,
    int? sleepAlarmRepeatMin,
    bool persistToDb = true,
  }) async {
    if (!AppConfig.isConfigured || _robotState == null) return false;

    final cur = _robotState!;
    final newModes = modes ?? cur.activeModesList;
    final cleanModes = newModes.toSet();
    if (cleanModes.isEmpty) cleanModes.add('normal');

    final newMic = micEnabled ?? cur.micEnabled;
    final newSpk = speakerEnabled ?? cur.speakerEnabled;
    final newSrv = servoEnabled ?? cur.servoEnabled;
    final newVol = (volume ?? cur.volume).clamp(0, 100);
    final newBright = (screenBrightness ?? cur.screenBrightness).clamp(0, 100);
    final newStyle = styleMode ?? cur.styleMode;
    final newPomoW = (pomodoroWorkMin ?? cur.pomodoroWorkMin).clamp(1, 60);
    final newPomoB = (pomodoroBreakMin ?? cur.pomodoroBreakMin).clamp(1, 30);
    final newCareWater = (careWaterMin ?? careIntervalMin ?? cur.careWaterMin).clamp(1, 180);
    final newCareStretch = (careStretchMin ?? cur.careStretchMin).clamp(1, 180);
    if (careWaterMin != null || careIntervalMin != null || careStretchMin != null) {
      _savedCareWaterMin = newCareWater;
      _savedCareStretchMin = newCareStretch;
      unawaited(PushBridge.instance.saveCarePrefs(waterMin: newCareWater, stretchMin: newCareStretch));
    }
    final newAutoWake = autoWakePc ?? cur.autoWakePc;
    bool newPres = presentationMode ?? cur.presentationMode;
    if (modes != null && !cleanModes.contains('focus') && presentationMode != true) {
      newPres = false;
    }
    if (newPres && !cleanModes.contains('focus')) {
      cleanModes.add('focus');
    }
    final newPresHold = (presentationHoldAction ?? cur.presentationHoldAction).clamp(0, 2);
    final newSwapDir = gestureSwapDir ?? cur.gestureSwapDir;
    final newSleepAlarmMin = (sleepAlarmRepeatMin ?? cur.sleepAlarmRepeatMin).clamp(5, 10);
    final nextVer = _nextVersion();
    final opId = _nextOpId();

    _lastPushVersion = nextVer;
    _lastPushAt = DateTime.now();

    final encodedModeInt = RobotStateModel.encodeActiveModeInt(
      modes: cleanModes.toList(),
      micEnabled: newMic,
      speakerEnabled: newSpk,
      servoEnabled: newSrv,
      pomodoroWorkMin: newPomoW,
      pomodoroBreakMin: newPomoB,
      autoWakePc: newAutoWake,
      presentationMode: newPres,
      presentationHoldAction: newPresHold,
      gestureSwapDir: newSwapDir,
      sleepAlarmRepeatMin: newSleepAlarmMin,
    );

    const stylesList = ['komik', 'ciddi', 'zeki', 'soguk', 'sevimli', 'otomatik'];
    final styleIdx = stylesList.indexOf(newStyle.toLowerCase());
    final styleInt = styleIdx >= 0 ? styleIdx : 5;

    // 1. Optimistik anlik UI guncellemesi (0ms tepki)
    int nextPhase = cur.pomodoroPhase;
    int nextRem = cur.pomodoroRemSec;
    bool nextPaused = cur.pomodoroPaused;
    if (newPres) {
      nextPhase = 0;
      nextPaused = false;
    } else if (pomodoroCmd == 'start') {
      nextPhase = 1;
      nextPaused = false;
      nextRem = newPomoW * 60;
    } else if (pomodoroCmd == 'pause') {
      nextPaused = true;
    } else if (pomodoroCmd == 'resume') {
      nextPaused = false;
    } else if (pomodoroCmd == 'break') {
      nextPhase = 2;
      nextPaused = false;
      nextRem = newPomoB * 60;
    } else if (pomodoroCmd == 'reset') {
      nextPhase = cleanModes.contains('focus') ? 1 : 0;
      nextPaused = false;
      nextRem = newPomoW * 60;
    } else if (modes != null || presentationMode == false) {
      if (cleanModes.contains('focus') && (!cur.isModeActive('focus') || (cur.presentationMode && !newPres))) {
        nextPhase = 1;
        nextPaused = false;
        nextRem = newPomoW * 60;
      } else if (!cleanModes.contains('focus')) {
        nextPhase = 0;
        nextPaused = false;
      }
    }

    if (recalibrateSonar == true) {
      if (!cleanModes.contains('focus')) {
        cleanModes.add('focus');
      }
      newPres = false;
      nextPhase = 1;
      nextPaused = false;
      if (cur.pomodoroPhase == 0 || nextRem <= 0) {
        nextRem = newPomoW * 60;
      }
    }

    _robotState = cur.copyWith(
      configVersion: nextVer,
      activeMode: cleanModes.join(','),
      micEnabled: newMic,
      speakerEnabled: newSpk,
      servoEnabled: newSrv,
      volume: newVol,
      screenBrightness: newBright,
      styleMode: newStyle,
      pomodoroWorkMin: newPomoW,
      pomodoroBreakMin: newPomoB,
      pomodoroPhase: nextPhase,
      pomodoroRemSec: nextRem,
      pomodoroPaused: nextPaused,
      pomodoroAutoPaused: recalibrateSonar == true ? false : cur.pomodoroAutoPaused,
      pcSensorSide: recalibrateSonar == true ? 0 : null,
      clearSonarDistances: recalibrateSonar == true,
      postureBad: (newPres || recalibrateSonar == true) ? false : cur.postureBad,
      careIntervalMin: newCareWater,
      careWaterMin: newCareWater,
      careStretchMin: newCareStretch,
      careWaterRemSec: (careWaterMin != null || careIntervalMin != null) ? (newCareWater * 60) : cur.careWaterRemSec,
      careStretchRemSec: careStretchMin != null ? (newCareStretch * 60) : cur.careStretchRemSec,
      careAlertType: careTestKind ?? cur.careAlertType,
      autoWakePc: newAutoWake,
      presentationMode: newPres,
      presentationHoldAction: newPresHold,
      gestureSwapDir: newSwapDir,
      sleepAlarmRepeatMin: newSleepAlarmMin,
    );
    unawaited(_syncBackgroundPush());
    notifyListeners();

    final livePayload = <String, dynamic>{
      'op_id': opId,
      'config_version': nextVer,
      'active_mode': encodedModeInt,
      'modes': cleanModes.join(','),
      'mic_enabled': newMic,
      'speaker_enabled': newSpk,
      'servo_enabled': newSrv,
      'auto_wake_pc': newAutoWake,
      'presentation_mode': newPres,
      'presentation_hold_action': newPresHold,
      'gesture_swap_dir': newSwapDir,
      'sleep_alarm_min': newSleepAlarmMin,
      'volume': newVol,
      'screen_brightness': newBright,
      'style_mode': styleInt,
      'pomodoro_work_min': newPomoW,
      'pomodoro_break_min': newPomoB,
      'care_interval_min': newCareWater,
      'care_water_min': newCareWater,
      'care_stretch_min': newCareStretch,
      if (careTestKind != null) 'care_test': careTestKind,
      if (pomodoroCmd != null) 'pomodoro_cmd': pomodoroCmd,
      if (recalibrateSonar == true) 'recalibrate_sonar': true,
    };

    // 2. Paralel: LAN HTTP (<15ms) + Supabase Realtime Broadcast (~150ms)
    unawaited(_lanHttp('POST', '/api/config', body: livePayload).then((res) {
      if (res != null && !_isStaleIncoming(res)) {
        _robotState = RobotStateModel.fromJson(res, prev: _robotState);
        notifyListeners();
      }
    }));

    if (_liveChannel != null) {
      unawaited(_liveChannel!.sendBroadcastMessage(
        event: 'cfg',
        payload: Map<String, dynamic>.from(livePayload),
      ));
    }

    if (recalibrateSonar == true) {
      if (_robotLanIp.isNotEmpty) {
        unawaited(Future.delayed(const Duration(milliseconds: 1100), _pollLanStateOnce));
        unawaited(Future.delayed(const Duration(milliseconds: 2300), _pollLanStateOnce));
      }
      if (!_realtimeJoined) {
        // Realtime WebSocket ve farkli ag durumu icin DB konsol komutu yedegi
        unawaited(
          Supabase.instance.client
              .from('robot_state')
              .update({'console_cmd': '/sonar recal'})
              .eq('id', 1)
              .catchError((_) {}),
        );
      }
    }

    if ((careWaterMin != null || careIntervalMin != null || careStretchMin != null) && !_realtimeJoined) {
      unawaited(
        Supabase.instance.client
            .from('robot_state')
            .update({'console_cmd': '/care $newCareWater $newCareStretch'})
            .eq('id', 1)
            .catchError((_) {}),
      );
    }

    // 3. Kalicilik icin DB yazimi (bitmask + boolean + care kolonlari yoksa alt setlere duser)
    if (persistToDb) {
      final baseRow = <String, dynamic>{
        'active_mode': encodedModeInt,
        'style_mode': styleInt,
        'volume': newVol,
        'screen_brightness': newBright,
        'config_version': nextVer,
      };
      final v3Row = <String, dynamic>{
        ...baseRow,
        'mic_enabled': newMic,
        'speaker_enabled': newSpk,
        'servo_enabled': newSrv,
        'pomodoro_work_min': newPomoW,
        'pomodoro_break_min': newPomoB,
      };
      try {
        await Supabase.instance.client.from('robot_state').update({
          ...v3Row,
          'care_interval_min': newCareWater,
          'care_water_min': newCareWater,
          'care_stretch_min': newCareStretch,
        }).eq('id', 1);
      } catch (_) {
        try {
          await Supabase.instance.client.from('robot_state').update(v3Row).eq('id', 1);
        } catch (_) {
          try {
            await Supabase.instance.client.from('robot_state').update(baseRow).eq('id', 1);
          } catch (e) {
            _errorMessage = e.toString();
            debugPrint('DB persist warning: $e');
          }
        }
      }
    }
    return true;
  }

  /// Robot Calisma Modlari (Coklu Mod)
  Future<bool> setModes(List<String> modes) => _pushConfigUpdate(modes: modes);

  /// Belirli bir modu aninda acip kapatir
  Future<bool> toggleMode(String mode) async {
    if (_robotState == null) return false;
    final currentList = List<String>.from(_robotState!.activeModesList);
    if (currentList.contains(mode)) {
      currentList.remove(mode);
    } else {
      currentList.add(mode);
    }
    if (currentList.isEmpty) {
      currentList.add('normal');
    }
    return setModes(currentList);
  }

  Future<bool> setMode(String newMode) => setModes([newMode]);

  Future<bool> setHardwareSettings({
    bool? micEnabled,
    bool? speakerEnabled,
    bool? servoEnabled,
  }) {
    return _pushConfigUpdate(
      micEnabled: micEnabled,
      speakerEnabled: speakerEnabled,
      servoEnabled: servoEnabled,
    );
  }

  Future<bool> setPomodoroSettings({
    int? workMin,
    int? breakMin,
    String? command,
  }) {
    return _pushConfigUpdate(
      pomodoroWorkMin: workMin,
      pomodoroBreakMin: breakMin,
      pomodoroCmd: command,
      persistToDb: command == null,
    );
  }

  Future<bool> setCareInterval(int minutes) => setCareSettings(waterMin: minutes);

  Future<bool> setCareSettings({int? waterMin, int? stretchMin}) {
    final cur = _robotState;
    List<String>? nextModes;
    if (cur != null && !cur.isModeActive('care')) {
      nextModes = [...cur.activeModesList, 'care'];
    }
    return _pushConfigUpdate(
      modes: nextModes,
      careWaterMin: waterMin,
      careStretchMin: stretchMin,
    );
  }

  Future<bool> triggerCareTest(String kind) async {
    final isStretch = (kind == 'stretch');
    final cmdText = isStretch ? '/care esneme' : '/care su';
    final ok = await _pushConfigUpdate(
      careTestKind: isStretch ? 2 : 1,
      persistToDb: false,
    );
    if (!_realtimeJoined && _robotLanIp.isEmpty) {
      await executeConsoleCommand(cmdText);
    }
    return ok;
  }

  Future<bool> setAutoWakePc(bool enabled) => _pushConfigUpdate(autoWakePc: enabled);

  Future<bool> setSleepAlarmRepeatMin(int minutes) =>
      _pushConfigUpdate(sleepAlarmRepeatMin: minutes.clamp(5, 10));

  Future<bool> setPresentationSettings({
    bool? enabled,
    int? holdAction,
    bool? swapDir,
  }) {
    final cur = _robotState;
    List<String>? nextModes;
    if (enabled == true && cur != null && !cur.isModeActive('focus')) {
      nextModes = [...cur.activeModesList, 'focus'];
    }
    return _pushConfigUpdate(
      modes: nextModes,
      presentationMode: enabled,
      presentationHoldAction: holdAction,
      gestureSwapDir: swapDir,
    );
  }

  /// Sunum / Air-Gesture komutunu test etmek veya uzaktan tetiklemek icin
  Future<bool> triggerPresentationTest(String action) async {
    final lanRobot = await _lanHttp('POST', '/api/gesture/test', body: {'action': action});
    if (lanRobot != null && lanRobot['ok'] == true) return true;

    final user = Supabase.instance.client.auth.currentUser;
    if (!kIsWeb && _pcLanHost.isNotEmpty) {
      final cl = HttpClient();
      cl.connectionTimeout = const Duration(milliseconds: 500);
      try {
        final req = await cl.postUrl(Uri.parse('http://$_pcLanHost/api/command'));
        req.headers.set('Content-Type', 'application/json; charset=utf-8');
        req.add(utf8.encode(jsonEncode({
          'kind': 'gesture',
          'action': action,
          'delta_ms': 120,
          'nonce': _nextOpId(),
          if (user != null) 'owner_id': user.id,
        })));
        final resp = await req.close().timeout(const Duration(milliseconds: 800));
        if (resp.statusCode >= 200 && resp.statusCode < 300) return true;
      } catch (_) {
      } finally {
        cl.close(force: true);
      }
    }
    if (_liveChannel != null) {
      unawaited(_liveChannel!.sendBroadcastMessage(
        event: 'pc_cmd',
        payload: {
          'kind': 'gesture',
          'action': action,
          'delta_ms': 120,
          'nonce': _nextOpId(),
          if (user != null) 'owner_id': user.id,
        },
      ));
      return true;
    }
    return false;
  }

  Future<bool> recalibrateSonar() => _pushConfigUpdate(recalibrateSonar: true, persistToDb: false);

  Future<bool> setStyleMode(String style) => _pushConfigUpdate(styleMode: style);

  Future<bool> setScreenBrightness(int brightness) => _pushConfigUpdate(screenBrightness: brightness);

  Future<bool> setVolume(int volume) => _pushConfigUpdate(volume: volume);

  /// Kairon IDE Konsol Komutu Gonder (LAN + Realtime + DB Yedek)
  Future<bool> executeConsoleCommand(String command) async {
    if (!AppConfig.isConfigured || _robotState == null) return false;
    final cmd = command.trim();
    if (cmd.isEmpty) return false;
    final opId = _nextOpId();

    // 1. LAN uzerinden aninda calistir
    final lanRes = await _lanHttp('POST', '/api/console', body: {'cmd': cmd, 'op_id': opId});
    if (lanRes != null && lanRes['ok'] == true) {
      final out = lanRes['output']?.toString() ?? '';
      _robotState = _robotState!.copyWith(consoleOutput: out);
      notifyListeners();
      return true;
    }

    // 2. Realtime Broadcast + DB yedek
    if (_liveChannel != null) {
      unawaited(_liveChannel!.sendBroadcastMessage(event: 'console', payload: {'cmd': cmd, 'op_id': opId}));
    }
    try {
      await Supabase.instance.client.from('robot_state').update({'console_cmd': cmd}).eq('id', 1);
      return true;
    } catch (e) {
      _errorMessage = e.toString();
      notifyListeners();
      return false;
    }
  }

  /// Kuyruktaki ve son PC görevlerini çeker
  Future<void> fetchPcCommands() async {
    if (!AppConfig.isConfigured) return;
    _isPcCommandsLoading = true;
    notifyListeners();
    try {
      final res = await Supabase.instance.client
          .from('pc_commands')
          .select()
          .order('created_at', ascending: false)
          .limit(20);
      _pcCommands = List<Map<String, dynamic>>.from(res as List);
    } catch (e) {
      debugPrint('fetchPcCommands info/RLS: $e');
    } finally {
      _isPcCommandsLoading = false;
      notifyListeners();
    }
  }

  /// Bekleyen kuyruk görevini iptal et / sil
  Future<bool> cancelPcCommand(String id) async {
    if (!AppConfig.isConfigured || id.isEmpty) return false;
    try {
      await Supabase.instance.client.from('pc_commands').delete().eq('id', id);
      _pcCommands.removeWhere((c) => c['id']?.toString() == id);
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('cancelPcCommand error: $e');
      return false;
    }
  }

  Future<bool> _sendDirectLanWol(String mac) async {
    if (kIsWeb) return false;
    final cleanHex = mac.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
    if (cleanHex.length != 12) return false;
    final macBytes = List<int>.generate(
      6,
      (i) => int.parse(cleanHex.substring(i * 2, i * 2 + 2), radix: 16),
    );
    final packet = <int>[...List.filled(6, 0xFF)];
    for (int i = 0; i < 16; i++) {
      packet.addAll(macBytes);
    }

    final targets = <String>{'255.255.255.255'};
    final knownHost = _pcLanHost.split(':').first;
    final hostParts = (knownHost.isNotEmpty ? knownHost : _robotLanIp).split('.');
    if (hostParts.length == 4) {
      targets.add('${hostParts[0]}.${hostParts[1]}.${hostParts[2]}.255');
    }

    RawDatagramSocket? sock;
    bool sentAny = false;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;
      for (final ip in targets) {
        final addr = InternetAddress.tryParse(ip);
        if (addr == null) continue;
        for (final port in const [9, 7]) {
          final n = sock.send(packet, addr, port);
          if (n > 0) sentAny = true;
        }
      }
    } catch (e) {
      debugPrint('Direct WoL error: $e');
    } finally {
      sock?.close();
    }
    return sentAny;
  }

  /// Bilgisayari Yerel Ag (UDP Magic Packet + Robot LAN HTTP + Realtime Broadcast) uzerinden uyandir
  Future<Map<String, dynamic>> wakePc({String? targetMac}) async {
    final mac = _normalizeMac((targetMac != null && targetMac.isNotEmpty) ? targetMac : _pcMac);
    if (mac.isEmpty) {
      const msg = 'PC MAC adresi henüz öğrenilemedi. PC ajanını en az bir kez bağlayın.';
      _lastPcNotice = msg;
      notifyListeners();
      return {'ok': false, 'message': msg};
    }

    final opId = _nextOpId();
    final directFut = _sendDirectLanWol(mac);
    final robotLanFut = _lanHttp('POST', '/api/wol', body: {'mac': mac, 'op_id': opId});

    if (_liveChannel != null) {
      unawaited(_liveChannel!.sendBroadcastMessage(
        event: 'wake_pc',
        payload: {'mac': mac, 'op_id': opId},
      ));
    }

    final results = await Future.wait([directFut, robotLanFut]);
    final directOk = results[0] == true;
    final robotRes = results[1] as Map<String, dynamic>?;
    final robotOk = robotRes != null && robotRes['ok'] == true;

    if (robotOk || directOk || _realtimeJoined) {
      final msg = robotOk
          ? (robotRes['output']?.toString() ?? 'Robot ve yerel ağ üzerinden WoL gönderildi ($mac).')
          : 'Wake-on-LAN sihirli paketi ($mac) yerel ağa/robota gönderildi.';
      _lastPcNotice = msg;
      notifyListeners();
      return {'ok': true, 'message': msg};
    }

    const failMsg = 'Ne robot canlı bağlantısı ne de yerel ağ UDP paketi gönderilemedi.';
    _lastPcNotice = failMsg;
    notifyListeners();
    return {'ok': false, 'message': failMsg};
  }

  /// PC Ajanina Otonom Gorev Ilet veya Kapaliysa Kuyruga Ekle
  Future<Map<String, dynamic>> sendPcCommandDetailed(String utterance) async {
    if (!AppConfig.isConfigured) {
      return {'ok': false, 'mode': 'error', 'message': 'Supabase yapılandırılmadı.'};
    }
    final cleanUtt = utterance.trim();
    if (cleanUtt.isEmpty) {
      return {'ok': false, 'mode': 'error', 'message': 'Komut boş olamaz.'};
    }
    final user = Supabase.instance.client.auth.currentUser;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final nonce = 'mob_${DateTime.now().microsecondsSinceEpoch}';

    // 1. Eger PC LAN adresi biliniyorsa dogrudan HTTP ile gonder (<15ms)
    if (!kIsWeb && _pcLanHost.isNotEmpty) {
      final cl = HttpClient();
      cl.connectionTimeout = const Duration(milliseconds: 650);
      try {
        final req = await cl.postUrl(Uri.parse('http://$_pcLanHost/api/command'));
        req.headers.set('Content-Type', 'application/json; charset=utf-8');
        req.add(utf8.encode(jsonEncode({
          'kind': 'task',
          'utterance': cleanUtt,
          'nonce': nonce,
          'ts': nowSec,
          'sig': 'mobile',
          if (user != null) 'user_id': user.id,
          if (user != null) 'owner_id': user.id,
        })));
        final resp = await req.close().timeout(const Duration(milliseconds: 900));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          const msg = 'Görev doğrudan LAN üzerinden PC ajanına (<15ms) iletildi.';
          _lastPcNotice = msg;
          notifyListeners();
          unawaited(fetchPcCommands());
          return {'ok': true, 'mode': 'lan', 'message': msg};
        }
      } catch (_) {
      } finally {
        cl.close(force: true);
      }
    }

    // 2. Supabase Realtime Broadcast (farkli aglarda bile anlik teslimat) + DB Kuyruk
    try {
      final payload = {
        'kind': 'task',
        'utterance': cleanUtt,
        'nonce': nonce,
        'ts': nowSec,
        'sig': 'mobile',
        'status': 'pending',
        if (user != null) 'user_id': user.id,
      };
      if (_liveChannel != null && _realtimeJoined) {
        unawaited(_liveChannel!.sendBroadcastMessage(
          event: 'pc_cmd',
          payload: {
            ...payload,
            if (user != null) 'owner_id': user.id,
          },
        ));
      }
      await Supabase.instance.client.from('pc_commands').insert(payload);

      _pcCommands.insert(0, {
        ...payload,
        'id': nonce,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });

      final autoWake = _robotState?.autoWakePc == true;
      String msg;
      String mode;
      if (!_isPcOnline && autoWake && _pcMac.isNotEmpty) {
        await wakePc();
        mode = 'queued_wol';
        msg = 'PC kapalı/uykuda. Görev kuyruğa eklendi ve WoL ile PC uyandırılıyor ($_pcMac)...';
      } else if (!_isPcOnline) {
        mode = 'queued';
        msg = 'PC kapalı/uykuda. Görev kuyruğa eklendi; bilgisayar açıldığında otomatik işlenecek.';
      } else {
        mode = 'realtime';
        msg = 'Görev Realtime kuyruğuna iletildi; PC ajanı işliyor.';
      }
      _lastPcNotice = msg;
      notifyListeners();
      unawaited(fetchPcCommands());
      return {'ok': true, 'mode': mode, 'message': msg};
    } catch (e) {
      debugPrint('sendPcCommand error: $e');
      final errMsg = 'Görev gönderilemedi: $e';
      _lastPcNotice = errMsg;
      notifyListeners();
      return {'ok': false, 'mode': 'error', 'message': errMsg};
    }
  }

  /// Eski imza ile geriye donuk uyumlu yardimci
  Future<bool> sendPcCommand(String utterance) async {
    final res = await sendPcCommandDetailed(utterance);
    return res['ok'] == true;
  }

  /// Konsol Ciktisini Temizle
  Future<bool> clearConsoleOutput() async {
    if (!AppConfig.isConfigured) return false;
    try {
      await Supabase.instance.client.from('robot_state').update({
        'console_cmd': '',
        'console_output': '',
      }).eq('id', 1);
      if (_robotState != null) {
        _robotState = _robotState!.copyWith(consoleOutput: '');
        notifyListeners();
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  /// Eski pending_say kutusu: Artık metni dogrudan Yapay Zeka / Komut motoruna (Serial gibi) gonderir
  Future<bool> sendPendingSay(String text) async {
    if (!AppConfig.isConfigured) return false;
    final cleanText = text.replaceAll(RegExp(r'[\x00-\x1F]'), ' ').trim();
    if (cleanText.isEmpty) return false;
    final finalText = cleanText.length > 250 ? cleanText.substring(0, 250) : cleanText;
    final opId = _nextOpId();

    _lastAiQuestion = finalText;
    _lastAiReply = '';
    _isAiWaiting = true;
    _aiPollTimer?.cancel();
    _aiPollTicks = 0;
    notifyListeners();

    _aiPollTimer = Timer.periodic(const Duration(milliseconds: 1200), (timer) {
      if (!_isAiWaiting) {
        timer.cancel();
        return;
      }
      _aiPollTicks++;
      unawaited(_pollLanStateOnce());
      if (_aiPollTicks >= 18) {
        timer.cancel();
        if (_isAiWaiting) {
          _isAiWaiting = false;
          _lastAiReply = 'Robot yanıtı zaman aşımına uğradı. Bağlantıyı kontrol edip tekrar deneyin.';
          notifyListeners();
        }
      }
    });

    // 1. LAN uzerinden direkt /api/ask dene
    final lanRes = await _lanHttp('POST', '/api/ask', body: {'text': finalText, 'op_id': opId});
    final lanOk = lanRes != null && lanRes['ok'] == true;

    // 2. Supabase Realtime Broadcast (anlik - eger LAN zaten aldiysa ayni opId ile tekrar etmez)
    if (!lanOk && _liveChannel != null) {
      unawaited(_liveChannel!.sendBroadcastMessage(
        event: 'ask',
        payload: {'text': finalText, 'op_id': opId},
      ));
    }

    if (lanOk) {
      return true;
    }

    // 3. Yedek: DB pending_say uzerinden __ASK__| prefixiyle ilet
    try {
      await Supabase.instance.client.from('robot_state').update({
        'pending_say': '__ASK__|$opId|$finalText',
      }).eq('id', 1);
      return true;
    } catch (e) {
      _aiPollTimer?.cancel();
      _isAiWaiting = false;
      _errorMessage = e.toString();
      notifyListeners();
      return false;
    }
  }

  // ================= HATIRLATICI & FOLLOWUPS =================

  Future<void> fetchReminders() async {
    if (!AppConfig.isConfigured) return;
    _isRemindersLoading = true;
    notifyListeners();

    try {
      final user = Supabase.instance.client.auth.currentUser;
      var query = Supabase.instance.client.from('followups').select();
      if (user != null) {
        query = query.or('user_id.eq.${user.id},user_id.is.null');
      }

      final res = await query.order('id', ascending: false).limit(30);
      _reminders = (res as List).map((row) => ReminderModel.fromJson(row)).toList();
      unawaited(PushBridge.instance.syncScheduledAlarms(_reminders));
    } catch (e) {
      debugPrint('Reminders fetch error: $e');
    } finally {
      _isRemindersLoading = false;
      notifyListeners();
    }
  }

  Future<bool> addReminder(String text, String due, {String recurring = 'none'}) async {
    if (!AppConfig.isConfigured) return false;
    try {
      final user = Supabase.instance.client.auth.currentUser;

      // Cakismasiz 32-bit pozitif int ID uretimi (RLS altinda baska kullanicinin ID'si ile cakismaz)
      final secPart = (DateTime.now().millisecondsSinceEpoch ~/ 100) % 90000000;
      final newId = 100000 + secPart + Random().nextInt(99);

      final payload = {
        'id': newId,
        'title': text.trim(),
        'text': text.trim(),
        'due': due.trim(),
        'asked': false,
        'recurring': recurring,
        if (user != null) 'user_id': user.id,
      };

      await Supabase.instance.client.from('followups').insert(payload);

      // Robota yeni alarmi ANINDA senkronize etmesi icin LAN + Realtime Broadcast gonder
      unawaited(_lanHttp('POST', '/api/reminders/sync'));
      if (_liveChannel != null) {
        unawaited(_liveChannel!.sendBroadcastMessage(event: 'reminders_changed', payload: {'id': newId}));
      }
      if (_robotState != null) {
        try {
          await Supabase.instance.client.from('robot_state').update({
            'config_version': _nextVersion(),
          }).eq('id', 1);
        } catch (_) {}
      }

      await fetchReminders();
      return true;
    } catch (e) {
      _errorMessage = e.toString();
      debugPrint('addReminder error: $e');
      notifyListeners();
      return false;
    }
  }

  Future<bool> toggleReminderAsked(int id, bool currentAsked) async {
    if (!AppConfig.isConfigured) return false;
    try {
      await Supabase.instance.client
          .from('followups')
          .update({'asked': !currentAsked})
          .eq('id', id);

      unawaited(_lanHttp('POST', '/api/reminders/sync'));
      if (_liveChannel != null) {
        unawaited(_liveChannel!.sendBroadcastMessage(event: 'reminders_changed', payload: {'id': id}));
      }
      await fetchReminders();
      return true;
    } catch (e) {
      return false;
    }
  }

  Future<bool> deleteReminder(int id) async {
    if (!AppConfig.isConfigured) return false;
    try {
      await Supabase.instance.client.from('followups').delete().eq('id', id);

      unawaited(_lanHttp('POST', '/api/reminders/sync'));
      if (_liveChannel != null) {
        unawaited(_liveChannel!.sendBroadcastMessage(event: 'reminders_changed', payload: {'id': id}));
      }
      await fetchReminders();
      return true;
    } catch (e) {
      _errorMessage = e.toString();
      notifyListeners();
      return false;
    }
  }

  /// Siber Ofis & PC Ajani Raporlari / Ozetleri (app_inbox)
  Future<void> fetchInbox() async {
    if (!AppConfig.isConfigured) return;
    _isInboxLoading = true;
    notifyListeners();

    try {
      final user = Supabase.instance.client.auth.currentUser;
      var query = Supabase.instance.client.from('app_inbox').select();
      if (user != null) {
        query = query.or('user_id.eq.${user.id},user_id.is.null');
      }

      final res = await query.order('created_at', ascending: false).limit(30);
      _inboxItems = (res as List).map((row) => InboxItemModel.fromJson(row)).toList();
    } catch (e) {
      debugPrint('fetchInbox error: $e');
    } finally {
      _isInboxLoading = false;
      notifyListeners();
    }
  }

  Future<bool> deleteInboxItem(String id) async {
    if (!AppConfig.isConfigured) return false;
    try {
      await Supabase.instance.client.from('app_inbox').delete().eq('id', id);
      _inboxItems.removeWhere((item) => item.id == id);
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('deleteInboxItem error: $e');
      return false;
    }
  }

  Future<bool> markInboxItemAsRead(String id) async {
    if (!AppConfig.isConfigured) return false;
    try {
      await Supabase.instance.client.from('app_inbox').update({'is_read': true}).eq('id', id);
      final idx = _inboxItems.indexWhere((item) => item.id == id);
      if (idx != -1) {
        _inboxItems[idx] = InboxItemModel(
          id: _inboxItems[idx].id,
          title: _inboxItems[idx].title,
          body: _inboxItems[idx].body,
          source: _inboxItems[idx].source,
          kind: _inboxItems[idx].kind,
          filePath: _inboxItems[idx].filePath,
          isRead: true,
          createdAt: _inboxItems[idx].createdAt,
          userId: _inboxItems[idx].userId,
        );
        notifyListeners();
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  // ================= IOT TELEMETRI & SENSOR LOGLARI =================

  Future<void> fetchSensorLogs() async {
    if (!AppConfig.isConfigured) return;
    _isSensorLogsLoading = true;
    notifyListeners();

    try {
      final user = Supabase.instance.client.auth.currentUser;
      var query = Supabase.instance.client.from('sensor_logs').select();
      if (user != null) {
        query = query.or('user_id.eq.${user.id},user_id.is.null');
      }
      final res = await query.order('created_at', ascending: false).limit(200);

      _sensorLogs = (res as List).map((row) => SensorLogModel.fromJson(row)).toList();
    } catch (e) {
      debugPrint('fetchSensorLogs error: $e');
    } finally {
      _isSensorLogsLoading = false;
      notifyListeners();
    }
  }

  void _dispatchLiveOrBgNotification({
    required String title,
    required String body,
    required String kind,
    String? dedupKey,
  }) {
    if (PushBridge.instance.isAppInForeground) {
      _pendingAlerts.add(LiveAlertEvent(title: title, body: body, kind: kind));
    } else {
      unawaited(PushBridge.instance.showSystemNotification(
        title: title,
        body: body,
        kind: kind,
        dedupKey: dedupKey,
      ));
    }
  }

  void _emitAlarmDeduped(String text, {String? dedupKey}) {
    final now = DateTime.now();
    final normBody = text.trim().toLowerCase();
    if (_lastAlarmAlertAt != null &&
        now.difference(_lastAlarmAlertAt!).inSeconds < 25 &&
        _lastAlarmBodyKey == normBody) {
      return;
    }
    _lastAlarmAlertAt = now;
    _lastAlarmBodyKey = normBody;
    _dispatchLiveOrBgNotification(
      title: 'Hatırlatıcı Zamanı!',
      body: text,
      kind: 'alarm',
      dedupKey: dedupKey,
    );
  }

  void _emitReportDeduped({
    required String title,
    required String body,
    required String kind,
    required String dedupKey,
  }) {
    final now = DateTime.now();
    final recentSame = _lastReportAlertAt != null &&
        now.difference(_lastReportAlertAt!).inSeconds < 6 &&
        (_lastReportDedupKey == dedupKey || _lastReportDedupKey == 'bc_${title.hashCode}');
    if (recentSame && dedupKey.startsWith('inbox_')) {
      return;
    }
    if (_lastReportAlertAt != null &&
        now.difference(_lastReportAlertAt!).inSeconds < 6 &&
        _lastReportDedupKey == dedupKey) {
      return;
    }
    _lastReportAlertAt = now;
    _lastReportDedupKey = dedupKey;
    _dispatchLiveOrBgNotification(title: title, body: body, kind: kind, dedupKey: dedupKey);
  }

  Future<void> _syncBackgroundPush() async {
    final guardOn = _robotState?.activeModesList.contains('guard') ?? false;
    await PushBridge.instance.syncFromSession(guardActive: guardOn);
  }

  @override
  void dispose() {
    _safetyTimer?.cancel();
    _localCountdownTimer?.cancel();
    _aiPollTimer?.cancel();
    _authSub?.cancel();
    _liveChannel?.unsubscribe();
    _dbChannel?.unsubscribe();
    super.dispose();
  }
}
