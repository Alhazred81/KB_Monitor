// User management, access control, and BLE "Boss/Helper" key screen.
//
// Lets users manage their 3-hour field shift (disarming hive motion alarms
// via BLE), device label, biometric/PIN lock, and sign-out. When signed in as
// an admin, also displays pending registration approvals and role/device
// switches for all managed profiles.
import 'package:flutter/material.dart';

import '../services/auth_service.dart';

/// Screen for managing authentication settings, BLE field keys, and admin user approvals.
class UserManagementScreen extends StatefulWidget {
  const UserManagementScreen({super.key});

  @override
  State<UserManagementScreen> createState() => _UserManagementScreenState();
}

/// Manages local device-name editing and listens to [AuthService] updates.
class _UserManagementScreenState extends State<UserManagementScreen> {
  final AuthService _auth = AuthService.instance;
  late TextEditingController _deviceNameCtrl;

  /// Initializes the device label controller and refreshes profile/device state from Supabase.
  @override
  void initState() {
    super.initState();
    _deviceNameCtrl = TextEditingController(text: _auth.deviceLabel);
    _auth.addListener(_onChanged);
    _auth.fetchOwnProfileAndSyncDevice();
  }

  /// Unsubscribes from [AuthService] and disposes the device name controller.
  @override
  void dispose() {
    _auth.removeListener(_onChanged);
    _deviceNameCtrl.dispose();
    super.dispose();
  }

  /// Rebuilds the UI whenever [AuthService] notifies listeners of profile or BLE changes.
  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// Returns the accent color associated with a user role (`admin`, `helper`, or `viewer`).
  Color _roleColor(String role) {
    switch (role) {
      case 'admin':
        return Colors.amberAccent;
      case 'helper':
        return Colors.tealAccent;
      default:
        return Colors.lightBlueAccent;
    }
  }

  /// Returns the display icon associated with a user role.
  IconData _roleIcon(String role) {
    switch (role) {
      case 'admin':
        return Icons.workspace_premium;
      case 'helper':
        return Icons.engineering;
      default:
        return Icons.visibility_outlined;
    }
  }

  /// Shows a modal dialog to set a new 4-digit field PIN and persists it via [AuthService].
  Future<void> _changePinDialog() async {
    final ctrl = TextEditingController();
    final newPin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text(
          'Új 4-jegyű Terepi PIN',
          style: TextStyle(color: Colors.white),
        ),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          maxLength: 4,
          obscureText: true,
          style: const TextStyle(
            color: Colors.amberAccent,
            fontSize: 22,
            letterSpacing: 8,
          ),
          decoration: const InputDecoration(
            hintText: '••••',
            hintStyle: TextStyle(color: Colors.white38),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Mégse'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
            ),
            onPressed: () {
              if (ctrl.text.trim().length == 4) {
                Navigator.pop(ctx, ctrl.text.trim());
              }
            },
            child: const Text('Mentés'),
          ),
        ],
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 350), ctrl.dispose);
    if (newPin != null && newPin.length == 4) {
      await _auth.setFieldPin(
        newPin,
        enableBiometrics: _auth.biometricEnabled,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Terepi PIN sikeresen frissítve!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    }
  }

  /// Builds the user profile card, BLE field shift controls, and admin management sections.
  @override
  Widget build(BuildContext context) {
    final rem = _auth.fieldShiftRemaining;
    final String remText =
        '${rem.inHours}ó ${(rem.inMinutes % 60).toString().padLeft(2, '0')}p';

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text(
          'Felhasználók & BLE „Főni” Kulcsok',
          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: 'Frissítés a Supabase-ből',
            icon: const Icon(Icons.refresh, color: Colors.amberAccent),
            onPressed: () => _auth.fetchOwnProfileAndSyncDevice(),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _auth.isUserManagementEnabled
                    ? Colors.tealAccent
                    : Colors.white24,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _auth.isUserManagementEnabled
                      ? Icons.security
                      : Icons.lock_open,
                  color: _auth.isUserManagementEnabled
                      ? Colors.tealAccent
                      : Colors.white54,
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Felhasználókezelés & Belépési védelem aktív',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 13.5,
                    ),
                  ),
                ),
                Switch(
                  value: _auth.isUserManagementEnabled,
                  activeThumbColor: Colors.tealAccent,
                  onChanged: (_auth.isUserManagementEnabled && !_auth.isAdmin)
                      ? null
                      : (val) => _auth.setUserManagementEnabled(val),
                ),
              ],
            ),
          ),
          if (_auth.migrationMissingWarning)
            Container(
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.orange.withAlpha(40),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.orangeAccent, width: 1.5),
              ),
              child: const Text(
                '⚠️ Futtasd le a supabase_auth_and_ble_keys_migration.sql fájlt a Supabase SQL Editorban, '
                'hogy a felhasználói szerepkörök és a telefonos BLE-kulcsok a szerver felé is szinkronizálódjanak!',
                style: TextStyle(
                  color: Colors.orangeAccent,
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),

          // 1. OWN PROFILE & FIELD SHIFT CARD
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: _roleColor(_auth.role).withAlpha(170),
                width: 1.6,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      _roleIcon(_auth.role),
                      color: _roleColor(_auth.role),
                      size: 28,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _auth.displayName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            '@${_auth.username} • ${_auth.roleDisplayLabel}',
                            style: TextStyle(
                              color: _roleColor(_auth.role),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const Divider(color: Colors.white24, height: 22),

                // Field shift toggle (3-hour glove/hat mode + background BLE advertising).
                if (_auth.canDisarmHiveAlarms) ...[
                  Row(
                    children: [
                      Icon(
                        _auth.isFieldShiftActive
                            ? Icons.shield_rounded
                            : Icons.shield_outlined,
                        color: _auth.isFieldShiftActive
                            ? Colors.tealAccent
                            : Colors.white54,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _auth.isFieldShiftActive
                              ? 'Terepi műszak AKTÍV (még $remText)'
                              : 'Terepi műszak (sapka/kesztyű mód: 3 óra)',
                          style: TextStyle(
                            color: _auth.isFieldShiftActive
                                ? Colors.tealAccent
                                : Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _auth.isFieldShiftActive
                              ? Colors.redAccent
                              : Colors.teal,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => _auth.isFieldShiftActive
                            ? _auth.stopFieldShift()
                            : _auth.startFieldShift(),
                        child: Text(
                          _auth.isFieldShiftActive ? 'Leállítás' : '3 óra indítás',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // BLE Tag identifier & advertising status box.
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: _auth.isBleAdvertising
                            ? Colors.greenAccent
                            : Colors.orangeAccent,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              _auth.isBleAdvertising
                                  ? Icons.bluetooth_audio
                                  : Icons.bluetooth_disabled,
                              color: _auth.isBleAdvertising
                                  ? Colors.greenAccent
                                  : Colors.orangeAccent,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _auth.isBleAdvertising
                                    ? 'BLE „Főni/Segítő” jel sugárzása AKTÍV'
                                    : (!_auth.bluetoothEnabledOnPhone
                                          ? 'Kapcsold be a Bluetooth-t a telefonon!'
                                          : 'BLE sugárzás szünetel'),
                                style: TextStyle(
                                  color: _auth.isBleAdvertising
                                      ? Colors.greenAccent
                                      : Colors.orangeAccent,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Switch(
                              value: _auth.deviceBleEnabled,
                              activeThumbColor: Colors.greenAccent,
                              onChanged: (v) =>
                                  _auth.updateThisDeviceSettings(bleEnabled: v),
                            ),
                          ],
                        ),
                        Text(
                          'Telefon BLE Tag: ${_auth.bleTagId} • Szerver -> Monitor szinkronnal védett gördülő HMAC-SHA256',
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 11.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _deviceNameCtrl,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                                decoration: const InputDecoration(
                                  labelText: 'Telefon elnevezése',
                                  labelStyle: TextStyle(
                                    color: Colors.white60,
                                    fontSize: 12,
                                  ),
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton(
                              onPressed: () async {
                                await _auth.updateThisDeviceSettings(
                                  newLabel: _deviceNameCtrl.text,
                                );
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('Telefonnév frissítve!'),
                                      backgroundColor: Colors.teal,
                                    ),
                                  );
                                }
                              },
                              child: const Text('Mentés'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.blueGrey.withAlpha(40),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      '👁️ Megfigyelő szerepkör: az adatokat megtekintheted, de a telefonod nem oldja fel a kaptárak mozgásriasztását.',
                      style: TextStyle(color: Colors.white70, fontSize: 12.5),
                    ),
                  ),
                ],

                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (_auth.deviceSupportsBiometrics)
                      FilterChip(
                        selected: _auth.biometricEnabled,
                        selectedColor: Colors.cyan.withAlpha(60),
                        checkmarkColor: Colors.cyanAccent,
                        label: const Text(
                          'Arc / Ujjlenyomat engedélyezve',
                          style: TextStyle(color: Colors.white, fontSize: 12),
                        ),
                        onSelected: (v) => _auth.setBiometricEnabled(v),
                      ),
                    ActionChip(
                      avatar: const Icon(
                        Icons.pin,
                        size: 16,
                        color: Colors.amberAccent,
                      ),
                      backgroundColor: const Color(0xFF0F172A),
                      label: const Text(
                        '4-jegyű PIN módosítása',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      onPressed: _changePinDialog,
                    ),
                    ActionChip(
                      avatar: const Icon(
                        Icons.lock,
                        size: 16,
                        color: Colors.orangeAccent,
                      ),
                      backgroundColor: const Color(0xFF0F172A),
                      label: const Text(
                        'Zárolás most',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      onPressed: () {
                        _auth.lockSessionNow();
                        Navigator.pop(context);
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(
                        Icons.logout,
                        size: 16,
                        color: Colors.redAccent,
                      ),
                      backgroundColor: const Color(0xFF0F172A),
                      label: const Text(
                        'Kijelentkezés',
                        style: TextStyle(color: Colors.redAccent, fontSize: 12),
                      ),
                      onPressed: () {
                        _auth.signOut();
                        Navigator.pop(context);
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),

          // 2. ADMIN SECTION: PENDING APPROVALS + ALL MANAGED USERS
          if (_auth.isAdmin) ...[
            if (_auth.allProfiles.any((u) => !u.isApproved && u.isActive)) ...[
              const SizedBox(height: 22),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.amber.withAlpha(28),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.amberAccent, width: 1.8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.notifications_active,
                          color: Colors.amberAccent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Jóváhagyásra váró regisztrációk (${_auth.pendingApprovalCount})',
                            style: const TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Amíg nem hagyod jóvá, sem a térképet, sem a kaptáradatokat nem látják!',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    const SizedBox(height: 12),
                    for (final pending in _auth.allProfiles.where(
                      (u) => !u.isApproved && u.isActive,
                    ))
                      _buildPendingApprovalAdminCard(pending),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 22),
            const Row(
              children: [
                Icon(Icons.manage_accounts, color: Colors.amberAccent),
                SizedBox(width: 8),
                Text(
                  'Jóváhagyott Felhasználók & Telefonok',
                  style: TextStyle(
                    color: Colors.amberAccent,
                    fontSize: 15.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Csak a jóváhagyott és aktív Főni / Segítő szerepkörű felhasználók telefonjait tölti le a Szerver és adja tovább a Monitoroknak!',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
            const SizedBox(height: 12),
            for (final user in _auth.allProfiles.where(
              (u) => u.isApproved || !u.isActive,
            ))
              _buildAdminUserCard(user),
          ],
        ],
      ),
    );
  }

  /// Builds an approval card for a newly registered user awaiting admin review.
  Widget _buildPendingApprovalAdminCard(ManagedUserProfile user) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.amberAccent.withAlpha(150)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            user.displayName,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 15,
            ),
          ),
          Text(
            '@${user.username}',
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.teal,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => _auth.adminUpdateUserRoleOrStatus(
                  targetUserId: user.id,
                  newRole: 'helper',
                  newIsApproved: true,
                  newIsActive: true,
                ),
                icon: const Icon(Icons.check_circle, size: 17),
                label: const Text('Jóváhagyás: Segítő (BLE+)'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.lightBlueAccent,
                  side: const BorderSide(color: Colors.lightBlueAccent),
                ),
                onPressed: () => _auth.adminUpdateUserRoleOrStatus(
                  targetUserId: user.id,
                  newRole: 'viewer',
                  newIsApproved: true,
                  newIsActive: true,
                ),
                icon: const Icon(Icons.visibility, size: 17),
                label: const Text('Jóváhagyás: Megfigyelő'),
              ),
              TextButton.icon(
                onPressed: () => _auth.adminUpdateUserRoleOrStatus(
                  targetUserId: user.id,
                  newIsApproved: false,
                  newIsActive: false,
                ),
                icon: const Icon(Icons.block, color: Colors.redAccent, size: 17),
                label: const Text(
                  'Elutasítás',
                  style: TextStyle(color: Colors.redAccent),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Builds a management card showing a user's role selector and linked BLE devices.
  Widget _buildAdminUserCard(ManagedUserProfile user) {
    final userDevices = _auth.allDevices
        .where((d) => d.userId == user.id)
        .toList();
    final bool isSelf = user.id == _auth.userId;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: user.isActive ? _roleColor(user.role).withAlpha(130) : Colors.redAccent,
          width: 1.3,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(_roleIcon(user.role), color: _roleColor(user.role), size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${user.displayName}${isSelf ? " (Te)" : ""}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                    Text(
                      '@${user.username}',
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (!isSelf)
                Switch(
                  value: user.isActive,
                  activeThumbColor: Colors.greenAccent,
                  onChanged: (val) => _auth.adminUpdateUserRoleOrStatus(
                    targetUserId: user.id,
                    newIsActive: val,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),

          // Role selection chips (admin / helper / viewer).
          Row(
            children: [
              _buildRoleChip(user, 'admin', '👑 Főni'),
              const SizedBox(width: 6),
              _buildRoleChip(user, 'helper', '🐝 Segítő'),
              const SizedBox(width: 6),
              _buildRoleChip(user, 'viewer', '👁️ Megfigyelő'),
            ],
          ),

          if (userDevices.isNotEmpty) ...[
            const Divider(color: Colors.white12, height: 18),
            for (final dev in userDevices)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Icon(
                      Icons.phone_android,
                      size: 16,
                      color: dev.isEnabled &&
                              user.isActive &&
                              user.role != 'viewer'
                          ? Colors.greenAccent
                          : Colors.white38,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${dev.deviceLabel} • Tag: ${dev.tagId}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    Switch(
                      value: dev.isEnabled,
                      activeThumbColor: Colors.tealAccent,
                      onChanged: (v) => _auth.adminToggleDeviceEnabled(
                        targetDeviceId: dev.deviceId,
                        enabled: v,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  /// Builds a selectable role chip that updates [user]'s role when tapped.
  Widget _buildRoleChip(
    ManagedUserProfile user,
    String targetRole,
    String label,
  ) {
    final bool selected = user.role == targetRole;
    final Color c = _roleColor(targetRole);
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: selected
            ? null
            : () => _auth.adminUpdateUserRoleOrStatus(
                  targetUserId: user.id,
                  newRole: targetRole,
                ),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? c.withAlpha(45) : const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? c : Colors.white24,
              width: selected ? 1.8 : 1.0,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? c : Colors.white70,
              fontSize: 11.5,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }
}
