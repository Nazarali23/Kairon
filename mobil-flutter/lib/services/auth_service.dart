import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'push_bridge.dart';

class AuthService extends ChangeNotifier {
  User? _currentUser;
  bool _isLoading = false;
  bool _isPasswordRecovery = false;
  String? _errorMessage;

  User? get currentUser => _currentUser;
  bool get isAuthenticated => _currentUser != null;
  bool get isPasswordRecovery => _isPasswordRecovery;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;

  AuthService() {
    try {
      _currentUser = Supabase.instance.client.auth.currentUser;
      Supabase.instance.client.auth.onAuthStateChange.listen((data) {
        _currentUser = data.session?.user;
        if (data.event == AuthChangeEvent.passwordRecovery) {
          _isPasswordRecovery = true;
        } else if (data.event == AuthChangeEvent.signedOut) {
          _isPasswordRecovery = false;
        }
        notifyListeners();
      });
    } catch (_) {
      // Test veya çevrimdışı ortamda sessizce devam et
    }
  }

  Future<bool> signIn(String email, String password) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final res = await Supabase.instance.client.auth.signInWithPassword(
        email: email.trim(),
        password: password,
      );
      _currentUser = res.user;
      return true;
    } on AuthException catch (e) {
      _errorMessage = e.message;
      return false;
    } catch (e) {
      _errorMessage = 'Giriş yapılamadı: $e';
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<bool> signUp(String email, String password, {String? displayName}) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final res = await Supabase.instance.client.auth.signUp(
        email: email.trim(),
        password: password,
        data: displayName != null && displayName.isNotEmpty
            ? {'display_name': displayName.trim()}
            : null,
      );
      _currentUser = res.user;
      return true;
    } on AuthException catch (e) {
      _errorMessage = e.message;
      return false;
    } catch (e) {
      _errorMessage = 'Kayıt oluşturulamadı: $e';
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> signOut() async {
    await Supabase.instance.client.auth.signOut();
    _currentUser = null;
    _isPasswordRecovery = false;
    await PushBridge.instance.syncFromSession(guardActive: false);
    notifyListeners();
  }

  /// E-posta adresine şifre sıfırlama bağlantısı / kodu gönderir (uygulama deep link destekli)
  Future<bool> sendPasswordReset(String email) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      await Supabase.instance.client.auth.resetPasswordForEmail(
        email.trim(),
        redirectTo: 'kairon://reset-callback',
      );
      return true;
    } on AuthException catch (e) {
      _errorMessage = e.message;
      return false;
    } catch (e) {
      _errorMessage = 'Sıfırlama isteği gönderilemedi: $e';
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Maildeki link (localhost dahil) veya OTP kodunu uygulama içinde doğrulayıp şifre sıfırlama oturumu açar
  Future<bool> verifyRecoveryTokenOrUrl({
    required String email,
    required String input,
  }) async {
    final raw = input.trim();
    if (raw.isEmpty) {
      _errorMessage = 'Lütfen e-postadaki kodu veya bağlantıyı yapıştırın.';
      notifyListeners();
      return false;
    }

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final looksLikeUrl = raw.contains('://') ||
          raw.contains('code=') ||
          raw.contains('access_token=') ||
          raw.contains('token_hash=') ||
          raw.startsWith('localhost');

      if (looksLikeUrl) {
        var normalized = raw;
        if (normalized.startsWith('localhost')) {
          normalized = 'http://$normalized';
        } else if (!normalized.contains('://')) {
          normalized = 'kairon://reset-callback${normalized.startsWith('?') || normalized.startsWith('#') ? '' : '?'}$normalized';
        }
        final uri = Uri.parse(normalized);
        final tokenHash = uri.queryParameters['token_hash'];
        if (tokenHash != null && tokenHash.isNotEmpty) {
          final res = await Supabase.instance.client.auth.verifyOTP(
            type: OtpType.recovery,
            tokenHash: tokenHash,
          );
          if (res.session != null) {
            _currentUser = res.session!.user;
            _isPasswordRecovery = true;
            return true;
          }
          _errorMessage = 'Bağlantı doğrulandı ancak oturum oluşturulamadı.';
          return false;
        }

        final res = await Supabase.instance.client.auth.getSessionFromUrl(uri);
        _currentUser = res.session.user;
        _isPasswordRecovery = true;
        return true;
      }

      if (email.trim().isEmpty) {
        _errorMessage = 'Kod ile doğrulama için e-posta adresinizi girin.';
        return false;
      }

      final res = await Supabase.instance.client.auth.verifyOTP(
        email: email.trim(),
        token: raw.replaceAll(RegExp(r'\s+'), ''),
        type: OtpType.recovery,
      );
      if (res.session != null) {
        _currentUser = res.session!.user;
        _isPasswordRecovery = true;
        return true;
      }
      _errorMessage = 'Geçersiz veya süresi dolmuş kurtarma kodu.';
      return false;
    } on AuthException catch (e) {
      _errorMessage = e.message;
      return false;
    } catch (e) {
      _errorMessage = 'Kurtarma doğrulanamadı: $e';
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Aktif şifre sıfırlama oturumunda kullanıcının yeni parolasını kaydeder
  Future<bool> updatePassword(String newPassword) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final res = await Supabase.instance.client.auth.updateUser(
        UserAttributes(password: newPassword),
      );
      if (res.user != null) {
        _currentUser = res.user;
      }
      _isPasswordRecovery = false;
      return true;
    } on AuthException catch (e) {
      _errorMessage = e.message;
      return false;
    } catch (e) {
      _errorMessage = 'Şifre güncellenemedi: $e';
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> cancelPasswordRecovery() async {
    _isPasswordRecovery = false;
    await signOut();
  }

  /// 6 Haneli PIN veya QR kod ile gelen cihazı sahiplenme (Device Claiming)
  Future<Map<String, dynamic>> claimDevice(String code) async {
    if (!isAuthenticated) {
      return {'success': false, 'message': 'Önce giriş yapmalısınız.'};
    }

    // URL'den veya metinden PIN'i ayıkla (Örn: kairon://pair?pin=849201 -> 849201)
    var token = code.trim().toUpperCase();
    if (token.contains('PIN=')) {
      token = token.split('PIN=').last.split('&').first.trim();
    }
    final regMatch = RegExp(r'\b\d{6}\b').firstMatch(token);
    if (regMatch != null) {
      token = regMatch.group(0)!;
    }

    _isLoading = true;
    notifyListeners();

    try {
      final userId = _currentUser!.id;
      final nowStr = DateTime.now().toUtc().toIso8601String();

      // 1. pairing_sessions tablosunda ara (PC Ajanı veya Robot oturumu)
      final session = await Supabase.instance.client
          .from('pairing_sessions')
          .select()
          .eq('pairing_token', token)
          .maybeSingle();

      if (session != null) {
        if (session['claimed_by'] != null && session['claimed_by'] != userId) {
          return {'success': false, 'message': 'Bu cihaz zaten başka bir hesaba eşleştirilmiş.'};
        }

        final deviceType = session['device_type'] as String? ?? 'robot';
        await Supabase.instance.client.from('pairing_sessions').update({
          'claimed_by': userId,
          'claimed_at': nowStr,
        }).eq('id', session['id']);

        if (deviceType == 'robot') {
          await Supabase.instance.client.from('robot_state').update({
            'owner_id': userId,
            'pairing_token': null,
          }).eq('id', 1);
          _claimOrphanDataSafe(userId);
        } else if (deviceType == 'pc') {
          await Supabase.instance.client.from('pc_agent_state').update({
            'owner_id': userId,
          }).eq('id', 1);
        }

        return {
          'success': true,
          'deviceType': deviceType,
          'message': '${deviceType == "pc" ? "Bilgisayar Ajanı" : "Kairon Robotu"} başarıyla hesabınıza bağlandı!',
        };
      }

      // 2. robot_state tablosundaki pairing_token ile robot eşleşmesi
      final robotRow = await Supabase.instance.client
          .from('robot_state')
          .select()
          .eq('id', 1)
          .maybeSingle();

      if (robotRow != null) {
        final existingOwner = robotRow['owner_id'] as String?;
        // Robot zaten başka bir kullanıcıya aitse eşleşmeye izin verme
        if (existingOwner != null && existingOwner.isNotEmpty && existingOwner != userId) {
          return {
            'success': false,
            'message': 'Bu robot zaten başka bir kullanıcıya bağlı. Eşleştirmek için robotu sıfırlayın (/wipe).'
          };
        }

        final robotPin = (robotRow['pairing_token'] as String?)?.trim();
        // PIN doğrulaması: Eğer robot zaten yeni PIN ürettiyse birebir o PIN gerekir; aksi halde varsayılan PIN 849201 kabul edilir
        final isPinMatch = (robotPin != null && robotPin.isNotEmpty)
            ? (robotPin == token)
            : (token == "849201");

        if (isPinMatch) {
          await Supabase.instance.client.from('robot_state').update({
            'owner_id': userId,
            'pairing_token': null,
          }).eq('id', 1);
          _claimOrphanDataSafe(userId);

          return {
            'success': true,
            'deviceType': 'robot',
            'message': 'Kairon Robotu başarıyla hesabınıza bağlandı!',
          };
        }
      }

      return {'success': false, 'message': 'Geçersiz eşleşme kodu ($token).'};
    } catch (e) {
      return {'success': false, 'message': 'Eşleştirme hatası: $e'};
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Sahipsiz tüm önceki verileri (hafızalar, özel günler, takip) kullanıcıya bağlar
  Future<void> _claimOrphanDataSafe(String userId) async {
    try {
      await Supabase.instance.client.rpc('claim_all_unassigned_data_to_user', params: {
        'target_user_id': userId,
      });
    } catch (e) {
      debugPrint('Mevcut veri sahiplendirme atlandı: $e');
    }
  }
}

extension DateTimeIso on DateTime {
  String isoformat() => toIso8601String();
}
