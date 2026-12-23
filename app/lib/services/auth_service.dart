import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hive_repository.dart';
import 'secure_kv_store.dart';

class ManagedUserProfile {
  final String id;
  final String email;
  final String displayName;
  final String role; // 'admin' | 'helper' | 'viewer'
  final bool isApproved;
  final bool isActive;
  final DateTime? createdAt;

  const ManagedUserProfile({
    required this.id,
    required this.email,
    required this.displayName,
    required this.role,
    required this.isApproved,
    required this.isActive,
    this.createdAt,
  });

  String get username => AuthService.extractUsernameFromStoredEmail(
    email,
    fallback: displayName,
  );

  factory ManagedUserProfile.fromJson(Map<String, dynamic> json) {
    final String parsedRole = (json['role'] ?? 'viewer').toString();
    return ManagedUserProfile(
      id: (json['id'] ?? '').toString(),
      email: (json['email'] ?? '').toString(),
      displayName: (json['display_name'] ?? 'Méhész').toString(),
      role: parsedRole,
      isApproved:
          json['is_approved'] as bool? ?? (parsedRole == 'admin'),
      isActive: json['is_active'] as bool? ?? true,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())?.toLocal()
          : null,
    );
  }

  String get roleLabel {
    switch (role) {
      case 'admin':
        return 'Főni (Admin)';
      case 'helper':
        return 'Segítő (Méhész)';
      default:
        return 'Megfigyelő (Csak olvasás)';
    }
  }
}

class ManagedBleDevice {
  final String deviceId;
  final String userId;
  final String deviceLabel;
  final String tagId;
  final bool isEnabled;
  final DateTime? updatedAt;

  const ManagedBleDevice({
    required this.deviceId,
    required this.userId,
    required this.deviceLabel,
    required this.tagId,
    required this.isEnabled,
    this.updatedAt,
  });

  factory ManagedBleDevice.fromJson(Map<String, dynamic> json) {
    return ManagedBleDevice(
      deviceId: (json['device_id'] ?? '').toString(),
      userId: (json['user_id'] ?? '').toString(),
      deviceLabel: (json['device_label'] ?? 'Telefon').toString(),
      tagId: (json['tag_id'] ?? '').toString().toUpperCase(),
      isEnabled: json['is_enabled'] as bool? ?? true,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())?.toLocal()
          : null,
    );
  }
}

/// Központi hitelesítési, jogosultságkezelési, biometriai + kesztyűbarát PIN,
/// „Terepi műszak” (3 óra) és BLE „Főni/Segítő” azonosító-sugárzó szolgáltatás.
class AuthService extends ChangeNotifier {
  static final AuthService instance = AuthService._internal();
  AuthService._internal();

  static const int kBleManufacturerId = 0xBEE5;
  static const String kSyntheticEmailDomain = 'kaptar.local';
  static const Duration kDefaultFieldShiftDuration = Duration(hours: 3);
  static const Duration kBackgroundRelockGrace = Duration(minutes: 2);

  static const MethodChannel _bleBeaconChannel = MethodChannel(
    'hive_monitor/ble_beacon',
  );

  /// Sima felhasználónév normalizálása (ékezetek/szóközök kezelésével) és belső
  /// Supabase Auth szintetikus azonosítóvá alakítása (`<username>@kaptar.local`),
  /// hogy a felhasználónak soha ne kelljen e-mail címet megadnia!
  static String normalizeUsernameSlug(String raw) {
    String s = raw.trim().toLowerCase();
    const Map<String, String> accents = {
      'á': 'a',
      'é': 'e',
      'í': 'i',
      'ó': 'o',
      'ö': 'o',
      'ő': 'o',
      'ú': 'u',
      'ü': 'u',
      'ű': 'u',
    };
    accents.forEach((k, v) => s = s.replaceAll(k, v));
    s = s.replaceAll(RegExp(r'\s+'), '_');
    s = s.replaceAll(RegExp(r'[^a-z0-9._-]'), '');
    return s;
  }

  static String usernameToSupabaseEmail(String rawUsernameOrEmail) {
    final trimmed = rawUsernameOrEmail.trim();
    if (trimmed.isEmpty) return '';
    // Visszafelé kompatibilitás: ha valaki korábbi valós e-mailt írna be, azt is elfogadja
    if (trimmed.contains('@') && trimmed.contains('.')) {
      return trimmed.toLowerCase();
    }
    final slug = normalizeUsernameSlug(trimmed);
    if (slug.isEmpty) return '';
    return '$slug@$kSyntheticEmailDomain';
  }

  static String extractUsernameFromStoredEmail(
    String? storedEmail, {
    String fallback = '',
  }) {
    final raw = (storedEmail ?? '').trim();
    if (raw.isEmpty) return fallback;
    if (raw.toLowerCase().endsWith('@$kSyntheticEmailDomain')) {
      return raw.substring(0, raw.length - (kSyntheticEmailDomain.length + 1));
    }
    if (raw.contains('@')) {
      return raw.split('@').first;
    }
    return raw;
  }

  final LocalAuthentication _localAuth = LocalAuthentication();
  http.Client? _httpClientInstance;
  http.Client get _http {
    if (_httpClientInstance != null) return _httpClientInstance!;
    final raw = HttpClient()
      ..maxConnectionsPerHost = 3
      ..idleTimeout = const Duration(seconds: 4);
    _httpClientInstance = IOClient(raw);
    return _httpClientInstance!;
  }

  /// Azonnali TCP/TLS socket bontás az app bezárásakor vagy háttérbe küldésekor.
  void closeNetworkConnections() {
    final client = _httpClientInstance;
    _httpClientInstance = null;
    try {
      client?.close();
    } catch (_) {}
  }

  bool _initialized = false;
  bool _userManagementEnabled = false; // Alapértelmezetten KIKAPCSOLVA!
  bool _busy = false;
  String? _lastError;
  bool _migrationMissingWarning = false;

  // Natív Supabase Auth munkamenet
  String? _userId;
  String? _userEmail;
  String _displayName = 'Méhész';
  String _role = 'viewer'; // 'admin' | 'helper' | 'viewer'
  bool _isApproved = true;
  bool _isAccountActive = true;
  String? _accessToken;
  String? _refreshToken;
  DateTime? _tokenExpiresAt;

  // Helyi biztonsági feloldás (Arc / Ujjlenyomat + Kesztyűbarát 4-jegyű PIN + Terepi műszak)
  bool _isSessionLocked = false;
  String? _pinHash;
  int _failedPinAttempts = 0;
  DateTime? _pinLockoutUntil;
  bool _biometricEnabled = true;
  bool _deviceSupportsBiometrics = false;
  DateTime? _fieldShiftUntil;
  DateTime? _backgroundedAt;

  int get failedPinAttempts => _failedPinAttempts;
  int get pinLockoutRemainingSeconds {
    if (_pinLockoutUntil == null) return 0;
    final rem = _pinLockoutUntil!.difference(DateTime.now()).inSeconds;
    return rem > 0 ? rem : 0;
  }
  bool get isPinLockedOut => pinLockoutRemainingSeconds > 0;

  // Telefon egyedi BLE kriptográfiai azonosítója (Supabase -> Szerver -> Monitorok)
  String _deviceId = '';
  String _deviceLabel = 'Android Telefon';
  String _bleTagId = ''; // 8 hex karakter (4 bájt)
  String _bleSecretHex = ''; // 32 hex karakter (16 bájt)
  bool _deviceBleEnabled = true;
  bool _isBleAdvertising = false;
  bool _bluetoothEnabledOnPhone = true;
  String? _bleAdvError;

  Timer? _bleRotateTimer;
  Timer? _shiftTicker;

  // Adminisztrációs listák (Főni számára)
  List<ManagedUserProfile> _allProfiles = [];
  List<ManagedBleDevice> _allDevices = [];

  bool get isInitialized => _initialized;
  bool get isUserManagementEnabled => _userManagementEnabled;
  bool get isBusy => _busy;
  String? get lastError => _lastError;
  bool get migrationMissingWarning => _migrationMissingWarning;

  bool get isAuthenticated => _userId != null && _userId!.isNotEmpty;
  String? get userId => _userId;
  String get userEmail => _userEmail ?? '';
  String get username => extractUsernameFromStoredEmail(
    _userEmail,
    fallback: _displayName,
  );
  String get displayName =>
      !_userManagementEnabled ? 'Főni (Belépés nélkül)' : _displayName;
  String get role => !_userManagementEnabled ? 'admin' : _role;
  bool get isApproved => !_userManagementEnabled || _isApproved;
  bool get isAccountActive => !_userManagementEnabled || _isAccountActive;
  String? get accessToken => _accessToken;

  bool get isAdmin =>
      !_userManagementEnabled ||
      (isAuthenticated && _isAccountActive && _isApproved && _role == 'admin');
  bool get canEditHives =>
      !_userManagementEnabled ||
      (isAuthenticated &&
          _isAccountActive &&
          _isApproved &&
          (_role == 'admin' || _role == 'helper'));
  bool get canDisarmHiveAlarms =>
      !_userManagementEnabled ||
      (isAuthenticated &&
          _isAccountActive &&
          _isApproved &&
          (_role == 'admin' || _role == 'helper'));
  bool get isViewerOnly =>
      _userManagementEnabled &&
      (!isAuthenticated ||
          !_isAccountActive ||
          !_isApproved ||
          _role == 'viewer');
  int get pendingApprovalCount =>
      _allProfiles.where((u) => !u.isApproved && u.isActive).length;

  String get roleDisplayLabel {
    switch (_role) {
      case 'admin':
        return 'Főni (Admin)';
      case 'helper':
        return 'Segítő (Méhész)';
      default:
        return 'Megfigyelő (Csak olvasás)';
    }
  }

  bool get hasPinConfigured => _pinHash != null && _pinHash!.isNotEmpty;
  bool get needsInitialPinSetup =>
      _userManagementEnabled && isAuthenticated && !hasPinConfigured;
  bool get biometricEnabled => _biometricEnabled;
  bool get deviceSupportsBiometrics => _deviceSupportsBiometrics;

  bool get isFieldShiftActive =>
      _fieldShiftUntil != null && _fieldShiftUntil!.isAfter(DateTime.now());
  DateTime? get fieldShiftUntil => isFieldShiftActive ? _fieldShiftUntil : null;
  Duration get fieldShiftRemaining => isFieldShiftActive
      ? _fieldShiftUntil!.difference(DateTime.now())
      : Duration.zero;

  bool get isSessionLocked =>
      _userManagementEnabled &&
      isAuthenticated &&
      !needsInitialPinSetup &&
      _isSessionLocked &&
      !isFieldShiftActive;

  String get deviceId => _deviceId;
  String get deviceLabel => _deviceLabel;
  String get bleTagId => _bleTagId;
  bool get deviceBleEnabled => _deviceBleEnabled;
  bool get isBleAdvertising => _isBleAdvertising;
  bool get bluetoothEnabledOnPhone => _bluetoothEnabledOnPhone;
  String? get bleAdvError => _bleAdvError;

  List<ManagedUserProfile> get allProfiles =>
      List.unmodifiable(_allProfiles);
  List<ManagedBleDevice> get allDevices => List.unmodifiable(_allDevices);

  String _cleanSupabaseBaseUrl() {
    String u = HiveRepository.instance.supabaseUrl.trim();
    if (u.isEmpty) return '';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  String _anonKey() => HiveRepository.instance.supabaseAnonKey.trim();

  bool get isSupabaseConfigured =>
      _cleanSupabaseBaseUrl().isNotEmpty && _anonKey().isNotEmpty;

  Future<void> init() async {
    if (_initialized) return;
    final prefs = await SharedPreferences.getInstance();

    // 0. Felhasználókezelés főkapcsoló (alapértelmezetten: false = KIKAPCSOLVA!)
    _userManagementEnabled =
        prefs.getBool('user_management_enabled') ?? false;

    // 1. Eszköz kriptográfiai BLE-azonosítójának betöltése vagy egyszeri generálása
    _deviceId = prefs.getString('auth_ble_device_id') ?? '';
    _bleTagId = prefs.getString('auth_ble_tag_id') ?? '';
    _bleSecretHex =
        await SecureKvStore.instance.read(
          'auth_ble_secret_hex',
          legacyPrefsKey: 'auth_ble_secret_hex',
        ) ??
        '';
    _deviceLabel =
        prefs.getString('auth_ble_device_label') ??
        (Platform.isAndroid ? 'Android Telefon' : 'Mobil eszköz');
    _deviceBleEnabled = prefs.getBool('auth_ble_enabled') ?? true;

    if (_deviceId.isEmpty || _bleTagId.length != 8 || _bleSecretHex.length != 32) {
      final rnd = math.Random.secure();
      String hexBytes(int count) => List.generate(
        count,
        (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join().toUpperCase();
      _bleTagId = hexBytes(4); // 8 hex karakter
      _bleSecretHex = hexBytes(16); // 32 hex karakter (128-bit HMAC kulcs)
      _deviceId = 'DEV_$_bleTagId';
      await prefs.setString('auth_ble_device_id', _deviceId);
      await prefs.setString('auth_ble_tag_id', _bleTagId);
      await SecureKvStore.instance.write(
        'auth_ble_secret_hex',
        _bleSecretHex,
        removeLegacyPrefsKey: 'auth_ble_secret_hex',
      );
    }

    // 2. Mentett munkamenet és PIN / Terepi műszak visszatöltése (offline pusztai induláshoz is!)
    _userId = prefs.getString('auth_user_id');
    _userEmail = prefs.getString('auth_user_email');
    _displayName = prefs.getString('auth_display_name') ?? 'Méhész';
    _role = prefs.getString('auth_user_role') ?? 'viewer';
    _isApproved = prefs.getBool('auth_account_approved') ?? (_role == 'admin');
    _isAccountActive = prefs.getBool('auth_account_active') ?? true;
    _accessToken = await SecureKvStore.instance.read(
      'auth_access_token',
      legacyPrefsKey: 'auth_access_token',
    );
    _refreshToken = await SecureKvStore.instance.read(
      'auth_refresh_token',
      legacyPrefsKey: 'auth_refresh_token',
    );
    final String? expRaw = prefs.getString('auth_token_expires_at');
    _tokenExpiresAt = expRaw != null ? DateTime.tryParse(expRaw) : null;

    _pinHash = await SecureKvStore.instance.read(
      'auth_pin_sha256',
      legacyPrefsKey: 'auth_pin_sha256',
    );
    _failedPinAttempts = prefs.getInt('auth_pin_failed_attempts') ?? 0;
    final String? lockoutRaw = prefs.getString('auth_pin_lockout_until');
    if (lockoutRaw != null) {
      final parsedLockout = DateTime.tryParse(lockoutRaw);
      if (parsedLockout != null && parsedLockout.isAfter(DateTime.now())) {
        _pinLockoutUntil = parsedLockout;
      } else {
        // Lejárt zárolás esetén nullázzuk a számlálót, hogy ne azonnal zárjon vissza
        _pinLockoutUntil = null;
        _failedPinAttempts = 0;
        await prefs.remove('auth_pin_lockout_until');
        await prefs.remove('auth_pin_failed_attempts');
      }
    }
    _biometricEnabled = prefs.getBool('auth_biometric_enabled') ?? true;
    final String? shiftRaw = prefs.getString('auth_field_shift_until');
    if (shiftRaw != null) {
      final parsed = DateTime.tryParse(shiftRaw);
      if (parsed != null && parsed.isAfter(DateTime.now())) {
        _fieldShiftUntil = parsed;
      }
    }

    try {
      final bool canCheck = await _localAuth.canCheckBiometrics;
      final bool isSupported = await _localAuth.isDeviceSupported();
      _deviceSupportsBiometrics = canCheck || isSupported;
    } catch (_) {
      _deviceSupportsBiometrics = false;
    }

    // Ha be van kapcsolva a felhasználókezelés, be van jelentkezve és nincs aktív 3 órás Terepi műszak, hidegindításkor kérjük a biometriát/PIN-t!
    if (_userManagementEnabled &&
        isAuthenticated &&
        hasPinConfigured &&
        !isFieldShiftActive) {
      _isSessionLocked = true;
    }

    _initialized = true;
    _startPeriodicTimers();
    notifyListeners();

    if (_userManagementEnabled && isAuthenticated) {
      unawaited(_refreshSessionAndProfileSilently());
      unawaited(_syncBleBeaconAdvertising());
    }
  }

  Future<void> setUserManagementEnabled(bool enabled) async {
    if (_userManagementEnabled == enabled) return;
    _userManagementEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('user_management_enabled', enabled);

    if (!enabled) {
      _isSessionLocked = false;
      _lastError = null;
      await _stopBleAdvertisingNative();
      unawaited(_syncStrictRlsModeToSupabase(false));
    } else if (isAuthenticated) {
      unawaited(_refreshSessionAndProfileSilently());
      unawaited(_syncBleBeaconAdvertising());
      if (isAdmin) {
        unawaited(_syncStrictRlsModeToSupabase(true));
      }
    }
    notifyListeners();
  }

  Future<void> _syncStrictRlsModeToSupabase(bool strictEnabled) async {
    if (!isSupabaseConfigured) return;
    final base = _cleanSupabaseBaseUrl();
    try {
      await _http
          .patch(
            Uri.parse('$base/rest/v1/app_security_config?id=eq.1'),
            headers: _authedRestHeaders(),
            body: jsonEncode({
              'strict_auth_only': strictEnabled,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            }),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  void _startPeriodicTimers() {
    _bleRotateTimer?.cancel();
    _bleRotateTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      _syncBleBeaconAdvertising();
    });

    _shiftTicker?.cancel();
    _shiftTicker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_fieldShiftUntil != null && !_fieldShiftUntil!.isAfter(DateTime.now())) {
        _fieldShiftUntil = null;
        SharedPreferences.getInstance().then(
          (p) => p.remove('auth_field_shift_until'),
        );
        _syncBleBeaconAdvertising();
        notifyListeners();
      }
    });
  }

  /// App életciklus kezelése: háttérbe küldéskor / bezáráskor azonnal bontjuk a nyitott
  /// HTTP/TLS kapcsolatokat, és ha 2 percnél tovább volt háttérben (Terepi műszak nélkül), visszazár!
  void onAppLifecycleChanged(bool inForeground) {
    if (!inForeground) {
      closeNetworkConnections();
      if (!_userManagementEnabled) return;
      _backgroundedAt = DateTime.now();
      // Ha aktív a Terepi műszak, a BLE sugárzás a háttérben is tovább fut!
      if (!isFieldShiftActive) {
        unawaited(_stopBleAdvertisingNative());
      }
      return;
    }

    if (!_userManagementEnabled) return;

    if (isAuthenticated && hasPinConfigured && !isFieldShiftActive) {
      if (_backgroundedAt != null &&
          DateTime.now().difference(_backgroundedAt!) >= kBackgroundRelockGrace) {
        _isSessionLocked = true;
        notifyListeners();
      }
    }
    _backgroundedAt = null;
    unawaited(_refreshSessionAndProfileSilently());
    unawaited(_syncBleBeaconAdvertising());
  }

  // ==========================================================================
  // 1. NATÍV SUPABASE AUTH (SIGN IN / SIGN UP / REFRESH / SIGN OUT)
  // ==========================================================================

  Future<bool> signInWithPassword({
    required String username,
    required String password,
  }) async {
    final base = _cleanSupabaseBaseUrl();
    final key = _anonKey();
    if (base.isEmpty || key.isEmpty) {
      _lastError =
          'Előbb állítsd be a Supabase URL-t és Anon kulcsot a jobb felső fogaskerék ikonnal!';
      notifyListeners();
      return false;
    }

    final resolvedEmail = usernameToSupabaseEmail(username);
    if (resolvedEmail.isEmpty) {
      _lastError = 'Adj meg érvényes felhasználónevet (betűk, számok)!';
      notifyListeners();
      return false;
    }

    _busy = true;
    _lastError = null;
    notifyListeners();

    try {
      final res = await _http
          .post(
            Uri.parse('$base/auth/v1/token?grant_type=password'),
            headers: {
              'apikey': key,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'email': resolvedEmail,
              'password': password,
            }),
          )
          .timeout(const Duration(seconds: 10));

      final Map<String, dynamic> body = res.body.isNotEmpty
          ? Map<String, dynamic>.from(jsonDecode(res.body) as Map)
          : <String, dynamic>{};

      if (res.statusCode < 200 || res.statusCode >= 300) {
        final msg =
            (body['error_description'] ?? body['msg'] ?? body['message'] ?? '')
                .toString();
        _lastError = _translateAuthError(msg, res.statusCode);
        _busy = false;
        notifyListeners();
        return false;
      }

      await _applyAuthSessionPayload(body);
      await fetchOwnProfileAndSyncDevice();
      _isSessionLocked = false;
      _busy = false;
      unawaited(_syncBleBeaconAdvertising());
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = 'Hálózati hiba belépéskor: $e';
      _busy = false;
      notifyListeners();
      return false;
    }
  }

  Future<String?> signUpWithPassword({
    required String username,
    required String password,
    String? displayName,
  }) async {
    final base = _cleanSupabaseBaseUrl();
    final key = _anonKey();
    if (base.isEmpty || key.isEmpty) {
      _lastError =
          'Előbb állítsd be a Supabase URL-t és Anon kulcsot a jobb felső fogaskerék ikonnal!';
      notifyListeners();
      return _lastError;
    }

    final cleanUsername = username.trim();
    final resolvedEmail = usernameToSupabaseEmail(cleanUsername);
    if (resolvedEmail.isEmpty || normalizeUsernameSlug(cleanUsername).length < 2) {
      _lastError =
          'A felhasználónév legalább 2 karakter legyen (betűk, számok)!';
      notifyListeners();
      return _lastError;
    }

    final chosenDisplayName =
        (displayName != null && displayName.trim().isNotEmpty)
        ? displayName.trim()
        : cleanUsername;

    _busy = true;
    _lastError = null;
    notifyListeners();

    try {
      final res = await _http
          .post(
            Uri.parse('$base/auth/v1/signup'),
            headers: {
              'apikey': key,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'email': resolvedEmail,
              'password': password,
              'data': {
                'username': normalizeUsernameSlug(cleanUsername),
                'display_name': chosenDisplayName,
              },
            }),
          )
          .timeout(const Duration(seconds: 10));

      final Map<String, dynamic> body = res.body.isNotEmpty
          ? Map<String, dynamic>.from(jsonDecode(res.body) as Map)
          : <String, dynamic>{};

      if (res.statusCode < 200 || res.statusCode >= 300) {
        final msg =
            (body['error_description'] ?? body['msg'] ?? body['message'] ?? '')
                .toString();
        _lastError = _translateAuthError(msg, res.statusCode);
        _busy = false;
        notifyListeners();
        return _lastError;
      }

      // Ha a Supabase-ben ki van kapcsolva a Confirm Email, azonnal kapunk access_token-t!
      if (body['access_token'] != null) {
        await _applyAuthSessionPayload(
          body,
          fallbackDisplayName: chosenDisplayName,
        );
        await fetchOwnProfileAndSyncDevice();
        _isSessionLocked = false;
        _busy = false;
        unawaited(_syncBleBeaconAdvertising());
        notifyListeners();
        return null;
      }

      // Ha be van kapcsolva a Confirm Email a Supabase Auth beállításokban:
      _busy = false;
      _lastError =
          'A Supabase projektben még be van kapcsolva az e-mail visszaigazolás! '
          'Kapcsold ki a Supabase Dashboard → Authentication → Providers → Email → "Confirm email" kapcsolót, hogy sima felhasználónévvel azonnal működjön!';
      notifyListeners();
      return _lastError;
    } catch (e) {
      _lastError = 'Hálózati hiba regisztrációkor: $e';
      _busy = false;
      notifyListeners();
      return _lastError;
    }
  }

  String _translateAuthError(String raw, int status) {
    final lower = raw.toLowerCase();
    if (lower.contains('invalid login credentials')) {
      return 'Hibás felhasználónév vagy jelszó!';
    }
    if (lower.contains('email not confirmed')) {
      return 'A Supabase-ben kapcsold ki a "Confirm email" opciót (Authentication → Providers → Email), hogy e-mail nélkül lehessen belépni!';
    }
    if (lower.contains('user already registered')) {
      return 'Ez a felhasználónév már foglalt!';
    }
    if (lower.contains('password should be at least')) {
      return 'A jelszónak legalább 6 karakter hosszúnak kell lennie!';
    }
    return raw.isNotEmpty ? raw : 'Hitelesítési hiba (HTTP $status)';
  }

  Future<void> _applyAuthSessionPayload(
    Map<String, dynamic> body, {
    String? fallbackDisplayName,
  }) async {
    _accessToken = body['access_token']?.toString();
    _refreshToken = body['refresh_token']?.toString();
    final int expiresIn = (body['expires_in'] as num?)?.toInt() ?? 3600;
    _tokenExpiresAt = DateTime.now().add(Duration(seconds: expiresIn));

    final Map<String, dynamic>? userMap = body['user'] is Map
        ? Map<String, dynamic>.from(body['user'] as Map)
        : null;
    if (userMap != null) {
      _userId = userMap['id']?.toString();
      _userEmail = userMap['email']?.toString();
      final meta = userMap['user_metadata'];
      if (meta is Map && meta['display_name'] != null) {
        _displayName = meta['display_name'].toString();
      } else if (fallbackDisplayName != null &&
          fallbackDisplayName.trim().isNotEmpty) {
        _displayName = fallbackDisplayName.trim();
      } else if (_userEmail != null && _userEmail!.contains('@')) {
        _displayName = _userEmail!.split('@').first;
      }
    }

    await _persistAuthState();
  }

  Future<void> _persistAuthState() async {
    final prefs = await SharedPreferences.getInstance();
    if (_userId != null) {
      await prefs.setString('auth_user_id', _userId!);
    } else {
      await prefs.remove('auth_user_id');
    }
    if (_userEmail != null) {
      await prefs.setString('auth_user_email', _userEmail!);
    } else {
      await prefs.remove('auth_user_email');
    }
    await prefs.setString('auth_display_name', _displayName);
    await prefs.setString('auth_user_role', _role);
    await prefs.setBool('auth_account_approved', _isApproved);
    await prefs.setBool('auth_account_active', _isAccountActive);
    if (_accessToken != null) {
      await SecureKvStore.instance.write(
        'auth_access_token',
        _accessToken!,
        removeLegacyPrefsKey: 'auth_access_token',
      );
    } else {
      await SecureKvStore.instance.delete(
        'auth_access_token',
        removeLegacyPrefsKey: 'auth_access_token',
      );
    }
    if (_refreshToken != null) {
      await SecureKvStore.instance.write(
        'auth_refresh_token',
        _refreshToken!,
        removeLegacyPrefsKey: 'auth_refresh_token',
      );
    } else {
      await SecureKvStore.instance.delete(
        'auth_refresh_token',
        removeLegacyPrefsKey: 'auth_refresh_token',
      );
    }
    if (_tokenExpiresAt != null) {
      await prefs.setString(
        'auth_token_expires_at',
        _tokenExpiresAt!.toIso8601String(),
      );
    } else {
      await prefs.remove('auth_token_expires_at');
    }
  }

  Future<void> _refreshSessionAndProfileSilently() async {
    if (!isAuthenticated || !isSupabaseConfigured) return;
    final base = _cleanSupabaseBaseUrl();
    final key = _anonKey();

    final bool needsTokenRefresh =
        _refreshToken != null &&
        _refreshToken!.isNotEmpty &&
        (_tokenExpiresAt == null ||
            _tokenExpiresAt!
                .subtract(const Duration(minutes: 5))
                .isBefore(DateTime.now()));

    if (needsTokenRefresh) {
      try {
        final res = await _http
            .post(
              Uri.parse('$base/auth/v1/token?grant_type=refresh_token'),
              headers: {
                'apikey': key,
                'Content-Type': 'application/json',
              },
              body: jsonEncode({'refresh_token': _refreshToken}),
            )
            .timeout(const Duration(seconds: 6));
        if (res.statusCode >= 200 && res.statusCode < 300 && res.body.isNotEmpty) {
          final body = Map<String, dynamic>.from(jsonDecode(res.body) as Map);
          await _applyAuthSessionPayload(body);
        }
      } catch (_) {
        // Offline a pusztában -> megtartjuk a helyi profilt és BLE kulcsot!
        return;
      }
    }

    await fetchOwnProfileAndSyncDevice();
  }

  Map<String, String> _authedRestHeaders() {
    final key = _anonKey();
    final token = (_accessToken != null && _accessToken!.isNotEmpty)
        ? _accessToken!
        : key;
    return {
      'apikey': key,
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };
  }

  /// Lekéri a bejelentkezett felhasználó szerepkörét (`admin` / `helper` / `viewer`)
  /// és szinkronizálja a telefon BLE-azonosítóját az `authorized_ble_devices` táblába!
  Future<void> fetchOwnProfileAndSyncDevice() async {
    if (!isAuthenticated || !isSupabaseConfigured) return;
    final base = _cleanSupabaseBaseUrl();

    try {
      final res = await _http
          .get(
            Uri.parse(
              '$base/rest/v1/user_profiles?id=eq.${Uri.encodeQueryComponent(_userId ?? '')}&select=*',
            ),
            headers: _authedRestHeaders(),
          )
          .timeout(const Duration(seconds: 6));

      if (res.statusCode == 404) {
        // Biztonságos (fail-closed) viselkedés: ha a migráció még nem futott le,
        // nem adunk automatikusan admin jogot, csak figyelmeztetjük a felhasználót.
        _migrationMissingWarning = true;
        _role = 'viewer';
        _isApproved = false;
        _isAccountActive = true;
        await _persistAuthState();
        notifyListeners();
        return;
      }

      if (res.statusCode >= 200 && res.statusCode < 300) {
        _migrationMissingWarning = false;
        final List<dynamic> rows = jsonDecode(res.body) as List<dynamic>;
        if (rows.isNotEmpty && rows.first is Map) {
          final prof = ManagedUserProfile.fromJson(
            Map<String, dynamic>.from(rows.first as Map),
          );
          _role = prof.role;
          _isApproved = prof.isApproved;
          _isAccountActive = prof.isActive;
          if (prof.displayName.isNotEmpty) {
            _displayName = prof.displayName;
          }
          await _persistAuthState();
        }
      }

      if (_userManagementEnabled && isAdmin) {
        unawaited(_syncStrictRlsModeToSupabase(true));
      }

      if (_isApproved && _isAccountActive) {
        await syncThisPhoneBleDeviceToSupabase();
      } else {
        await _stopBleAdvertisingNative();
      }
      if (isAdmin) {
        await loadAllUsersAndDevicesForAdmin();
      }
      await _syncBleBeaconAdvertising();
      notifyListeners();
    } catch (_) {
      // Hálózati hiba esetén a gyorsítótárazott szerepkör él tovább
    }
  }

  /// Felküldi (vagy letiltja) ennek a telefonnak a BLE-kulcsát a Supabase-be.
  Future<void> syncThisPhoneBleDeviceToSupabase() async {
    if (!isAuthenticated || !isSupabaseConfigured || _migrationMissingWarning) {
      return;
    }
    final base = _cleanSupabaseBaseUrl();
    final bool shouldEnableInDb = canDisarmHiveAlarms && _deviceBleEnabled;

    try {
      await _http
          .post(
            Uri.parse(
              '$base/rest/v1/authorized_ble_devices?on_conflict=device_id',
            ),
            headers: {
              ..._authedRestHeaders(),
              'Prefer': 'resolution=merge-duplicates,return=minimal',
            },
            body: jsonEncode({
              'device_id': _deviceId,
              'user_id': _userId,
              'device_label': _deviceLabel,
              'tag_id': _bleTagId,
              'ble_secret_hex': _bleSecretHex,
              'is_enabled': shouldEnableInDb,
              'last_seen_at': DateTime.now().toUtc().toIso8601String(),
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            }),
          )
          .timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('BLE eszköz Supabase szinkron hiba: $e');
    }
  }

  Future<void> updateThisDeviceSettings({
    String? newLabel,
    bool? bleEnabled,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (newLabel != null && newLabel.trim().isNotEmpty) {
      _deviceLabel = newLabel.trim();
      await prefs.setString('auth_ble_device_label', _deviceLabel);
    }
    if (bleEnabled != null) {
      _deviceBleEnabled = bleEnabled;
      await prefs.setBool('auth_ble_enabled', _deviceBleEnabled);
    }
    await syncThisPhoneBleDeviceToSupabase();
    await _syncBleBeaconAdvertising();
    notifyListeners();
  }

  Future<void> signOut() async {
    final base = _cleanSupabaseBaseUrl();
    // Kijelentkezés előtt kikapcsoljuk ennek a telefonnak a BLE riasztás-feloldó státuszát az adatbázisban
    if (isAuthenticated && isSupabaseConfigured && !_migrationMissingWarning) {
      try {
        await _http
            .patch(
              Uri.parse(
                '$base/rest/v1/authorized_ble_devices?device_id=eq.${Uri.encodeQueryComponent(_deviceId)}',
              ),
              headers: _authedRestHeaders(),
              body: jsonEncode({
                'is_enabled': false,
                'updated_at': DateTime.now().toUtc().toIso8601String(),
              }),
            )
            .timeout(const Duration(seconds: 4));
      } catch (_) {}
      try {
        await _http
            .post(
              Uri.parse('$base/auth/v1/logout'),
              headers: _authedRestHeaders(),
            )
            .timeout(const Duration(seconds: 3));
      } catch (_) {}
    }

    await _stopBleAdvertisingNative();
    _userId = null;
    _userEmail = null;
    _accessToken = null;
    _refreshToken = null;
    _tokenExpiresAt = null;
    _role = 'viewer';
    _isApproved = false;
    _isAccountActive = true;
    _isSessionLocked = false;
    _fieldShiftUntil = null;
    _pinHash = null;
    _failedPinAttempts = 0;
    _pinLockoutUntil = null;
    _allProfiles = [];
    _allDevices = [];

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('auth_field_shift_until');
    await SecureKvStore.instance.delete(
      'auth_pin_sha256',
      removeLegacyPrefsKey: 'auth_pin_sha256',
    );
    await prefs.remove('auth_pin_failed_attempts');
    await prefs.remove('auth_pin_lockout_until');
    await _persistAuthState();
    notifyListeners();
  }

  // ==========================================================================
  // 2. BIOMETRIA (ARC / UJJLENYOMAT) + KESZTYŰBARÁT PIN + TEREPI MŰSZAK (3 ÓRA)
  // ==========================================================================

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    int diff = 0;
    for (int i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  String _legacyHashPin(String pin) {
    final bytes = utf8.encode('KB_BEE_PIN_2026::$pin');
    return sha256.convert(bytes).toString();
  }

  String _derivePinHashV2(String pin, String saltHex) {
    final hmac = Hmac(sha256, utf8.encode(saltHex));
    List<int> digest = hmac.convert(utf8.encode(pin)).bytes;
    for (int i = 0; i < 10000; i++) {
      digest = hmac.convert(digest).bytes;
    }
    return digest.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  String _hashPin(String pin) {
    final rnd = math.Random.secure();
    final saltHex = List.generate(
      16,
      (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final derived = _derivePinHashV2(pin, saltHex);
    return 'v2:$saltHex:$derived';
  }

  bool _verifyPinHash(String candidatePin, String storedHash) {
    if (storedHash.startsWith('v2:')) {
      final parts = storedHash.split(':');
      if (parts.length != 3) return false;
      final candidate = _derivePinHashV2(candidatePin, parts[1]);
      return _constantTimeEquals(candidate, parts[2]);
    }
    return _constantTimeEquals(_legacyHashPin(candidatePin), storedHash);
  }

  Future<void> setFieldPin(String pin, {bool enableBiometrics = true}) async {
    final clean = pin.trim();
    if (clean.length < 4) return;
    _pinHash = _hashPin(clean);
    _failedPinAttempts = 0;
    _pinLockoutUntil = null;
    _biometricEnabled = enableBiometrics;
    _isSessionLocked = false;
    final prefs = await SharedPreferences.getInstance();
    await SecureKvStore.instance.write(
      'auth_pin_sha256',
      _pinHash!,
      removeLegacyPrefsKey: 'auth_pin_sha256',
    );
    await prefs.remove('auth_pin_failed_attempts');
    await prefs.remove('auth_pin_lockout_until');
    await prefs.setBool('auth_biometric_enabled', _biometricEnabled);
    unawaited(_syncBleBeaconAdvertising());
    notifyListeners();
  }

  Future<void> setBiometricEnabled(bool enabled) async {
    _biometricEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auth_biometric_enabled', enabled);
    notifyListeners();
  }

  bool unlockWithPin(String candidatePin, {bool activateFieldShift = false}) {
    if (_pinHash == null || isPinLockedOut) return false;
    final clean = candidatePin.trim();
    if (_verifyPinHash(clean, _pinHash!)) {
      _failedPinAttempts = 0;
      _pinLockoutUntil = null;
      // Régi SHA-256 hash automatikus frissítése v2-re sikeres belépéskor
      final bool needsUpgrade = !_pinHash!.startsWith('v2:');
      if (needsUpgrade) {
        _pinHash = _hashPin(clean);
      }
      SharedPreferences.getInstance().then((prefs) async {
        await prefs.remove('auth_pin_failed_attempts');
        await prefs.remove('auth_pin_lockout_until');
        if (needsUpgrade && _pinHash != null) {
          await SecureKvStore.instance.write(
            'auth_pin_sha256',
            _pinHash!,
            removeLegacyPrefsKey: 'auth_pin_sha256',
          );
        }
      });
      _isSessionLocked = false;
      if (activateFieldShift) {
        unawaited(startFieldShift());
      } else {
        unawaited(_syncBleBeaconAdvertising());
      }
      notifyListeners();
      return true;
    }

    _failedPinAttempts++;
    if (_failedPinAttempts >= 5) {
      final int shift = (_failedPinAttempts - 5).clamp(0, 4);
      final int lockoutSec = (30 * (1 << shift)).clamp(30, 300);
      _pinLockoutUntil = DateTime.now().add(Duration(seconds: lockoutSec));
    }
    final attemptsSnapshot = _failedPinAttempts;
    final lockoutSnapshot = _pinLockoutUntil?.toIso8601String();
    SharedPreferences.getInstance().then((prefs) async {
      await prefs.setInt('auth_pin_failed_attempts', attemptsSnapshot);
      if (lockoutSnapshot != null) {
        await prefs.setString('auth_pin_lockout_until', lockoutSnapshot);
      }
    });
    notifyListeners();
    return false;
  }

  Future<bool> authenticateWithBiometrics({
    bool activateFieldShift = false,
  }) async {
    if (!_deviceSupportsBiometrics || !_biometricEnabled) return false;
    try {
      final bool ok = await _localAuth.authenticate(
        localizedReason:
            'Azonosítsd magad arc- vagy ujjlenyomattal (sapka/propolisz esetén használd a lenti nagy PIN gombokat!)',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
          useErrorDialogs: true,
        ),
      );
      if (ok) {
        _isSessionLocked = false;
        _failedPinAttempts = 0;
        _pinLockoutUntil = null;
        SharedPreferences.getInstance().then((prefs) async {
          await prefs.remove('auth_pin_failed_attempts');
          await prefs.remove('auth_pin_lockout_until');
        });
        if (activateFieldShift) {
          await startFieldShift();
        } else {
          await _syncBleBeaconAdvertising();
        }
        notifyListeners();
      }
      return ok;
    } catch (e) {
      debugPrint('Biometriai azonosítás hiba: $e');
      return false;
    }
  }

  void lockSessionNow() {
    _fieldShiftUntil = null;
    _isSessionLocked = true;
    SharedPreferences.getInstance().then(
      (p) => p.remove('auth_field_shift_until'),
    );
    unawaited(_stopBleAdvertisingNative());
    notifyListeners();
  }

  /// Terepi műszak indítása (alapból 3 óra):
  /// - Beöltözés / méhészsapka / propoliszos kesztyű felvétele előtt elindítva
  ///   3 órán át nem kér újra ujjlenyomatot a telefon feloldásakor,
  /// - ÉS folyamatosan sugározza a titkosított BLE azonosítót a monitoroknak!
  Future<void> startFieldShift({
    Duration duration = kDefaultFieldShiftDuration,
  }) async {
    _isSessionLocked = false;
    _fieldShiftUntil = DateTime.now().add(duration);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'auth_field_shift_until',
      _fieldShiftUntil!.toIso8601String(),
    );
    await _syncBleBeaconAdvertising();
    notifyListeners();
  }

  Future<void> stopFieldShift() async {
    _fieldShiftUntil = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('auth_field_shift_until');
    await _syncBleBeaconAdvertising();
    notifyListeners();
  }

  // ==========================================================================
  // 3. KRIPTOGRÁFIAI GÖRDÜLŐ BLE HIRDETÉS (0xBEE5: TAG_4B + STEP_4B + HMAC_4B)
  // ==========================================================================

  Uint8List _hexToBytes(String hex) {
    final clean = hex.trim();
    final out = Uint8List(clean.length ~/ 2);
    for (int i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  Uint8List buildCurrentBleAuthPayload() {
    final Uint8List tagBytes = _hexToBytes(_bleTagId); // 4 bájt
    final Uint8List secretBytes = _hexToBytes(_bleSecretHex); // 16 bájt
    final int step30s = DateTime.now().millisecondsSinceEpoch ~/ 30000;

    final Uint8List msg = Uint8List(8);
    msg.setRange(0, 4, tagBytes);
    msg[4] = (step30s >> 24) & 0xFF;
    msg[5] = (step30s >> 16) & 0xFF;
    msg[6] = (step30s >> 8) & 0xFF;
    msg[7] = step30s & 0xFF;

    final digest = Hmac(sha256, secretBytes).convert(msg).bytes;

    final Uint8List packet = Uint8List(12);
    packet.setRange(0, 8, msg);
    packet[8] = digest[0];
    packet[9] = digest[1];
    packet[10] = digest[2];
    packet[11] = digest[3];
    return packet;
  }

  Future<void> _syncBleBeaconAdvertising() async {
    if (!Platform.isAndroid) return;

    final bool shouldAdvertise =
        _userManagementEnabled &&
        isAuthenticated &&
        canDisarmHiveAlarms &&
        _deviceBleEnabled &&
        (!isSessionLocked || isFieldShiftActive);

    if (!shouldAdvertise) {
      await _stopBleAdvertisingNative();
      return;
    }

    try {
      final Uint8List payload = buildCurrentBleAuthPayload();
      final dynamic res = await _bleBeaconChannel.invokeMethod(
        'startAdvertising',
        {
          'manufacturerId': kBleManufacturerId,
          'payload': payload,
        },
      );
      if (res is Map) {
        final bool adv = res['advertising'] == true || res['ok'] == true;
        final String? err = res['error']?.toString();
        final bool btOff = err == 'bluetooth_disabled';
        if (_isBleAdvertising != adv ||
            _bleAdvError != err ||
            _bluetoothEnabledOnPhone == btOff) {
          _isBleAdvertising = adv;
          _bleAdvError = err;
          _bluetoothEnabledOnPhone = !btOff;
          notifyListeners();
        }
      }
    } catch (e) {
      _isBleAdvertising = false;
      _bleAdvError = e.toString();
    }
  }

  Future<void> _stopBleAdvertisingNative() async {
    if (!Platform.isAndroid) return;
    try {
      await _bleBeaconChannel.invokeMethod('stopAdvertising');
    } catch (_) {}
    if (_isBleAdvertising) {
      _isBleAdvertising = false;
      notifyListeners();
    }
  }

  // ==========================================================================
  // 4. USER MANAGEMENT (FŐNI / ADMIN MŰVELETEK)
  // ==========================================================================

  Future<void> loadAllUsersAndDevicesForAdmin() async {
    if (!isAdmin || !isSupabaseConfigured || _migrationMissingWarning) return;
    final base = _cleanSupabaseBaseUrl();

    try {
      final profFuture = _http
          .get(
            Uri.parse(
              '$base/rest/v1/user_profiles?select=*&order=created_at.asc',
            ),
            headers: _authedRestHeaders(),
          )
          .timeout(const Duration(seconds: 6));

      final devFuture = _http
          .get(
            Uri.parse(
              '$base/rest/v1/authorized_ble_devices?select=*&order=updated_at.desc',
            ),
            headers: _authedRestHeaders(),
          )
          .timeout(const Duration(seconds: 6));

      final results = await Future.wait([profFuture, devFuture]);
      if (results[0].statusCode == 200) {
        final List<dynamic> pRows = jsonDecode(results[0].body);
        _allProfiles = pRows
            .whereType<Map>()
            .map((m) => ManagedUserProfile.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      if (results[1].statusCode == 200) {
        final List<dynamic> dRows = jsonDecode(results[1].body);
        _allDevices = dRows
            .whereType<Map>()
            .map((m) => ManagedBleDevice.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      notifyListeners();
    } catch (e) {
      debugPrint('Admin felhasználólista betöltési hiba: $e');
    }
  }

  Future<bool> adminUpdateUserRoleOrStatus({
    required String targetUserId,
    String? newRole,
    bool? newIsApproved,
    bool? newIsActive,
  }) async {
    if (!isAdmin || !isSupabaseConfigured) return false;
    final base = _cleanSupabaseBaseUrl();

    try {
      final Map<String, dynamic> patch = {
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };
      if (newRole != null) patch['role'] = newRole;
      if (newIsApproved != null) patch['is_approved'] = newIsApproved;
      if (newIsActive != null) patch['is_active'] = newIsActive;

      final res = await _http
          .patch(
            Uri.parse(
              '$base/rest/v1/user_profiles?id=eq.${Uri.encodeQueryComponent(targetUserId)}',
            ),
            headers: _authedRestHeaders(),
            body: jsonEncode(patch),
          )
          .timeout(const Duration(seconds: 6));

      if (res.statusCode >= 200 && res.statusCode < 300) {
        await loadAllUsersAndDevicesForAdmin();
        if (targetUserId == _userId) {
          await fetchOwnProfileAndSyncDevice();
        }
        return true;
      }
    } catch (e) {
      debugPrint('Admin szerepkör módosítási hiba: $e');
    }
    return false;
  }

  Future<bool> adminToggleDeviceEnabled({
    required String targetDeviceId,
    required bool enabled,
  }) async {
    if (!isAdmin || !isSupabaseConfigured) return false;
    final base = _cleanSupabaseBaseUrl();

    try {
      final res = await _http
          .patch(
            Uri.parse(
              '$base/rest/v1/authorized_ble_devices?device_id=eq.${Uri.encodeQueryComponent(targetDeviceId)}',
            ),
            headers: _authedRestHeaders(),
            body: jsonEncode({
              'is_enabled': enabled,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            }),
          )
          .timeout(const Duration(seconds: 6));

      if (res.statusCode >= 200 && res.statusCode < 300) {
        await loadAllUsersAndDevicesForAdmin();
        return true;
      }
    } catch (e) {
      debugPrint('Admin eszköz engedélyezés/tiltás hiba: $e');
    }
    return false;
  }
}
