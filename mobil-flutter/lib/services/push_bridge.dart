import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/config.dart';
import '../models/reminder_model.dart';

class PushStatus {
  final bool granted;
  final int sdkInt;
  final bool batteryIgnored;
  final bool serviceRunning;

  const PushStatus({
    required this.granted,
    required this.sdkInt,
    required this.batteryIgnored,
    required this.serviceRunning,
  });
}

class PushBridge {
  PushBridge._();
  static final PushBridge instance = PushBridge._();

  static const MethodChannel _channel = MethodChannel('com.example.kairon_mobile/push');

  bool _initialized = false;
  bool _bgEnabled = true;
  bool _lastGuardActive = false;
  bool _isForeground = true;
  void Function(int tabIndex)? _onTapCallback;

  bool get bgEnabled => _bgEnabled;
  bool get isAppInForeground => _isForeground;
  bool get isSupportedPlatform => !kIsWeb && Platform.isAndroid;

  Future<void> init(void Function(int tabIndex) onNotificationTap) async {
    _onTapCallback = onNotificationTap;
    if (!isSupportedPlatform) return;

    if (!_initialized) {
      _initialized = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onNotificationTap') {
          final tab = (call.arguments as Map?)?['tab'];
          if (tab is int) {
            _onTapCallback?.call(tab);
          }
        }
      });
    }

    try {
      final tab = await _channel.invokeMethod<int>('consumeLaunchTab');
      if (tab != null && tab >= 0) {
        _onTapCallback?.call(tab);
      }
    } catch (_) {
    }
  }

  Future<void> setAppForeground(bool foreground) async {
    _isForeground = foreground;
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod('setAppForeground', {'foreground': foreground});
    } catch (_) {
    }
  }

  Future<void> showSystemNotification({
    required String title,
    required String body,
    required String kind,
    String? dedupKey,
  }) async {
    if (!isSupportedPlatform || !_bgEnabled) return;
    try {
      await _channel.invokeMethod('showNotification', {
        'title': title,
        'body': body,
        'kind': kind,
        if (dedupKey != null) 'dedupKey': dedupKey,
      });
    } catch (_) {
    }
  }

  Future<bool> requestPermission() async {
    if (!isSupportedPlatform) return true;
    try {
      final ok = await _channel.invokeMethod<bool>('requestNotificationPermission');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<PushStatus> checkStatus() async {
    if (!isSupportedPlatform) {
      return const PushStatus(granted: true, sdkInt: 0, batteryIgnored: true, serviceRunning: false);
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('checkNotificationStatus');
      return PushStatus(
        granted: raw?['granted'] == true,
        sdkInt: (raw?['sdkInt'] as num?)?.toInt() ?? 0,
        batteryIgnored: raw?['batteryIgnored'] == true,
        serviceRunning: raw?['serviceRunning'] == true,
      );
    } catch (_) {
      return const PushStatus(granted: false, sdkInt: 0, batteryIgnored: false, serviceRunning: false);
    }
  }

  Future<void> openBatteryOptimizationSettings() async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod('openBatteryOptimizationSettings');
    } catch (_) {
    }
  }

  Future<void> setBgEnabled(bool enabled) async {
    _bgEnabled = enabled;
    await syncFromSession(guardActive: _lastGuardActive, bgEnabled: enabled);
  }

  Future<void> syncFromSession({required bool guardActive, bool? bgEnabled}) async {
    _lastGuardActive = guardActive;
    if (bgEnabled != null) _bgEnabled = bgEnabled;
    if (!isSupportedPlatform) return;
    try {
      Session? session;
      User? user;
      try {
        session = Supabase.instance.client.auth.currentSession;
        user = Supabase.instance.client.auth.currentUser;
      } catch (_) {
        session = null;
        user = null;
      }

      final active = _bgEnabled && session != null && AppConfig.isConfigured;
      await _channel.invokeMethod('syncConfig', {
        'supabaseUrl': active ? AppConfig.supabaseUrl : '',
        'anonKey': active ? AppConfig.supabaseAnonKey : '',
        'accessToken': session?.accessToken ?? '',
        'refreshToken': session?.refreshToken ?? '',
        'userId': user?.id ?? '',
        'bgEnabled': active,
        'guardActive': guardActive,
      });
    } catch (e) {
      debugPrint('PushBridge sync error: $e');
    }
  }

  Future<void> syncScheduledAlarms(List<ReminderModel> reminders) async {
    if (!isSupportedPlatform) return;
    try {
      final active = reminders
          .where((r) => !r.asked && (r.id ?? 0) > 0 && r.due.trim().length >= 16 && r.text.trim().isNotEmpty)
          .map((r) => {
                'id': r.id,
                'text': r.text.trim(),
                'due': r.due.trim(),
                'recurring': r.recurring,
              })
          .toList();
      await _channel.invokeMethod('syncAlarms', {
        'alarmsJson': jsonEncode(active),
      });
    } catch (e) {
      debugPrint('PushBridge syncAlarms error: $e');
    }
  }

  Future<void> saveCarePrefs({required int waterMin, required int stretchMin}) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod('saveCarePrefs', {
        'waterMin': waterMin,
        'stretchMin': stretchMin,
      });
    } catch (_) {
    }
  }

  Future<Map<String, int>?> loadCarePrefs() async {
    if (!isSupportedPlatform) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('loadCarePrefs');
      if (raw == null) return null;
      return {
        'waterMin': (raw['waterMin'] as num?)?.toInt() ?? 30,
        'stretchMin': (raw['stretchMin'] as num?)?.toInt() ?? 45,
      };
    } catch (_) {
      return null;
    }
  }

  Future<bool> showTestNotification() async {
    if (!isSupportedPlatform) return false;
    try {
      final granted = await requestPermission();
      if (!granted) return false;
      final res = await _channel.invokeMethod<bool>('showNotification', {
        'title': 'Bekçi Güvenlik Alarmı (Test)',
        'body': 'Uygulamadan çıksanız bile Bekçi hareket alarmları anında sesli ve titreşimli olarak buraya düşer.',
        'kind': 'guard',
        'dedupKey': 'test_${DateTime.now().millisecondsSinceEpoch}',
      });
      return res ?? false;
    } catch (_) {
      return false;
    }
  }
}
