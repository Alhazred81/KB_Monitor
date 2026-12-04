import 'package:flutter/material.dart';

import '../services/auth_service.dart';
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

  // Login / Regisztráció mezők
  bool _isRegisterMode = false;
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();
  final TextEditingController _nameCtrl = TextEditingController();
  bool _obscurePass = true;

  // Kesztyűbarát PIN beállító és feloldó mezők
  String _enteredPin = '';
  String _confirmFirstPin = '';
  String? _pinError;
  bool _activateShiftOnUnlock = true;
  bool _didAutoPromptBio = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _auth.addListener(_onAuthChanged);
    _auth.init().then((_) {
      if (mounted && _auth.isSessionLocked) {
        _triggerAutoBiometricOnce();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _auth.removeListener(_onAuthChanged);
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _auth.onAppLifecycleChanged(true);
      if (_auth.isSessionLocked && !_didAutoPromptBio) {
        _triggerAutoBiometricOnce();
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _didAutoPromptBio = false;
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

  void _onAuthChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _showSupabaseQuickConfigDialog() async {
    final repo = HiveRepository.instance;
    final urlCtrl = TextEditingController(text: repo.supabaseUrl);
    final keyCtrl = TextEditingController(text: repo.supabaseAnonKey);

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
  }

  Future<void> _submitAuthForm() async {
    final email = _emailCtrl.text.trim();
    final pass = _passwordCtrl.text;
    if (email.isEmpty || pass.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Add meg az e-mail címet és a jelszót!'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    if (_isRegisterMode) {
      final err = await _auth.signUpWithPassword(
        email: email,
        password: pass,
        displayName: _nameCtrl.text.trim(),
      );
      if (!mounted) return;
      if (err == 'CONFIRM_EMAIL_REQUIRED') {
        setState(() => _isRegisterMode = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Fiók létrehozva! Erősítsd meg az e-mail címed a kapott levélben, majd lépj be.',
            ),
            backgroundColor: Colors.teal,
            duration: Duration(seconds: 5),
          ),
        );
      } else if (err == null) {
        _passwordCtrl.clear();
      }
    } else {
      final ok = await _auth.signInWithPassword(email: email, password: pass);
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
        final ok = _auth.unlockWithPin(
          _enteredPin,
          activateFieldShift: _activateShiftOnUnlock,
        );
        if (!ok) {
          setState(() {
            _enteredPin = '';
            _pinError = 'Hibás PIN-kód!';
          });
        } else {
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

    if (!_auth.isAuthenticated) {
      return _buildLoginRegisterScreen();
    }

    if (!_auth.isAccountActive) {
      return _buildDisabledAccountScreen();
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
                          : 'Bejelentkezés (Supabase Auth)',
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
                          ? 'Az első regisztrált fiók automatikusan Főni (Admin) jogot kap; a további fiókokat a Főni hagyja jóvá.'
                          : 'Belépés után ez a telefon megkapja a saját BLE-kulcsát (Tag: ${_auth.bleTagId}).',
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
                    if (_isRegisterMode) ...[
                      TextField(
                        controller: _nameCtrl,
                        style: const TextStyle(color: Colors.white),
                        decoration: InputDecoration(
                          labelText: 'Megjelenő név (pl. Főni / Segítő neve)',
                          labelStyle: const TextStyle(color: Colors.white70),
                          prefixIcon: const Icon(
                            Icons.person,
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
                    ],
                    TextField(
                      controller: _emailCtrl,
                      keyboardType: TextInputType.emailAddress,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        labelText: 'E-mail cím',
                        labelStyle: const TextStyle(color: Colors.white70),
                        prefixIcon: const Icon(
                          Icons.email_outlined,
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
        : 'Azonosítsd magad arc-/ujjlenyomattal vagy a kesztyűbarát 4-jegyű PIN-kóddal:';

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
