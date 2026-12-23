import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../services/boss_presence_service.dart';
import '../services/hive_repository.dart';

class AuthGateScreen extends StatefulWidget {
  final Widget child;
  const AuthGateScreen({super.key, required this.child});

  @override
  State<AuthGateScreen> createState() => _AuthGateScreenState();
}

class _AuthGateScreenState extends State<AuthGateScreen>
    with WidgetsBindingObserver {
  final AuthService _auth = AuthService.instance;

  // Login / Regisztráció mezők (sima felhasználónév + jelszó, e-mail nélkül!)
  bool _isRegisterMode = false;
  final TextEditingController _usernameCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();
  bool _obscurePass = true;

  // Kesztyűbarát PIN beállító és feloldó mezők
  String _enteredPin = '';
  String _confirmFirstPin = '';
  String? _pinError;
  bool _activateShiftOnUnlock = true;
  bool _didAutoPromptBio = false;
  Timer? _lockoutTicker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _auth.addListener(_onAuthChanged);
    _auth.init().then((_) {
      if (!mounted) return;
      _ensureLockoutTicker();
      if (_auth.isSessionLocked) {
        _triggerAutoBiometricOnce();
      }
    });
  }

  @override
  void dispose() {
    _lockoutTicker?.cancel();
    _lockoutTicker = null;
    _auth.closeNetworkConnections();
    WidgetsBinding.instance.removeObserver(this);
    _auth.removeListener(_onAuthChanged);
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      HiveRepository.instance.setAppLifecycleActive(true);
      BossPresenceService.instance.setForegroundState(true);
      _auth.onAppLifecycleChanged(true);
      if (_auth.isSessionLocked && !_didAutoPromptBio) {
        _triggerAutoBiometricOnce();
      }
    } else if (state == AppLifecycleState.inactive) {
      HiveRepository.instance.flushPendingLocalStateImmediately();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _didAutoPromptBio = false;
      HiveRepository.instance.setAppLifecycleActive(false);
      BossPresenceService.instance.setForegroundState(false);
      _auth.onAppLifecycleChanged(false);
    }
  }

  void _triggerAutoBiometricOnce() {
    if (_didAutoPromptBio) return;
    if (!_auth.deviceSupportsBiometrics || !_auth.biometricEnabled) return;
    _didAutoPromptBio = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !_auth.isSessionLocked) return;
      await _auth.authenticateWithBiometrics(
        activateFieldShift: _activateShiftOnUnlock,
      );
    });
  }

  void _ensureLockoutTicker() {
    if (!_auth.isPinLockedOut) {
      _lockoutTicker?.cancel();
      _lockoutTicker = null;
      return;
    }
    if (_lockoutTicker != null) return;
    _lockoutTicker = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        _lockoutTicker = null;
        return;
      }
      if (_auth.isPinLockedOut) {
        setState(() {
          _pinError =
              'Túl sok hibás próbálkozás! Zárolva ${_auth.pinLockoutRemainingSeconds} mp-re.';
        });
      } else {
        t.cancel();
        _lockoutTicker = null;
        setState(() {
          _pinError = null;
        });
      }
    });
  }

  void _onAuthChanged() {
    if (mounted) {
      _ensureLockoutTicker();
      setState(() {});
    }
  }

  Future<void> _showSupabaseQuickConfigDialog() async {
    final repo = HiveRepository.instance;
    final urlCtrl = TextEditingController(text: repo.supabaseUrl);
    final keyCtrl = TextEditingController(text: repo.supabaseAnonKey);

    try {
      await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Colors.amberAccent, width: 1.5),
        ),
        title: const Row(
          children: [
            Icon(Icons.cloud_queue, color: Colors.amberAccent),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Supabase kapcsolat',
                style: TextStyle(color: Colors.white, fontSize: 17),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: urlCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'Supabase Project URL',
                  hintText: 'https://xxxx.supabase.co',
                  labelStyle: TextStyle(color: Colors.amberAccent),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: keyCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Supabase Anon Key',
                  labelStyle: TextStyle(color: Colors.amberAccent),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Mégse', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              await repo.setSupabaseConfig(urlCtrl.text, keyCtrl.text);
              if (ctx.mounted) Navigator.pop(ctx);
              if (mounted) setState(() {});
            },
            child: const Text(
              'Mentés',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
    } finally {
      urlCtrl.dispose();
      keyCtrl.dispose();
    }
  }

  Future<void> _submitAuthForm() async {
    final username = _usernameCtrl.text.trim();
    final pass = _passwordCtrl.text;
    if (username.isEmpty || pass.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Add meg a felhasználónevet és a jelszót!'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    if (_isRegisterMode) {
      final err = await _auth.signUpWithPassword(
        username: username,
        password: pass,
        displayName: username,
      );
      if (!mounted) return;
      if (err == null) {
        _passwordCtrl.clear();
      }
    } else {
      final ok = await _auth.signInWithPassword(
        username: username,
        password: pass,
      );
      if (ok && mounted) {
        _passwordCtrl.clear();
      }
    }
  }

  void _onPinDigitTap(String digit, {required bool isSetupMode}) {
    if (_enteredPin.length >= 4) return;
    setState(() {
      _pinError = null;
      _enteredPin += digit;
    });

    if (_enteredPin.length == 4) {
      if (isSetupMode) {
        if (_confirmFirstPin.isEmpty) {
          setState(() {
            _confirmFirstPin = _enteredPin;
            _enteredPin = '';
          });
        } else if (_confirmFirstPin == _enteredPin) {
          final chosen = _enteredPin;
          setState(() {
            _enteredPin = '';
            _confirmFirstPin = '';
          });
          _auth.setFieldPin(chosen).then((_) {
            if (_activateShiftOnUnlock) {
              _auth.startFieldShift();
            }
          });
        } else {
          setState(() {
            _enteredPin = '';
            _confirmFirstPin = '';
            _pinError = 'A két PIN nem egyezik, próbáld újra!';
          });
        }
      } else {
        if (_auth.isPinLockedOut) {
          _ensureLockoutTicker();
          setState(() {
            _enteredPin = '';
            _pinError =
                'Túl sok hibás próbálkozás! Próbáld újra ${_auth.pinLockoutRemainingSeconds} mp múlva.';
          });
          return;
        }
        final ok = _auth.unlockWithPin(
          _enteredPin,
          activateFieldShift: _activateShiftOnUnlock,
        );
        if (!ok) {
          _ensureLockoutTicker();
          setState(() {
            _enteredPin = '';
            _pinError = _auth.isPinLockedOut
                ? 'Túl sok hibás próbálkozás! Zárolva ${_auth.pinLockoutRemainingSeconds} mp-re.'
                : 'Hibás PIN-kód! (${_auth.failedPinAttempts}/5)';
          });
        } else {
          _lockoutTicker?.cancel();
          _lockoutTicker = null;
          setState(() {
            _enteredPin = '';
            _pinError = null;
          });
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_auth.isInitialized) {
      return const Scaffold(
        backgroundColor: Color(0xFF0F172A),
        body: Center(
          child: CircularProgressIndicator(color: Colors.amberAccent),
        ),
      );
    }

    // Ha a felhasználókezelés ki van kapcsolva (alapértelmezett), azonnal a főképernyőt mutatjuk!
    if (!_auth.isUserManagementEnabled) {
      return widget.child;
    }

    if (!_auth.isAuthenticated) {
      return _buildLoginRegisterScreen();
    }

    if (!_auth.isAccountActive) {
      return _buildDisabledAccountScreen();
    }

    if (!_auth.isApproved) {
      return _buildPendingApprovalScreen();
    }

    if (_auth.needsInitialPinSetup) {
      return _buildPinPadScreen(isSetupMode: true);
    }

    if (_auth.isSessionLocked) {
      return _buildPinPadScreen(isSetupMode: false);
    }

    return widget.child;
  }

  Widget _buildLoginRegisterScreen() {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        title: const Row(
          children: [
            Icon(Icons.hive, color: Colors.amberAccent),
            SizedBox(width: 8),
            Text(
              'Kaptármonitor Belépés',
              style: TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Supabase szerver beállítása',
            icon: Icon(
              Icons.settings_ethernet,
              color: _auth.isSupabaseConfigured
                  ? Colors.tealAccent
                  : Colors.orangeAccent,
            ),
            onPressed: _showSupabaseQuickConfigDialog,
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: Colors.amberAccent.withAlpha(120),
                    width: 1.5,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.amber.withAlpha(35),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.shield_rounded,
                            color: Colors.amberAccent,
                            size: 34,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _isRegisterMode
                          ? 'Új felhasználó regisztrálása'
                          : 'Bejelentkezés felhasználónévvel',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 19,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _isRegisterMode
                          ? 'Nem kell e-mail cím! Az 1. regisztrált felhasználó automatikusan Főni (Admin) lesz; minden további regisztráció csak a Főni jóváhagyása után léphet be.'
                          : 'Belépés sima felhasználónévvel és jelszóval (Telefon BLE Tag: ${_auth.bleTagId}).',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 12.5,
                      ),
                    ),
                    if (!_auth.isSupabaseConfigured) ...[
                      const SizedBox(height: 14),
                      InkWell(
                        onTap: _showSupabaseQuickConfigDialog,
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.orange.withAlpha(35),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.orangeAccent),
                          ),
                          child: const Row(
                            children: [
                              Icon(
                                Icons.warning_amber_rounded,
                                color: Colors.orangeAccent,
                              ),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Nincs megadva a Supabase URL / Kulcs! Érintsd meg itt a beállításhoz.',
                                  style: TextStyle(
                                    color: Colors.orangeAccent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    TextField(
                      controller: _usernameCtrl,
                      keyboardType: TextInputType.text,
                      autocorrect: false,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        labelText: 'Felhasználónév (pl. foni, balazs)',
                        labelStyle: const TextStyle(color: Colors.white70),
                        prefixIcon: const Icon(
                          Icons.person_outline,
                          color: Colors.amberAccent,
                        ),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _passwordCtrl,
                      obscureText: _obscurePass,
                      style: const TextStyle(color: Colors.white),
                      onSubmitted: (_) => _submitAuthForm(),
                      decoration: InputDecoration(
                        labelText: 'Jelszó',
                        labelStyle: const TextStyle(color: Colors.white70),
                        prefixIcon: const Icon(
                          Icons.lock_outline,
                          color: Colors.amberAccent,
                        ),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscurePass
                                ? Icons.visibility_off
                                : Icons.visibility,
                            color: Colors.white54,
                          ),
                          onPressed: () =>
                              setState(() => _obscurePass = !_obscurePass),
                        ),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                    if (_auth.lastError != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.red.withAlpha(35),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.redAccent),
                        ),
                        child: Text(
                          _auth.lastError!,
                          style: const TextStyle(
                            color: Colors.redAccent,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    SizedBox(
                      height: 56,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.amber,
                          foregroundColor: Colors.black,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        onPressed: _auth.isBusy ? null : _submitAuthForm,
                        icon: _auth.isBusy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.black,
                                ),
                              )
                            : Icon(
                                _isRegisterMode
                                    ? Icons.person_add
                                    : Icons.login_rounded,
                              ),
                        label: Text(
                          _isRegisterMode ? 'REGISZTRÁCIÓ' : 'BELÉPÉS',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextButton(
                      onPressed: () => setState(() {
                        _isRegisterMode = !_isRegisterMode;
                      }),
                      child: Text(
                        _isRegisterMode
                            ? 'Már van fiókom → Belépés'
                            : 'Még nincs fiókom → Regisztráció',
                        style: const TextStyle(
                          color: Colors.tealAccent,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (kDebugMode) ...[
                      const Divider(color: Colors.white12, height: 18),
                      TextButton.icon(
                        onPressed: () => _auth.setUserManagementEnabled(false),
                        icon: const Icon(
                          Icons.lock_open_rounded,
                          color: Colors.white60,
                          size: 17,
                        ),
                        label: const Text(
                          'Felhasználókezelés kikapcsolása (belépés nélkül)',
                          style: TextStyle(color: Colors.white60, fontSize: 12.5),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPinPadScreen({required bool isSetupMode}) {
    final String title = isSetupMode
        ? (_confirmFirstPin.isEmpty
              ? 'Állíts be 4-jegyű Terepi PIN-t!'
              : 'Ismételd meg a 4-jegyű PIN-t!')
        : 'Üdv, ${_auth.displayName}! (${_auth.roleDisplayLabel})';
    final String subtitle = isSetupMode
        ? 'Ha méhészsapka fedi az arcod vagy propoliszos a kezed, ezzel a nagy gombos kóddal azonnal feloldhatod az appot.'
        : 'Azonosítsd magad arc-/ujjlenyomattal vagy a 4-jegyű PIN-kóddal:';

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.verified_user,
                        color: Colors.amberAccent,
                        size: 20,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'BLE ID: ${_auth.bleTagId}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ),
                  TextButton.icon(
                    onPressed: () => _auth.signOut(),
                    icon: const Icon(
                      Icons.logout,
                      color: Colors.redAccent,
                      size: 18,
                    ),
                    label: const Text(
                      'Kijelentkezés',
                      style: TextStyle(color: Colors.redAccent, fontSize: 12.5),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 12.5),
              ),
              const SizedBox(height: 14),

              // 4 PIN pötty visszajelzés
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(4, (i) {
                  final filled = i < _enteredPin.length;
                  return Container(
                    width: 22,
                    height: 22,
                    margin: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: filled ? Colors.amberAccent : Colors.transparent,
                      border: Border.all(
                        color: _pinError != null
                            ? Colors.redAccent
                            : Colors.amberAccent,
                        width: 2.2,
                      ),
                    ),
                  );
                }),
              ),
              if (_pinError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _pinError!,
                  style: const TextStyle(
                    color: Colors.redAccent,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ],
              const SizedBox(height: 12),

              // Terepi műszak (3 óra) kapcsoló közvetlenül a feloldó képernyőn!
              if (_auth.canDisarmHiveAlarms)
                InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => setState(
                    () => _activateShiftOnUnlock = !_activateShiftOnUnlock,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: _activateShiftOnUnlock
                          ? Colors.teal.withAlpha(45)
                          : const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _activateShiftOnUnlock
                            ? Colors.tealAccent
                            : Colors.white24,
                        width: 1.5,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.shield_moon_rounded,
                          color: _activateShiftOnUnlock
                              ? Colors.tealAccent
                              : Colors.white54,
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'Terepi műszak (3 óra): sapka/propolisz mód + folyamatos BLE riasztás-feloldó jel',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Switch(
                          value: _activateShiftOnUnlock,
                          activeThumbColor: Colors.tealAccent,
                          onChanged: (v) =>
                              setState(() => _activateShiftOnUnlock = v),
                        ),
                      ],
                    ),
                  ),
                ),

              const Spacer(),

              // Biometria gomb (ha elérhető)
              if (!isSetupMode &&
                  _auth.deviceSupportsBiometrics &&
                  _auth.biometricEnabled) ...[
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.cyanAccent,
                      side: const BorderSide(
                        color: Colors.cyanAccent,
                        width: 1.8,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    onPressed: () => _auth.authenticateWithBiometrics(
                      activateFieldShift: _activateShiftOnUnlock,
                    ),
                    icon: const Icon(Icons.fingerprint, size: 28),
                    label: const Text(
                      'Arc- / Ujjlenyomat-azonosítás',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Boxkesztyű-barát 3x4 számbillentyűzet
              for (final row in const [
                ['1', '2', '3'],
                ['4', '5', '6'],
                ['7', '8', '9'],
                ['CLR', '0', 'DEL'],
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      for (int i = 0; i < row.length; i++) ...[
                        if (i > 0) const SizedBox(width: 12),
                        Expanded(
                          child: SizedBox(
                            height: 60,
                            child: _buildGloveKeyButton(
                              row[i],
                              isSetupMode: isSetupMode,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGloveKeyButton(String keyLabel, {required bool isSetupMode}) {
    final bool isAction = keyLabel == 'CLR' || keyLabel == 'DEL';
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: isAction
            ? const Color(0xFF334155)
            : const Color(0xFF1E293B),
        foregroundColor: Colors.white,
        side: BorderSide(
          color: isAction ? Colors.white24 : Colors.amberAccent.withAlpha(110),
          width: 1.5,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      onPressed: () {
        if (keyLabel == 'CLR') {
          setState(() {
            _enteredPin = '';
            _pinError = null;
          });
        } else if (keyLabel == 'DEL') {
          if (_enteredPin.isNotEmpty) {
            setState(() {
              _enteredPin = _enteredPin.substring(0, _enteredPin.length - 1);
              _pinError = null;
            });
          }
        } else {
          _onPinDigitTap(keyLabel, isSetupMode: isSetupMode);
        }
      },
      child: keyLabel == 'DEL'
          ? const Icon(Icons.backspace_outlined, color: Colors.amberAccent)
          : Text(
              keyLabel == 'CLR' ? 'Töröl' : keyLabel,
              style: TextStyle(
                fontSize: isAction ? 14 : 24,
                fontWeight: FontWeight.w900,
                color: isAction ? Colors.white70 : Colors.white,
              ),
            ),
    );
  }

  Widget _buildPendingApprovalScreen() {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Colors.amberAccent, width: 1.6),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.hourglass_top_rounded,
                    color: Colors.amberAccent,
                    size: 60,
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Főni jóváhagyására vár',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'A fiókod (@${_auth.username}) létrejött, de a kaptárak adataihoz és a BLE-kulcshoz csak azután férsz hozzá, ha a Főni (Admin) jóváhagyta a regisztrációdat.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 13.5),
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.teal,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () => _auth.fetchOwnProfileAndSyncDevice(),
                      icon: const Icon(Icons.refresh),
                      label: const Text(
                        'Jóváhagyás ellenőrzése most',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextButton.icon(
                    onPressed: () => _auth.signOut(),
                    icon: const Icon(Icons.logout, color: Colors.redAccent),
                    label: const Text(
                      'Kijelentkezés',
                      style: TextStyle(color: Colors.redAccent),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDisabledAccountScreen() {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.block, color: Colors.redAccent, size: 64),
              const SizedBox(height: 16),
              const Text(
                'Ez a felhasználói fiók fel van függesztve!',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.redAccent,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Kérd a Főnit (Adminisztrátort) a hozzáférés újraengedélyezésére.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, fontSize: 14),
              ),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.redAccent,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => _auth.signOut(),
                icon: const Icon(Icons.logout),
                label: const Text('Kijelentkezés'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
