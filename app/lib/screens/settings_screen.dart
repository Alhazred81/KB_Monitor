// System settings and firmware OTA management screen.
//
// Provides collapsible configuration sections for test mode simulations,
// push notification channels (ntfy), user access and BLE keys, connection
// diagnostics, boss presence mode, server/weather configuration, frame
// management, main screen display options, local HTTP OTA firmware serving,
// and Supabase synchronization settings.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/auth_service.dart';
import '../services/boss_presence_service.dart';
import '../services/hive_repository.dart';
import '../services/ntfy_service.dart';
import 'ble_pairing_screen.dart';
import 'server_config_screen.dart';
import 'user_management_screen.dart';

/// Stateful settings screen exposing system, connectivity, and OTA controls.
class SettingsScreen extends StatefulWidget {
  final HiveRepository repository;
  final String initialUrl;
  final String initialAnonKey;
  final bool initialAdvancedMode;
  final bool initialApEnabled;
  final String? initialServerFwPath;
  final String? initialMonitorFwPath;
  final ValueChanged<bool> onAdvancedModeChanged;
  final void Function(String url, String key, bool advMode) onConfigSaved;
  final Future<void> Function(
    bool apEnabled,
    String? serverFwPath,
    String? monitorFwPath,
  )
  onOtaSave;

  const SettingsScreen({
    super.key,
    required this.repository,
    required this.initialUrl,
    required this.initialAnonKey,
    required this.initialAdvancedMode,
    required this.initialApEnabled,
    required this.initialServerFwPath,
    required this.initialMonitorFwPath,
    required this.onAdvancedModeChanged,
    required this.onConfigSaved,
    required this.onOtaSave,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// Manages local UI expansion flags, test simulations, OTA HTTP server state,
/// and Supabase credential persistence for [SettingsScreen].
class _SettingsScreenState extends State<SettingsScreen> {
  late TextEditingController _urlController;
  late TextEditingController _keyController;
  late bool _isAdvancedMode;
  bool _isTesting = false;
  bool _isSendingNtfyTest = false;

  // All settings cards are collapsed by default to keep the screen compact.
  bool _isUserMgmtExpanded = false;
  bool _isConnDiagExpanded = false;
  bool _isBossPresenceExpanded = false;
  bool _isPushNtfyExpanded = false;
  bool _isServerConfigExpanded = false;
  bool _isFrameMgmtExpanded = false;
  bool _isMainScreenExpanded = false;
  bool _isOtaExpanded = false;
  bool _isSupabaseConfigExpanded = false;
  bool? _isTestModeExpanded;
  bool? _isSendingP5Test;
  bool? _isRunningTestSync;
  String? _selectedTestHiveId;
  GlobalKey? _supabaseConfigKeyField;

  bool get _testModeExpanded => _isTestModeExpanded ?? false;
  bool get _sendingP5Test => _isSendingP5Test ?? false;
  bool get _runningTestSync => _isRunningTestSync ?? false;
  GlobalKey get _supabaseConfigKey => _supabaseConfigKeyField ??= GlobalKey();

  /// Expands the Supabase configuration card and scrolls it into view.
  void _jumpToSupabaseConfig() {
    setState(() {
      _isSupabaseConfigExpanded = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _supabaseConfigKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
          alignment: 0.1,
        );
      }
    });
  }

  // Local OTA firmware update server state.
  late bool _apEnabled;
  String? _serverFwPath;
  String? _monitorFwPath;
  HttpServer? _localOtaServer;
  String? _otaServerToken;

  /// Initializes text controllers, persisted flags, and the push notification service.
  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: widget.initialUrl);
    _keyController = TextEditingController(text: widget.initialAnonKey);
    _isAdvancedMode = widget.initialAdvancedMode;
    _apEnabled = widget.initialApEnabled;
    _serverFwPath = widget.initialServerFwPath;
    _monitorFwPath = widget.initialMonitorFwPath;
    NtfyService.instance.init();
  }

  /// Disposes input controllers and closes any running local OTA HTTP server.
  @override
  void dispose() {
    _urlController.dispose();
    _keyController.dispose();
    _localOtaServer?.close(force: true);
    super.dispose();
  }

  /// Sends a priority-4 test notification to the first enabled ntfy site channel.
  Future<void> _sendNtfyTestMessage() async {
    if (_isSendingNtfyTest) return;
    setState(() => _isSendingNtfyTest = true);

    final ntfy = NtfyService.instance;
    if (ntfy.channels.isEmpty) {
      await ntfy.init();
    }

    final NtfySiteChannel? activeChannel = ntfy.channels
        .cast<NtfySiteChannel?>()
        .firstWhere((c) => c != null && c.enabled, orElse: () => null);

    final now = DateTime.now();
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

    final bool ok = await ntfy.publishNotification(
      title: 'Teszt riasztas',
      message: 'Beállítások tesztüzenet ($timeStr)',
      priority: 4,
      tags: 'bell,test_tube',
      targetChannel: activeChannel,
    );

    if (!mounted) return;
    setState(() => _isSendingNtfyTest = false);

    final String targetLabel = activeChannel != null
        ? '${activeChannel.siteName} (${activeChannel.topic})'
        : 'nincs engedélyezett csatorna';

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Tesztüzenet elküldve: $targetLabel'
              : 'Nem sikerült elküldeni a tesztüzenetet ($targetLabel). Ellenőrizd a csatorna beállításokat.',
        ),
        backgroundColor: ok ? Colors.teal.shade700 : Colors.red.shade800,
      ),
    );
  }

  /// Sends a priority-5 simulated theft emergency test message via ntfy.
  Future<void> _sendNtfyP5TheftTestMessage() async {
    if (_sendingP5Test) return;
    setState(() => _isSendingP5Test = true);

    final ntfy = NtfyService.instance;
    if (ntfy.channels.isEmpty) {
      await ntfy.init();
    }
    final NtfySiteChannel? activeChannel = ntfy.channels
        .cast<NtfySiteChannel?>()
        .firstWhere((c) => c != null && c.enabled, orElse: () => null);

    final hives = widget.repository.hives;
    final targetHive = hives.isNotEmpty
        ? hives.firstWhere(
            (h) => h.id == _selectedTestHiveId,
            orElse: () => hives.first,
          )
        : null;
    final String macLabel = targetHive?.id ?? 'AA:BB:CC:DD:EE:01';

    final now = DateTime.now();
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

    final bool ok = await ntfy.publishNotification(
      title: 'TESZT KAPTAR RIASZTAS!',
      message:
          'TESZT lopasriasztas ($macLabel): szimulalt kaptarmozgas ($timeStr)',
      priority: 5,
      tags: 'rotating_light,warning,test_tube',
      targetChannel: activeChannel,
    );

    if (!mounted) return;
    setState(() => _isSendingP5Test = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'P5 vészteszt elküldve ($macLabel).'
              : 'Nem sikerült elküldeni a P5 vésztesztet.',
        ),
        backgroundColor: ok ? Colors.red.shade700 : Colors.red.shade900,
      ),
    );
  }

  /// Triggers a local flashing-red theft alarm on the selected test hive.
  void _simulateLocalTheftAlarm() {
    final hives = widget.repository.hives;
    if (hives.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nincs kaptár a teszteléshez.')),
      );
      return;
    }
    final hive = hives.firstWhere(
      (h) => h.id == _selectedTestHiveId,
      orElse: () => hives.first,
    );
    hive.status = 'flashing_red';
    widget.repository.updateHive(
      hive,
      historyEventType: 'lopas_riasztas_teszt',
      historyDescription:
          'TESZT lopásriasztás: a kaptár pirosan villog a térképen.',
      skipRelapseCheck: true,
    );
    widget.repository.triggerEmergencyAlert(
      id: 'TEST_THEFT_${DateTime.now().millisecondsSinceEpoch}',
      category: 'ntfy_critical',
      hiveId: hive.id,
      title: 'TESZT: Lopásriasztás (P5)',
      message:
          'Érintett kaptár: ${hive.name} (${hive.id})\n\n'
          'A térképen a kaptár most pirosan villog. '
          'A teszt végén a "Tesztriasztás visszaállítása" gombbal állíthatod vissza.',
      isTest: true,
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Teszt riasztás elindítva: ${hive.name} pirosan villog a térképen.',
        ),
        backgroundColor: Colors.red.shade800,
      ),
    );
  }

  /// Simulates a BLE `0xBEE7` movement signal from a hive that is NOT marked for
  /// pastoral migration while at least one other hive IS marked for migration.
  void _simulateWrongMigrationMoveAlarm() {
    final hives = widget.repository.hives;
    if (hives.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nincs kaptár a teszteléshez.')),
      );
      return;
    }
    if (!widget.repository.hasAnyHiveSelectedForMigration) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Előbb jelölj ki legalább 1 termelő kaptárt vándorlásra, majd válassz egy NEM kijelölt kaptárt!',
          ),
          backgroundColor: Colors.orange.shade800,
        ),
      );
      return;
    }
    var target = hives.firstWhere(
      (h) => h.id == _selectedTestHiveId,
      orElse: () => hives.first,
    );
    if (target.isSelectedForMigration) {
      final nonSelected = hives
          .where((h) => !h.isSelectedForMigration)
          .toList();
      if (nonSelected.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Minden kaptár ki van jelölve vándorlásra — nincs helyben maradó kaptár a teszthez!',
            ),
            backgroundColor: Colors.orange.shade800,
          ),
        );
        return;
      }
      target = nonSelected.first;
    }

    final bool triggered = widget.repository.handleDetectedHiveMovement(
      hiveMacOrId: target.id,
      tiltDeg: 22.5,
      source: 'BLE monitor (TESZT)',
      isTest: true,
    );
    if (triggered && mounted) {
      Navigator.of(context).pop();
    }
  }

  /// Simulates theft/tamper alarms across syrup pumps, waterer, and weather station.
  void _simulateDeviceTheftAlarms() {
    for (final p in widget.repository.allSyrupPumps) {
      p.isTheftAlarm = true;
      p.status = 'blinking_red';
    }
    widget.repository.waterer.isTheftAlarm = true;
    widget.repository.waterer.status = 'blinking_red';
    widget.repository.weatherStation.isTheftAlarm = true;
    widget.repository.weatherStation.status = 'flashing_red';
    widget.repository.triggerEmergencyAlert(
      id: 'TEST_DEVICE_THEFT_${DateTime.now().millisecondsSinceEpoch}',
      category: 'ntfy_critical',
      title: 'TESZT: Eszköz lopás-/rongálásriasztás (P5)',
      message:
          'Szirupadagoló, itató és időjárás-állomás pirosan villog a térképen. '
          'A teszt végén a "Tesztriasztás törlése / visszaállítás" gombbal állíthatod vissza.',
      isTest: true,
    );
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'Teszt riasztás elindítva: adagoló, itató és időjárás-állomás pirosan villog.',
        ),
        backgroundColor: Colors.red.shade800,
      ),
    );
  }

  /// Resets simulated theft alarms on hives and peripheral devices and clears alerts.
  void _clearTestAlarms() {
    int resetCount = 0;
    for (final h in widget.repository.hives) {
      if (!h.isQuarantined && h.status == 'flashing_red') {
        h.status = 'green';
        widget.repository.updateHive(
          h,
          historyEventType: 'lopas_riasztas_visszaallitva',
          historyDescription: 'Teszt / lopásriasztás visszaállítva (Zöld).',
          skipRelapseCheck: true,
        );
        resetCount++;
      }
    }
    int deviceResetCount = 0;
    for (final p in widget.repository.allSyrupPumps) {
      if (p.isTheftAlarm || p.status == 'blinking_red') {
        p.isTheftAlarm = false;
        if (!p.isPumpInterlocked) p.status = 'green';
        deviceResetCount++;
      }
    }
    if (widget.repository.waterer.isTheftAlarm) {
      widget.repository.waterer.isTheftAlarm = false;
      if (!widget.repository.waterer.isInterlocked) {
        widget.repository.waterer.status = 'green';
      }
      deviceResetCount++;
    }
    if (widget.repository.weatherStation.isTheftAlarm ||
        widget.repository.weatherStation.status == 'flashing_red') {
      widget.repository.weatherStation.isTheftAlarm = false;
      widget.repository.weatherStation.status = 'green';
      deviceResetCount++;
    }
    final alerts = List.of(widget.repository.pendingAppAlerts);
    for (final a in alerts) {
      widget.repository.acknowledgeAlert(a.id);
    }
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Riasztások törölve ($resetCount kaptár, $deviceResetCount eszköz visszaállítva).',
        ),
        backgroundColor: Colors.teal.shade700,
      ),
    );
  }

  /// Runs a manual Supabase synchronization test and reports queue status.
  Future<void> _runTestSync() async {
    if (_runningTestSync) return;
    setState(() => _isRunningTestSync = true);
    await widget.repository.syncWithSupabase();
    if (!mounted) return;
    setState(() => _isRunningTestSync = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Szinkron kész: ${widget.repository.syncStatusText} '
          '(függő: ${widget.repository.offlineQueueLength})',
        ),
        backgroundColor: Colors.blueGrey.shade800,
      ),
    );
  }

  /// Builds a clickable header row for collapsible settings sections.
  Widget _buildCollapsibleHeader({
    required String title,
    String? subtitle,
    required IconData icon,
    required Color accentColor,
    required bool isExpanded,
    required VoidCallback onToggle,
    Widget? trailing,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onToggle,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Icon(icon, color: accentColor, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: accentColor,
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                  if (subtitle != null && subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 6), trailing],
            Icon(
              isExpanded
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
              color: accentColor,
              size: 24,
            ),
          ],
        ),
      ),
    );
  }

  /// Performs constant-time string comparison to prevent timing side-channels on tokens.
  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    int diff = 0;
    for (int i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Generates a 128-bit cryptographically random hex token for OTA URL authorization.
  String _generateOtaToken() {
    final rnd = math.Random.secure();
    return List.generate(
      16,
      (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  /// Starts or stops the local HTTP server on port 8080 that serves `.bin` firmware files.
  Future<void> _manageLocalOtaServer(bool enable) async {
    await _localOtaServer?.close(force: true);
    _localOtaServer = null;
    _otaServerToken = null;

    if (!enable) return;

    final String token = _generateOtaToken();
    _otaServerToken = token;

    try {
      _localOtaServer = await HttpServer.bind(InternetAddress.anyIPv4, 8080);
      if (kDebugMode) {
        debugPrint(
          'Helyi OTA HTTP szerver elindítva: http://<IP>:8080/ota/$token/{server,monitor}.bin',
        );
      }
      _localOtaServer!.listen((HttpRequest request) async {
        try {
          final List<String> segments = request.uri.pathSegments;
          final String? expectedToken = _otaServerToken;

          // Strict path and token check: allow only GET /ota/<token>/{server,monitor}.bin.
          if (request.method != 'GET' ||
              expectedToken == null ||
              segments.length != 3 ||
              segments[0] != 'ota' ||
              !_constantTimeEquals(segments[1], expectedToken)) {
            request.response.statusCode = HttpStatus.forbidden;
            request.response.write('Tiltott hozzaferes.');
            await request.response.close();
            return;
          }

          final String fileName = segments[2];
          String? targetFile;
          if (fileName == 'server.bin') {
            targetFile = _serverFwPath;
          } else if (fileName == 'monitor.bin') {
            targetFile = _monitorFwPath;
          } else {
            request.response.statusCode = HttpStatus.notFound;
            request.response.write('Ismeretlen firmware celpont.');
            await request.response.close();
            return;
          }

          if (targetFile == null ||
              !targetFile.toLowerCase().endsWith('.bin')) {
            request.response.statusCode = HttpStatus.notFound;
            request.response.write('Csak .bin firmware fajl szolgalhato ki.');
            await request.response.close();
            return;
          }

          final file = File(targetFile);
          final stat = await file.stat();
          if (stat.type == FileSystemEntityType.file) {
            request.response.headers.contentType = ContentType.binary;
            request.response.contentLength = stat.size;
            await request.response.addStream(file.openRead());
            await request.response.close();
          } else {
            request.response.statusCode = HttpStatus.notFound;
            request.response.write('Firmware binaris nem talalhato.');
            await request.response.close();
          }
        } catch (e) {
          debugPrint('OTA HTTP kereles hiba: $e');
          try {
            request.response.statusCode = HttpStatus.internalServerError;
            await request.response.close();
          } catch (_) {}
        }
      });
    } catch (e) {
      debugPrint('OTA HTTP szerver hiba: $e');
    }
  }

  /// Prompts the user to enter or confirm a `.bin` firmware path for server or monitor OTA.
  Future<void> _selectFirmwareFile({required bool isServer}) async {
    final TextEditingController pathCtrl = TextEditingController(
      text: isServer
          ? (_serverFwPath ?? '/storage/emulated/0/Download/server_fw.bin')
          : (_monitorFwPath ?? '/storage/emulated/0/Download/monitor_fw.bin'),
    );

    final String? chosenPath = await showDialog<String>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF141428),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          title: Text(
            isServer
                ? 'Szerver Firmware (.bin) kiválasztása'
                : 'Kaptármonitor Firmware (.bin) kiválasztása',
            style: const TextStyle(color: Colors.amberAccent, fontSize: 16),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Add meg vagy válaszd ki a telefonon lévő .bin fájl elérési útját:',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pathCtrl,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontFamily: 'monospace',
                ),
                decoration: InputDecoration(
                  labelText: 'Fájl elérési útja',
                  labelStyle: const TextStyle(color: Colors.tealAccent),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Mégse', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.amber,
                foregroundColor: Colors.black,
              ),
              onPressed: () => Navigator.pop(ctx, pathCtrl.text.trim()),
              child: const Text('Kiválasztás'),
            ),
          ],
        );
      },
    );

    if (chosenPath != null && chosenPath.isNotEmpty) {
      setState(() {
        if (isServer) {
          _serverFwPath = chosenPath;
        } else {
          _monitorFwPath = chosenPath;
        }
      });
    }
    Future<void>.delayed(
      const Duration(milliseconds: 300),
      pathCtrl.dispose,
    );
  }

  /// Builds a firmware file selection card showing the chosen filename and browse/clear actions.
  Widget _buildFileSelectorBar({
    required String title,
    required String subtitle,
    required IconData icon,
    required String? selectedPath,
    required VoidCallback onBrowse,
    required VoidCallback onClear,
  }) {
    final String fileName = (selectedPath != null && selectedPath.isNotEmpty)
        ? selectedPath.split('/').last
        : 'Nincs fájl kiválasztva';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: Colors.amberAccent, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: Colors.amberAccent,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: const TextStyle(color: Colors.white60, fontSize: 11),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  fileName,
                  style: TextStyle(
                    color: selectedPath != null
                        ? Colors.tealAccent
                        : Colors.white54,
                    fontSize: 12,
                    fontFamily: 'monospace',
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (selectedPath != null)
                IconButton(
                  icon: const Icon(Icons.clear, color: Colors.red, size: 16),
                  onPressed: onClear,
                ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                ),
                onPressed: onBrowse,
                child: const Text('Tallózás', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Builds the scrollable list of collapsible settings cards and connection status badge.
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.repository,
      builder: (context, _) {
        final bool hasIssue = widget.repository.hasConnectionIssue;
        final bool isOnline = !hasIssue;
        final int pendingOffline = widget.repository.offlineQueueLength;

        return Scaffold(
          backgroundColor: const Color(0xFF0F172A),
          appBar: AppBar(
            backgroundColor: const Color(0xFF141428),
            foregroundColor: Colors.amberAccent,
            title: const Row(
              children: [
                Icon(Icons.settings, color: Colors.amberAccent, size: 22),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Rendszer Beállítások & Firmware (OTA)',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            actions: [
              Container(
                margin: const EdgeInsets.only(right: 14),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: isOnline
                      ? Colors.green.withAlpha(50)
                      : Colors.red.withAlpha(50),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isOnline ? Colors.greenAccent : Colors.redAccent,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isOnline ? Icons.cloud_done : Icons.cloud_off,
                      color: isOnline ? Colors.greenAccent : Colors.redAccent,
                      size: 15,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      isOnline ? 'Online' : 'Hiba / Offline ($pendingOffline)',
                      style: TextStyle(
                        color: isOnline ? Colors.greenAccent : Colors.redAccent,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // --- TEST MODE (ALARMS, NTFY COMMUNICATION, SYNC) ---
                ListenableBuilder(
                  listenable: widget.repository,
                  builder: (context, _) {
                    final hives = widget.repository.hives;
                    final String? effectiveHiveId = hives.any(
                      (h) => h.id == _selectedTestHiveId,
                    )
                        ? _selectedTestHiveId
                        : (hives.isNotEmpty ? hives.first.id : null);
                    return Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141428),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _testModeExpanded
                              ? Colors.redAccent
                              : Colors.redAccent.withAlpha(110),
                          width: _testModeExpanded ? 1.8 : 1.2,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildCollapsibleHeader(
                            title: 'Tesztüzem',
                            subtitle:
                                'Riasztások, P5 lopásvédelem, ntfy & szinkron tesztelése',
                            icon: Icons.science_outlined,
                            accentColor: Colors.redAccent,
                            isExpanded: _testModeExpanded,
                            onToggle: () => setState(
                              () => _isTestModeExpanded = !_testModeExpanded,
                            ),
                          ),
                          if (_testModeExpanded) ...[
                            const SizedBox(height: 10),
                            Text(
                              'Szinkron: ${widget.repository.syncStatusText} • '
                              'Függő elemek: ${widget.repository.offlineQueueLength}',
                              style: const TextStyle(
                                color: Colors.white60,
                                fontSize: 12,
                              ),
                            ),
                            if (hives.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              DropdownButtonFormField<String>(
                                value: effectiveHiveId,
                                dropdownColor: const Color(0xFF1E293B),
                                style: const TextStyle(color: Colors.white),
                                decoration: InputDecoration(
                                  labelText: 'Tesztelt kaptár',
                                  labelStyle: const TextStyle(
                                    color: Colors.white70,
                                  ),
                                  filled: true,
                                  fillColor: const Color(0xFF0F172A),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                    borderSide: const BorderSide(
                                      color: Colors.white24,
                                    ),
                                  ),
                                ),
                                items: hives
                                    .map(
                                      (h) => DropdownMenuItem<String>(
                                        value: h.id,
                                        child: Text(
                                          '${h.name} (${h.id})',
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (v) => setState(
                                  () => _selectedTestHiveId = v,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.redAccent,
                                foregroundColor: Colors.white,
                                minimumSize: const Size(double.infinity, 46),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _simulateLocalTheftAlarm,
                              icon: const Icon(
                                Icons.warning_amber_rounded,
                                size: 20,
                              ),
                              label: const Text(
                                'Lopásriasztás szimulálása (P5 + villogás)',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.lightBlueAccent,
                                side: const BorderSide(
                                  color: Colors.lightBlueAccent,
                                ),
                                minimumSize: const Size(double.infinity, 44),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _simulateWrongMigrationMoveAlarm,
                              icon: const Icon(
                                Icons.local_shipping_outlined,
                                size: 19,
                              ),
                              label: const Text(
                                'Vándorlási téves mozdítás teszt (BLE sziréna)',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.redAccent,
                                side: const BorderSide(color: Colors.redAccent),
                                minimumSize: const Size(double.infinity, 44),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _simulateDeviceTheftAlarms,
                              icon: const Icon(Icons.sensors_off, size: 19),
                              label: const Text(
                                'Eszközök teszt: adagoló, itató, időjárás',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.greenAccent,
                                side: const BorderSide(
                                  color: Colors.greenAccent,
                                ),
                                minimumSize: const Size(double.infinity, 44),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _clearTestAlarms,
                              icon: const Icon(
                                Icons.check_circle_outline,
                                size: 19,
                              ),
                              label: const Text(
                                'Tesztriasztás törlése / visszaállítás',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            const SizedBox(height: 12),
                            const Divider(color: Colors.white12, height: 1),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.tealAccent,
                                side: const BorderSide(
                                  color: Colors.tealAccent,
                                ),
                                minimumSize: const Size(double.infinity, 44),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _isSendingNtfyTest
                                  ? null
                                  : _sendNtfyTestMessage,
                              icon: const Icon(Icons.notifications, size: 18),
                              label: const Text(
                                'Kommunikáció teszt: ntfy P4',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.orangeAccent,
                                side: const BorderSide(
                                  color: Colors.orangeAccent,
                                ),
                                minimumSize: const Size(double.infinity, 44),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _sendingP5Test
                                  ? null
                                  : _sendNtfyP5TheftTestMessage,
                              icon: const Icon(Icons.crisis_alert, size: 18),
                              label: Text(
                                _sendingP5Test
                                    ? 'P5 vészteszt küldése...'
                                    : 'Kommunikáció teszt: ntfy P5 lopás',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.lightBlueAccent,
                                side: const BorderSide(
                                  color: Colors.lightBlueAccent,
                                ),
                                minimumSize: const Size(double.infinity, 44),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed:
                                  _runningTestSync ? null : _runTestSync,
                              icon: const Icon(Icons.sync, size: 18),
                              label: Text(
                                _runningTestSync
                                    ? 'Szinkronizálás...'
                                    : 'Supabase szinkron teszt',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),

                // --- PUSH NOTIFICATIONS (NTFY SITE CHANNELS POPUP + TEST) ---
                ListenableBuilder(
                  listenable: NtfyService.instance,
                  builder: (context, _) {
                    final ntfy = NtfyService.instance;
                    final activeCount = ntfy.channels
                        .where((c) => c.enabled)
                        .length;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141428),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _isPushNtfyExpanded
                              ? Colors.amberAccent
                              : Colors.amberAccent.withAlpha(110),
                          width: _isPushNtfyExpanded ? 1.8 : 1.2,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildCollapsibleHeader(
                            title: 'Push üzenetek (ntfy)',
                            subtitle:
                                '$activeCount aktív telephely csatorna • Magas prioritás (4–5)',
                            icon: Icons.notifications_active,
                            accentColor: Colors.amberAccent,
                            isExpanded: _isPushNtfyExpanded,
                            onToggle: () => setState(
                              () => _isPushNtfyExpanded = !_isPushNtfyExpanded,
                            ),
                          ),
                          if (_isPushNtfyExpanded) ...[
                            const SizedBox(height: 10),
                            const Text(
                              'Telephely–csatorna párosítások betöltése és kezelése a Supabase-ből. Csak a magas/kritikus prioritású üzenetek riasztanak azonnal (némításon is), a többi a naptárban marad.',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                height: 1.35,
                              ),
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.amber,
                                  foregroundColor: Colors.black,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: () => showNtfyChannelsPopup(context),
                                icon: const Icon(Icons.open_in_new, size: 19),
                                label: const Text(
                                  'Push üzenetek ablak megnyitása',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.tealAccent,
                                  side: const BorderSide(
                                    color: Colors.tealAccent,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: _isSendingNtfyTest
                                    ? null
                                    : _sendNtfyTestMessage,
                                icon: _isSendingNtfyTest
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.tealAccent,
                                        ),
                                      )
                                    : const Icon(Icons.send_rounded, size: 18),
                                label: Text(
                                  _isSendingNtfyTest
                                      ? 'Tesztüzenet küldése...'
                                      : 'Tesztüzenet küldése a csatornába',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),

                // --- USERS, BIOMETRICS, FIELD SHIFT & MONITOR BLE KEYS ---
                ListenableBuilder(
                  listenable: AuthService.instance,
                  builder: (context, _) {
                    final auth = AuthService.instance;
                    final bool enabled = auth.isUserManagementEnabled;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: !enabled
                              ? Colors.white24
                              : (auth.isBleAdvertising
                                    ? Colors.tealAccent
                                    : Colors.amberAccent),
                          width: _isUserMgmtExpanded ? 1.8 : 1.3,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildCollapsibleHeader(
                            title: 'Felhasználókezelés & Belépési védelem',
                            subtitle: enabled
                                ? '${auth.displayName} • ${auth.roleDisplayLabel}'
                                : 'Kikapcsolva – belépés és PIN nélkül',
                            icon: enabled
                                ? (auth.isAdmin
                                      ? Icons.manage_accounts
                                      : Icons.verified_user)
                                : Icons.no_accounts_outlined,
                            accentColor: enabled
                                ? Colors.amberAccent
                                : Colors.white60,
                            isExpanded: _isUserMgmtExpanded,
                            onToggle: () => setState(
                              () => _isUserMgmtExpanded = !_isUserMgmtExpanded,
                            ),
                            trailing: Switch(
                              value: enabled,
                              activeThumbColor: Colors.amberAccent,
                              onChanged: (enabled && !auth.isAdmin)
                                  ? null
                                  : (val) =>
                                        auth.setUserManagementEnabled(val),
                            ),
                          ),
                          if (_isUserMgmtExpanded && enabled) ...[
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    auth.isBleAdvertising
                                        ? 'BLE azonosító aktív (${auth.bleTagId})${auth.isFieldShiftActive ? " • Terepi műszak" : ""}'
                                        : 'BLE Tag: ${auth.bleTagId}',
                                    style: TextStyle(
                                      color: auth.isBleAdvertising
                                          ? Colors.greenAccent
                                          : Colors.white70,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.amber,
                                    foregroundColor: Colors.black,
                                  ),
                                  onPressed: () {
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) =>
                                            const UserManagementScreen(),
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.people_alt, size: 17),
                                  label: Text(
                                    auth.isAdmin ? 'Kezelés' : 'Profil & PIN',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),

                // --- CONNECTION DIAGNOSTICS & OFFLINE QUEUE STATUS CARD ---
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: hasIssue
                        ? const Color(0xFF2A0A10)
                        : const Color(0xFF0E2923),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: hasIssue ? Colors.redAccent : Colors.greenAccent,
                      width: _isConnDiagExpanded ? 2.0 : 1.3,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildCollapsibleHeader(
                        title: hasIssue
                            ? widget.repository.connectionErrorTitle
                            : 'Szerverkapcsolat aktív és szinkronizált',
                        subtitle: pendingOffline > 0
                            ? '$pendingOffline helyi változás vár szinkronra'
                            : 'Supabase állapot és diagnosztika',
                        icon: hasIssue
                            ? Icons.error_outline_rounded
                            : Icons.check_circle_rounded,
                        accentColor: hasIssue
                            ? Colors.redAccent
                            : Colors.greenAccent,
                        isExpanded: _isConnDiagExpanded,
                        onToggle: () => setState(
                          () => _isConnDiagExpanded = !_isConnDiagExpanded,
                        ),
                      ),
                      if (_isConnDiagExpanded) ...[
                        const SizedBox(height: 10),
                        Text(
                          hasIssue ? widget.repository.connectionErrorDetails : 'A telefon rendben eléri a Supabase szervert. Minden kaptárkonfiguráció, kezelés és naplóbejegyzés naprakész.',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            height: 1.4,
                          ),
                        ),
                        if (pendingOffline > 0) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black26,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: Colors.amberAccent.withAlpha(130),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.inventory_2_outlined,
                                  color: Colors.amberAccent,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Helyileg eltárolt változások: $pendingOffline db vár automatikus szinkronizálásra.',
                                    style: const TextStyle(
                                      color: Colors.amberAccent,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (hasIssue || pendingOffline > 0) ...[
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.amber,
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 10,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _isTesting
                                  ? null
                                  : () async {
                                      setState(() => _isTesting = true);
                                      await widget.repository.setSupabaseConfig(
                                        _urlController.text,
                                        _keyController.text,
                                      );
                                      final res = await widget.repository
                                          .testSupabaseConnection();
                                      if (res['success'] == true) {
                                        await widget.repository
                                            .syncWithSupabase();
                                      }
                                      if (mounted) {
                                        setState(() => _isTesting = false);
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  res['message'].toString(),
                                                ),
                                                backgroundColor:
                                                    res['success'] == true
                                                    ? Colors.green
                                                    : Colors.red.shade800,
                                              ),
                                            );
                                      }
                                    },
                              icon: const Icon(Icons.sync, size: 18),
                              label: const Text(
                                'Kapcsolat ellenőrzése & Szinkronizálás most',
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(
                                  color: Colors.amberAccent,
                                  width: 1.4,
                                ),
                                minimumSize: const Size(double.infinity, 44),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _jumpToSupabaseConfig,
                              icon: const Icon(
                                Icons.storage_rounded,
                                size: 18,
                              ),
                              label: const Text(
                                'Adatbázis-beállítások megnyitása',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ],
                  ),
                ),

                // --- BOSS PRESENCE & STATIC BLE KEY CARD ---
                ListenableBuilder(
                  listenable: BossPresenceService.instance,
                  builder: (context, _) {
                    final bossSvc = BossPresenceService.instance;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141428),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: bossSvc.isPresenceActive
                              ? const Color(0xFF22C55E)
                              : Colors.tealAccent.withAlpha(110),
                          width: _isBossPresenceExpanded ? 1.8 : 1.2,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildCollapsibleHeader(
                            title: 'Főni Jelenlét & Fix BLE Kulcs',
                            subtitle: bossSvc.statusSummary,
                            icon: bossSvc.isLocallyVerified
                                ? Icons.verified_user
                                : Icons.shield_outlined,
                            accentColor: bossSvc.isPresenceActive
                                ? const Color(0xFF22C55E)
                                : Colors.tealAccent,
                            isExpanded: _isBossPresenceExpanded,
                            onToggle: () => setState(
                              () => _isBossPresenceExpanded =
                                  !_isBossPresenceExpanded,
                            ),
                            trailing: Switch(
                              value: bossSvc.autoResponderEnabled,
                              activeThumbColor: Colors.tealAccent,
                              onChanged: (val) {
                                bossSvc.setAutoResponderEnabled(val);
                              },
                            ),
                          ),
                          if (_isBossPresenceExpanded) ...[
                            const SizedBox(height: 8),
                            Text(
                              '• Helyi GATT HMAC kulcs: ${bossSvc.sharedSecret.length >= 6 ? "${bossSvc.sharedSecret.substring(0, 3)}••••••••${bossSvc.sharedSecret.substring(bossSvc.sharedSecret.length - 2)}" : "••••••••"}\n'
                              '• A passzív nyitást kizárólag a kriptográfiai 0xBEE5 TOTP HMAC jeladó végzi (nyílt BLE kulcsszó-sugárzás kikapcsolva).\n'
                              '• A kulcs helyileg az Android Keystore-ban tárolódik a közvetlen BLE GATT kézfogáshoz.',
                              style: const TextStyle(
                                color: Colors.white60,
                                fontSize: 11.5,
                                height: 1.38,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFF0F766E),
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 11,
                                      ),
                                    ),
                                    onPressed: () async {
                                      await bossSvc.activateManualFieldSession(
                                        durationMinutes: 90,
                                      );
                                      if (!context.mounted) return;
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                            const SnackBar(
                                              content: Text(
                                                'Terepi Főni-mód aktiválva (90 perc).',
                                              ),
                                              backgroundColor: Colors.teal,
                                            ),
                                          );
                                    },
                                    icon: const Icon(
                                      Icons.directions_car,
                                      size: 18,
                                    ),
                                    label: const Text(
                                      'Terepre indulok (90p)',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.amberAccent,
                                      side: const BorderSide(
                                        color: Colors.amberAccent,
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 11,
                                      ),
                                    ),
                                    onPressed: () async {
                                      final ctrl = TextEditingController(
                                        text: bossSvc.sharedSecret,
                                      );
                                      final saved = await showDialog<String>(
                                        context: context,
                                        builder: (ctx) => AlertDialog(
                                          backgroundColor: const Color(
                                            0xFF1E293B,
                                          ),
                                          title: const Text(
                                            'Fix BLE Kulcs',
                                            style: TextStyle(
                                              color: Colors.amberAccent,
                                              fontSize: 16,
                                            ),
                                          ),
                                          content: TextField(
                                            controller: ctrl,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontFamily: 'monospace',
                                            ),
                                            decoration: const InputDecoration(
                                              labelText: 'Közös fix kulcs (min. 6 karakter)',
                                              labelStyle: TextStyle(
                                                color: Colors.white70,
                                              ),
                                            ),
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () {
                                                ctrl.text = bossSvc
                                                    .generateRandomStaticKey();
                                              },
                                              child: const Text(
                                                'Új random kód',
                                              ),
                                            ),
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(ctx),
                                              child: const Text('Mégse'),
                                            ),
                                            ElevatedButton(
                                              onPressed: () => Navigator.pop(
                                                ctx,
                                                ctrl.text.trim(),
                                              ),
                                              child: const Text('Mentés'),
                                            ),
                                          ],
                                        ),
                                      );
                                      Future<void>.delayed(
                                        const Duration(milliseconds: 350),
                                        ctrl.dispose,
                                      );
                                      if (saved != null && saved.length >= 6) {
                                        final synced = await bossSvc
                                            .updateSharedSecret(saved);
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    synced
                                                        ? 'Fix BLE kulcs elmentve és feltöltve a Supabase-be.'
                                                        : 'Fix BLE kulcs helyileg elmentve (Supabase szinkron sikertelen).',
                                                  ),
                                                  backgroundColor: synced
                                                      ? Colors.teal
                                                      : Colors.orange.shade800,
                                                ),
                                              );
                                        }
                                      }
                                    },
                                    icon: const Icon(Icons.vpn_key, size: 18),
                                    label: const Text(
                                      'Titkos kulcs',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (bossSvc.isPresenceActive) ...[
                              const SizedBox(height: 8),
                              SizedBox(
                                width: double.infinity,
                                child: TextButton.icon(
                                  style: TextButton.styleFrom(
                                    foregroundColor: Colors.redAccent,
                                  ),
                                  onPressed: () => bossSvc.endFieldSession(),
                                  icon: const Icon(Icons.lock, size: 17),
                                  label: const Text(
                                    'Terepi mód lezárása most (Éles riasztás visszaállítása)',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ],
                      ),
                    );
                  },
                ),

                // --- SERVER & WEATHER STATION CONFIGURATION CARD ---
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: const Color(0xFF10b981).withAlpha(120),
                      width: _isServerConfigExpanded ? 1.8 : 1.2,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildCollapsibleHeader(
                        title: 'Szerver & Időjárás-állomás Konfig',
                        subtitle: 'Wi-Fi, AP, Szenzorok, GSM/SIM, IoT',
                        icon: Icons.developer_board,
                        accentColor: const Color(0xFF10b981),
                        isExpanded: _isServerConfigExpanded,
                        onToggle: () => setState(
                          () => _isServerConfigExpanded =
                              !_isServerConfigExpanded,
                        ),
                      ),
                      if (_isServerConfigExpanded) ...[
                        const SizedBox(height: 10),
                        const Text(
                          'Wi-Fi, AP, időjárás-állomás, CAN busz, GSM/SIM és felhő beállítások közvetlen szerkesztése.',
                          style: TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF10b981),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) =>
                                      const ServerAndWeatherConfigScreen(),
                                ),
                              );
                            },
                            icon: const Icon(Icons.tune),
                            label: const Text(
                              'Szerver Konfigurációs Panel Megnyitása',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.tealAccent,
                              side: const BorderSide(color: Colors.tealAccent),
                              padding: const EdgeInsets.symmetric(vertical: 11),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) =>
                                      const BlePairingScreen(),
                                ),
                              );
                            },
                            icon: const Icon(Icons.qr_code_scanner, size: 20),
                            label: const Text(
                              'Szerver Párosítása (Mágnes + QR Kód)',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                        ),
                        if (AuthService.instance.isAdmin) ...[
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(
                                  color: Colors.amberAccent,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 11,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: () async {
                                final rnd = math.Random.secure();
                                final generated = List.generate(
                                  16,
                                  (_) => rnd
                                      .nextInt(256)
                                      .toRadixString(16)
                                      .padLeft(2, '0'),
                                ).join().toUpperCase();
                                final gwIdCtrl = TextEditingController(
                                  text: 'GW_SIM7000G_01',
                                );
                                final tokCtrl = TextEditingController(
                                  text: generated,
                                );
                                final bool? confirm = await showDialog<bool>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    backgroundColor: const Color(0xFF1E293B),
                                    title: const Text(
                                      'SIM7000G Gateway Token (SHA-256)',
                                      style: TextStyle(
                                        color: Colors.amberAccent,
                                        fontSize: 15.5,
                                      ),
                                    ),
                                    content: SingleChildScrollView(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'A Supabase-be csak a token SHA-256 lenyomata kerül. A generált parancsot add ki a szerver soros portján (gwtoken <kód>).',
                                            style: TextStyle(
                                              color: Colors.white70,
                                              fontSize: 12,
                                            ),
                                          ),
                                          const SizedBox(height: 10),
                                          TextField(
                                            controller: gwIdCtrl,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 13,
                                            ),
                                            decoration: const InputDecoration(
                                              labelText: 'Gateway azonosító',
                                              labelStyle: TextStyle(
                                                color: Colors.white60,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 10),
                                          TextField(
                                            controller: tokCtrl,
                                            style: const TextStyle(
                                              color: Colors.tealAccent,
                                              fontFamily: 'monospace',
                                              fontSize: 12.5,
                                            ),
                                            decoration: const InputDecoration(
                                              labelText:
                                                  'Titkos token (min. 16 kar.)',
                                              labelStyle: TextStyle(
                                                color: Colors.white60,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () {
                                          Clipboard.setData(
                                            ClipboardData(
                                              text:
                                                  'gwtoken ${tokCtrl.text.trim()}',
                                            ),
                                          );
                                          ScaffoldMessenger.of(
                                            context,
                                          ).showSnackBar(
                                            const SnackBar(
                                              content: Text(
                                                'Parancs vágólapra másolva (gwtoken ...)!',
                                              ),
                                              backgroundColor: Colors.teal,
                                            ),
                                          );
                                        },
                                        child: const Text('Parancs másolása'),
                                      ),
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, false),
                                        child: const Text('Mégse'),
                                      ),
                                      ElevatedButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, true),
                                        child: const Text('Regisztrálás DB-be'),
                                      ),
                                    ],
                                  ),
                                );
                                final gwId = gwIdCtrl.text.trim();
                                final plainTok = tokCtrl.text.trim();
                                Future<void>.delayed(
                                  const Duration(milliseconds: 350),
                                  () {
                                    gwIdCtrl.dispose();
                                    tokCtrl.dispose();
                                  },
                                );
                                if (confirm == true) {
                                  await Clipboard.setData(
                                    ClipboardData(text: 'gwtoken $plainTok'),
                                  );
                                  final ok = await widget.repository
                                      .registerGatewayTokenInSupabase(
                                        gatewayId: gwId,
                                        plainSecret: plainTok,
                                      );
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          ok
                                              ? 'Gateway token regisztrálva (SHA-256) és a "gwtoken ..." parancs vágólapra másolva!'
                                              : 'Hiba: futtasd le előbb a supabase_audit_hardening_2026_12_31.sql migrációt Főni belépéssel!',
                                        ),
                                        backgroundColor: ok
                                            ? Colors.green.shade700
                                            : Colors.orange.shade800,
                                      ),
                                    );
                                  }
                                }
                              },
                              icon: const Icon(Icons.key_rounded, size: 19),
                              label: const Text(
                                'SIM7000G Gateway Token generálása & mentése',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ],
                  ),
                ),

                // --- FRAME MANAGEMENT (SLIX NFC) MODULE ---
                ListenableBuilder(
                  listenable: widget.repository,
                  builder: (context, _) {
                    final bool frameMgmtEnabled =
                        widget.repository.frameManagementEnabled;
                    final int totalFrames = widget.repository.frames.length;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141428),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: frameMgmtEnabled
                              ? Colors.tealAccent.withAlpha(140)
                              : (_isFrameMgmtExpanded
                                    ? Colors.amberAccent
                                    : Colors.white12),
                          width: _isFrameMgmtExpanded ? 1.8 : 1.2,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildCollapsibleHeader(
                            title: 'Keretmenedzsment (SLIX NFC)',
                            subtitle: frameMgmtEnabled
                                ? 'Bekapcsolva ($totalFrames db keret)'
                                : 'Kikapcsolva',
                            icon: Icons.nfc,
                            accentColor: frameMgmtEnabled
                                ? Colors.tealAccent
                                : Colors.amberAccent,
                            isExpanded: _isFrameMgmtExpanded,
                            onToggle: () => setState(
                              () => _isFrameMgmtExpanded =
                                  !_isFrameMgmtExpanded,
                            ),
                          ),
                          if (_isFrameMgmtExpanded) ...[
                            const SizedBox(height: 8),
                            const Text(
                              'Kapcsold be, ha a kereteket NXP ICODE SLIX (ISO 15693) NFC-tagekkel nyilvántartod az Irodában, a Feldolgozóhelyiségben és a kaptárak összeállításakor.',
                              style: TextStyle(
                                color: Colors.white60,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Material(
                              type: MaterialType.transparency,
                              child: SwitchListTile(
                                title: const Text(
                                  'Keretmenedzsment engedélyezése',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  frameMgmtEnabled
                                      ? 'Aktív: a keretkezelő panelek megjelennek az appban.'
                                      : 'Kikapcsolva: a keretkezelő panelek rejtve maradnak.',
                                  style: TextStyle(
                                    color: frameMgmtEnabled
                                        ? Colors.tealAccent
                                        : Colors.white54,
                                    fontSize: 11,
                                  ),
                                ),
                                value: frameMgmtEnabled,
                                activeThumbColor: Colors.tealAccent,
                                contentPadding: EdgeInsets.zero,
                                onChanged: (val) {
                                  widget.repository.setFrameManagementEnabled(
                                    val,
                                  );
                                  setState(() {});
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),

                // --- DISPLAY SETTINGS & EMERGENCY TEST ---
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _isMainScreenExpanded
                          ? Colors.amberAccent
                          : Colors.white12,
                      width: _isMainScreenExpanded ? 1.8 : 1.2,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildCollapsibleHeader(
                        title: 'Főképernyő & Tesztjelzések',
                        subtitle: _isAdvancedMode
                            ? 'GPS sáv látható'
                            : 'GPS sáv rejtett',
                        icon: Icons.map_outlined,
                        accentColor: Colors.amberAccent,
                        isExpanded: _isMainScreenExpanded,
                        onToggle: () => setState(
                          () => _isMainScreenExpanded = !_isMainScreenExpanded,
                        ),
                      ),
                      if (_isMainScreenExpanded) ...[
                        const SizedBox(height: 8),
                        Material(
                          type: MaterialType.transparency,
                          child: SwitchListTile(
                            title: const Text(
                              'Részletes GPS adatok sáv megjelenítése',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                              ),
                            ),
                            value: _isAdvancedMode,
                            activeThumbColor: Colors.amber,
                            contentPadding: EdgeInsets.zero,
                            onChanged: (val) {
                              setState(() => _isAdvancedMode = val);
                              widget.onAdvancedModeChanged(val);
                            },
                          ),
                        ),
                        const Divider(color: Colors.white12, height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.redAccent,
                              side: const BorderSide(color: Colors.redAccent),
                              padding: const EdgeInsets.symmetric(vertical: 11),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () {
                              if (widget.repository.hives.isEmpty) return;
                              Navigator.pop(context);
                              widget.repository.triggerHiveTiltEmergency(
                                widget.repository.hives.first,
                                tiltDegrees: 48.0,
                                isTest: true,
                              );
                            },
                            icon: const Icon(
                              Icons.warning_amber_rounded,
                              size: 20,
                            ),
                            label: const Text(
                              'Borulás vészjelzés teszt (Villog + Csipog OK-ig)',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                // --- FIRMWARE OTA UPDATE CARD ---
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _apEnabled
                          ? Colors.tealAccent.withAlpha(140)
                          : (_isOtaExpanded
                                ? Colors.amberAccent
                                : Colors.white12),
                      width: _isOtaExpanded ? 1.8 : 1.2,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildCollapsibleHeader(
                        title: 'Firmware Frissítés (Helyi OTA Fájlszerver)',
                        subtitle: _apEnabled
                            ? 'OTA szerver aktív (:8080)'
                            : 'OTA szerver kikapcsolva',
                        icon: Icons.system_update_alt,
                        accentColor: Colors.amberAccent,
                        isExpanded: _isOtaExpanded,
                        onToggle: () =>
                            setState(() => _isOtaExpanded = !_isOtaExpanded),
                      ),
                      if (_isOtaExpanded) ...[
                        const SizedBox(height: 8),
                        const Text(
                          'Kapcsold be a hotspotot a telefonon, majd indítsd el a fájlszervert, hogy a szerver és a kaptármonitor letölthesse a frissítést.',
                          style: TextStyle(color: Colors.white60, fontSize: 12),
                        ),
                        const SizedBox(height: 10),
                        Material(
                          type: MaterialType.transparency,
                          child: SwitchListTile(
                            title: const Text(
                              'OTA Fájlszerver indítása (:8080)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              _apEnabled
                                  ? 'Aktív: a háttérben futó HTTP szerver kiszolgálja a fájlokat.'
                                  : 'Kikapcsolva.',
                              style: TextStyle(
                                color: _apEnabled
                                    ? Colors.tealAccent
                                    : Colors.white54,
                                fontSize: 11,
                              ),
                            ),
                            value: _apEnabled,
                            activeThumbColor: Colors.tealAccent,
                            contentPadding: EdgeInsets.zero,
                            onChanged: (val) {
                              setState(() => _apEnabled = val);
                            },
                          ),
                        ),
                        if (_apEnabled) ...[
                          const SizedBox(height: 12),
                          const Divider(color: Colors.white24, height: 16),
                          const SizedBox(height: 4),
                          _buildFileSelectorBar(
                            title: 'Szerver Firmware (.bin)',
                            subtitle: 'Raspberry Pi / Szerver frissítés',
                            icon: Icons.dns,
                            selectedPath: _serverFwPath,
                            onBrowse: () => _selectFirmwareFile(isServer: true),
                            onClear: () => setState(() => _serverFwPath = null),
                          ),
                          const SizedBox(height: 12),
                          _buildFileSelectorBar(
                            title: 'Kaptármonitor Firmware (.bin)',
                            subtitle: 'ESP32-S3-MINI-1U frissítés',
                            icon: Icons.memory,
                            selectedPath: _monitorFwPath,
                            onBrowse: () =>
                                _selectFirmwareFile(isServer: false),
                            onClear: () =>
                                setState(() => _monitorFwPath = null),
                          ),
                        ],
                      ],
                    ],
                  ),
                ),

                // --- SUPABASE PROJECT & CONNECTION SETTINGS ---
                Container(
                  key: _supabaseConfigKey,
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _isSupabaseConfigExpanded
                          ? Colors.amberAccent
                          : Colors.white12,
                      width: _isSupabaseConfigExpanded ? 1.8 : 1.2,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildCollapsibleHeader(
                        title: 'Supabase Projekt & Szerver Kapcsolat',
                        subtitle: _urlController.text.trim().isEmpty
                            ? 'Nincs beállítva URL'
                            : _urlController.text.trim(),
                        icon: Icons.cloud_queue,
                        accentColor: Colors.amberAccent,
                        isExpanded: _isSupabaseConfigExpanded,
                        onToggle: () => setState(
                          () => _isSupabaseConfigExpanded =
                              !_isSupabaseConfigExpanded,
                        ),
                      ),
                      if (_isSupabaseConfigExpanded) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: _urlController,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Supabase URL',
                            labelStyle: const TextStyle(color: Colors.amber),
                            filled: true,
                            fillColor: const Color(0xFF0F172A),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _keyController,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                          ),
                          obscureText: true,
                          decoration: InputDecoration(
                            labelText: 'Supabase Anon Key',
                            labelStyle: const TextStyle(color: Colors.amber),
                            filled: true,
                            fillColor: const Color(0xFF0F172A),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 44,
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.tealAccent,
                                    side: const BorderSide(
                                      color: Colors.tealAccent,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  onPressed: _isTesting
                                      ? null
                                      : () async {
                                          setState(() => _isTesting = true);
                                          await widget.repository
                                              .setSupabaseConfig(
                                                HiveRepository.normalizeSupabaseUrl(
                                                  _urlController.text,
                                                ),
                                                _keyController.text,
                                              );
                                          final result = await widget.repository
                                              .testSupabaseConnection();
                                          if (mounted) {
                                            setState(() => _isTesting = false);
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                                  SnackBar(
                                                    content: Text(
                                                      result['message'],
                                                    ),
                                                    backgroundColor:
                                                        result['success']
                                                        ? Colors.green
                                                        : Colors.red,
                                                  ),
                                                );
                                          }
                                        },
                                  icon: _isTesting
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.tealAccent,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.wifi_protected_setup,
                                          size: 16,
                                        ),
                                  label: const Text(
                                    'Teszt',
                                    style: TextStyle(fontSize: 13),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: SizedBox(
                                height: 44,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.amber,
                                    foregroundColor: Colors.black,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  onPressed: () async {
                                    final trimmedUrl =
                                        HiveRepository.normalizeSupabaseUrl(
                                          _urlController.text,
                                        );
                                    _urlController.text = trimmedUrl;
                                    final trimmedKey = _keyController.text
                                        .trim();

                                    widget.onConfigSaved(
                                      trimmedUrl,
                                      trimmedKey,
                                      _isAdvancedMode,
                                    );
                                    widget.repository.setSupabaseConfig(
                                      trimmedUrl,
                                      trimmedKey,
                                    );

                                    await _manageLocalOtaServer(_apEnabled);
                                    await widget.onOtaSave(
                                      _apEnabled,
                                      _serverFwPath,
                                      _monitorFwPath,
                                    );

                                    widget.repository.syncWithSupabase();
                                    await NtfyService.instance
                                        .fetchAllFromSupabase();
                                    if (mounted) {
                                      Navigator.pop(context);
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                            const SnackBar(
                                              content: Text(
                                                'Beállítások elmentve és szinkronizálás indítva.',
                                              ),
                                              backgroundColor: Colors.green,
                                            ),
                                          );
                                    }
                                  },
                                  icon: const Icon(Icons.save, size: 16),
                                  label: const Text(
                                    'Mentés',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          height: 44,
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF1E293B),
                              foregroundColor: Colors.amberAccent,
                              side: const BorderSide(color: Colors.amberAccent),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            onPressed: () async {
                              await widget.repository
                                  .standardizeAllTowersInDatabase(
                                    forceDbSync: true,
                                  );
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Kaptártornyok szabványosítva az adatbázisban és a helyi nézetben!',
                                    ),
                                    backgroundColor: Colors.green,
                                  ),
                                );
                              }
                            },
                            icon: const Icon(Icons.layers, size: 18),
                            label: const Text(
                              'Kaptártornyok szabványosítása (DB & Helyi)',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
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
        );
      },
    );
  }
}
