import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'alarm_sound_service.dart';
import 'hive_repository.dart';

class NtfySiteChannel {
  final String id;
  final String siteName;
  final String serverUrl;
  final String topic;
  final String? authToken;
  final int minPriority; // 4 = magas (riasztás), 5 = kritikus
  final bool bypassSilentOrDnd;
  final bool enabled;

  const NtfySiteChannel({
    required this.id,
    required this.siteName,
    required this.serverUrl,
    required this.topic,
    this.authToken,
    this.minPriority = 4,
    this.bypassSilentOrDnd = true,
    this.enabled = true,
  });

  String get normalizedBaseUrl {
    var u = serverUrl.trim();
    if (u.isEmpty) return 'https://ntfy.sh';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    // Ha auth token van megadva, nem engedünk titkosítatlan http:// kapcsolatot
    if ((authToken ?? '').trim().isNotEmpty && u.startsWith('http://')) {
      u = 'https://${u.substring(7)}';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  Uri get wsUri {
    final base = Uri.parse(normalizedBaseUrl);
    final wsScheme = base.scheme == 'http' ? 'ws' : 'wss';
    final cleanTopic = topic.trim().replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '');
    return base.replace(
      scheme: wsScheme,
      pathSegments: [
        ...base.pathSegments.where((s) => s.isNotEmpty),
        cleanTopic,
        'ws',
      ],
    );
  }

  NtfySiteChannel copyWith({
    String? id,
    String? siteName,
    String? serverUrl,
    String? topic,
    String? authToken,
    int? minPriority,
    bool? bypassSilentOrDnd,
    bool? enabled,
  }) {
    return NtfySiteChannel(
      id: id ?? this.id,
      siteName: siteName ?? this.siteName,
      serverUrl: serverUrl ?? this.serverUrl,
      topic: topic ?? this.topic,
      authToken: authToken ?? this.authToken,
      minPriority: minPriority ?? this.minPriority,
      bypassSilentOrDnd: bypassSilentOrDnd ?? this.bypassSilentOrDnd,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'site_name': siteName,
    'server_url': normalizedBaseUrl,
    'topic': topic.trim(),
    'auth_token': authToken,
    'min_priority': minPriority,
    'bypass_silent_or_dnd': bypassSilentOrDnd,
    'enabled': enabled,
    'updated_at': DateTime.now().toUtc().toIso8601String(),
  };

  factory NtfySiteChannel.fromJson(Map<String, dynamic> json) {
    final rawServer =
        (json['server_url'] ?? json['serverUrl'] ?? 'https://ntfy.sh')
            .toString();
    final rawTopic = (json['topic'] ?? '').toString();
    final rawSite = (json['site_name'] ?? json['siteName'] ?? 'Telephely')
        .toString();
    final rawId = (json['id'] ?? '').toString();
    final rawToken = (json['auth_token'] ?? json['authToken'])?.toString();
    final rawMinPrio = json['min_priority'] ?? json['minPriority'];
    final rawBypass = json['bypass_silent_or_dnd'] ?? json['bypassSilentOrDnd'];
    final rawEnabled = json['enabled'];

    return NtfySiteChannel(
      id: rawId.isNotEmpty ? rawId : 'NTFY_${rawTopic.hashCode}',
      siteName: rawSite.isNotEmpty ? rawSite : 'Telephely',
      serverUrl: rawServer.isNotEmpty ? rawServer : 'https://ntfy.sh',
      topic: rawTopic,
      authToken: (rawToken != null && rawToken.trim().isNotEmpty)
          ? rawToken.trim()
          : null,
      minPriority: (rawMinPrio as num?)?.toInt() ?? 4,
      bypassSilentOrDnd: rawBypass is bool ? rawBypass : true,
      enabled: rawEnabled is bool ? rawEnabled : true,
    );
  }

  static String encodeList(List<NtfySiteChannel> list) {
    final rawList = [];
    for (final item in list) {
      rawList.add(item.toJson());
    }
    return jsonEncode(rawList);
  }

  static List<NtfySiteChannel> decodeList(String? raw) {
    if (raw == null || raw.trim().isEmpty) return [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return [];
    final List<NtfySiteChannel> result = [];
    for (final item in decoded) {
      if (item is Map<String, dynamic>) {
        final cfg = NtfySiteChannel.fromJson(item);
        if (cfg.topic.trim().isNotEmpty) {
          result.add(cfg);
        }
      } else if (item is Map) {
        final cfg = NtfySiteChannel.fromJson(Map<String, dynamic>.from(item));
        if (cfg.topic.trim().isNotEmpty) {
          result.add(cfg);
        }
      }
    }
    return result;
  }
}

class NtfyHighPriorityAlert {
  final String id;
  final String channelId;
  final String siteName;
  final String topic;
  final String title;
  final String message;
  final int priority;
  final DateTime receivedAt;

  const NtfyHighPriorityAlert({
    required this.id,
    required this.channelId,
    required this.siteName,
    required this.topic,
    required this.title,
    required this.message,
    required this.priority,
    required this.receivedAt,
  });
}

class NtfyService extends ChangeNotifier {
  NtfyService._();
  static final NtfyService instance = NtfyService._();

  static const String _prefsKey = 'ntfy_site_channels_cache_v1';
  static const String _tableName = 'ntfy_site_channels';

  final List<NtfySiteChannel> _channels = [];
  final Map<String, WebSocketChannel> _sockets = {};
  final Map<String, StreamSubscription> _subscriptions = {};
  final Map<String, Timer> _reconnectTimers = {};
  final Map<String, bool> _connectedStatus = {};

  NtfyHighPriorityAlert? _latestForegroundAlert;
  bool _initialized = false;
  bool _isSyncing = false;
  String? _lastError;
  bool _disposed = false;

  List<NtfySiteChannel> get channels => List<NtfySiteChannel>.from(_channels);
  NtfyHighPriorityAlert? get latestForegroundAlert => _latestForegroundAlert;
  bool get isSyncing => _isSyncing;
  String? get lastError => _lastError;

  bool isChannelConnected(String channelId) =>
      _connectedStatus[channelId] ?? false;

  void consumeForegroundAlert() {
    _latestForegroundAlert = null;
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    await _loadCachedChannels();
    _syncConnections();
    await fetchAllFromSupabase();
  }

  String _cleanSupabaseUrl() {
    var u = HiveRepository.instance.supabaseUrl.trim();
    if (u.isEmpty) return '';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  Map<String, String> _supabaseHeaders() {
    final key = HiveRepository.instance.supabaseAnonKey.trim();
    return {
      'apikey': key,
      'Authorization': 'Bearer $key',
      'Content-Type': 'application/json',
      'Prefer': 'resolution=merge-duplicates,return=representation',
    };
  }

  Future<void> _loadCachedChannels() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    _channels
      ..clear()
      ..addAll(NtfySiteChannel.decodeList(raw));
    notifyListeners();
  }

  Future<void> _saveCachedChannels() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKey,
      NtfySiteChannel.encodeList(List<NtfySiteChannel>.from(_channels)),
    );
  }

  Future<bool> fetchAllFromSupabase() async {
    final baseUrl = _cleanSupabaseUrl();
    final anonKey = HiveRepository.instance.supabaseAnonKey.trim();
    if (baseUrl.isEmpty || anonKey.isEmpty) {
      return false;
    }

    _isSyncing = true;
    _lastError = null;
    notifyListeners();

    try {
      final uri = Uri.parse(
        '$baseUrl/rest/v1/$_tableName?select=*&order=site_name.asc',
      );
      final res = await http
          .get(uri, headers: _supabaseHeaders())
          .timeout(const Duration(seconds: 6));

      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = jsonDecode(res.body);
        if (decoded is List) {
          final List<NtfySiteChannel> fetched = [];
          for (final row in decoded) {
            if (row is Map<String, dynamic>) {
              final cfg = NtfySiteChannel.fromJson(row);
              if (cfg.topic.trim().isNotEmpty) {
                fetched.add(cfg);
              }
            } else if (row is Map) {
              final cfg = NtfySiteChannel.fromJson(
                Map<String, dynamic>.from(row),
              );
              if (cfg.topic.trim().isNotEmpty) {
                fetched.add(cfg);
              }
            }
          }
          _channels
            ..clear()
            ..addAll(fetched);
          await _saveCachedChannels();
          _syncConnections();
          _isSyncing = false;
          notifyListeners();
          return true;
        }
      }

      _lastError = 'HTTP ${res.statusCode}';
      _isSyncing = false;
      notifyListeners();
      return false;
    } catch (e) {
      _lastError = e.toString();
      _isSyncing = false;
      notifyListeners();
      return false;
    }
  }

  Future<void> upsertChannel(NtfySiteChannel config) async {
    final idx = _channels.indexWhere((c) => c.id == config.id);
    if (idx >= 0) {
      _channels[idx] = config;
    } else {
      _channels.add(config);
    }
    await _saveCachedChannels();
    notifyListeners();
    _syncConnections();

    final baseUrl = _cleanSupabaseUrl();
    final anonKey = HiveRepository.instance.supabaseAnonKey.trim();
    if (baseUrl.isNotEmpty && anonKey.isNotEmpty) {
      try {
        final uri = Uri.parse('$baseUrl/rest/v1/$_tableName?on_conflict=id');
        await http
            .post(
              uri,
              headers: _supabaseHeaders(),
              body: jsonEncode(config.toJson()),
            )
            .timeout(const Duration(seconds: 6));
      } catch (e) {
        _lastError = e.toString();
      }
    }
  }

  Future<void> removeChannel(String channelId) async {
    _channels.removeWhere((c) => c.id == channelId);
    await _saveCachedChannels();
    _closeChannel(channelId);
    notifyListeners();

    final baseUrl = _cleanSupabaseUrl();
    final anonKey = HiveRepository.instance.supabaseAnonKey.trim();
    if (baseUrl.isNotEmpty && anonKey.isNotEmpty) {
      try {
        final encodedId = Uri.encodeComponent(channelId);
        final uri = Uri.parse('$baseUrl/rest/v1/$_tableName?id=eq.$encodedId');
        await http
            .delete(uri, headers: _supabaseHeaders())
            .timeout(const Duration(seconds: 6));
      } catch (e) {
        _lastError = e.toString();
      }
    }
  }

  void _syncConnections() {
    if (_disposed) return;

    final activeIds = _channels
        .where((c) => c.enabled)
        .map((c) => c.id)
        .toSet();

    for (final existingId in _sockets.keys.toList()) {
      if (!activeIds.contains(existingId)) {
        _closeChannel(existingId);
      }
    }

    for (final cfg in _channels) {
      if (!cfg.enabled) continue;
      if (!_sockets.containsKey(cfg.id)) {
        _connectChannel(cfg);
      }
    }
  }

  void _closeChannel(String channelId) {
    _reconnectTimers.remove(channelId)?.cancel();
    _subscriptions.remove(channelId)?.cancel();
    try {
      _sockets.remove(channelId)?.sink.close();
    } catch (_) {}
    _connectedStatus[channelId] = false;
  }

  void _connectChannel(NtfySiteChannel cfg) {
    if (_disposed) return;

    try {
      final uri = cfg.wsUri;
      final headers = <String, dynamic>{};
      if (cfg.authToken != null && cfg.authToken!.trim().isNotEmpty) {
        headers['Authorization'] = 'Bearer ${cfg.authToken!.trim()}';
      }

      final channel = IOWebSocketChannel.connect(
        uri,
        headers: headers.isEmpty ? null : headers,
        pingInterval: const Duration(seconds: 30),
      );

      _sockets[cfg.id] = channel;
      _connectedStatus[cfg.id] = true;
      notifyListeners();

      _subscriptions[cfg.id] = channel.stream.listen(
        (dynamic event) => _handleIncomingFrame(cfg, event),
        onError: (_) => _scheduleReconnect(cfg.id),
        onDone: () => _scheduleReconnect(cfg.id),
        cancelOnError: false,
      );
    } catch (_) {
      _scheduleReconnect(cfg.id);
    }
  }

  void _scheduleReconnect(String channelId) {
    if (_disposed) return;
    _subscriptions.remove(channelId)?.cancel();
    try {
      _sockets.remove(channelId)?.sink.close();
    } catch (_) {}
    final bool wasConnected = _connectedStatus[channelId] == true;
    _connectedStatus[channelId] = false;
    if (wasConnected) {
      notifyListeners();
    }

    if (_reconnectTimers.containsKey(channelId)) return;
    _reconnectTimers[channelId] = Timer(const Duration(seconds: 10), () {
      _reconnectTimers.remove(channelId);
      if (_disposed) return;
      final currentCfg = _channels.cast<NtfySiteChannel?>().firstWhere(
        (c) => c?.id == channelId && c?.enabled == true,
        orElse: () => null,
      );
      if (currentCfg != null) {
        _connectChannel(currentCfg);
      }
    });
  }

  void _handleIncomingFrame(NtfySiteChannel cfg, dynamic rawEvent) {
    if (rawEvent == null) return;
    final text = rawEvent.toString().trim();
    if (text.isEmpty) return;

    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) return;

      final eventType = (decoded['event'] ?? '').toString();
      if (eventType != 'message') return;

      final int priority = _parsePriority(decoded['priority']);
      // Alacsony prioritású üzenetek (reggeli teendők / esti statisztika, P <= 3) kiszűrése
      if (priority < cfg.minPriority) {
        return;
      }

      final msgId = (decoded['id'] ?? DateTime.now().microsecondsSinceEpoch)
          .toString();
      final title = (decoded['title'] ?? '').toString().trim();
      final body = (decoded['message'] ?? '').toString().trim();
      if (body.isEmpty && title.isEmpty) return;

      final alert = NtfyHighPriorityAlert(
        id: msgId,
        channelId: cfg.id,
        siteName: cfg.siteName,
        topic: cfg.topic,
        title: title.isNotEmpty
            ? '[${cfg.siteName}] $title'
            : '[${cfg.siteName}] Magas prioritású riasztás',
        message: body.isNotEmpty ? body : title,
        priority: priority,
        receivedAt: DateTime.now(),
      );

      _latestForegroundAlert = alert;
      notifyListeners();
      if (cfg.bypassSilentOrDnd) {
        unawaited(AlarmSoundService.instance.playSingleAlertBeep());
      }
    } catch (_) {}
  }

  int _parsePriority(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    final s = (raw ?? '').toString().trim().toLowerCase();
    switch (s) {
      case 'min':
        return 1;
      case 'low':
        return 2;
      case 'default':
      case 'med':
      case 'medium':
        return 3;
      case 'high':
        return 4;
      case 'max':
      case 'urgent':
      case 'critical':
        return 5;
      default:
        return int.tryParse(s) ?? 3;
    }
  }

  Future<bool> publishNotification({
    required String message,
    String title = 'Kaptár Riasztás',
    int priority = 4,
    String? tags,
    NtfySiteChannel? targetChannel,
  }) async {
    final cfg =
        targetChannel ??
        _channels.cast<NtfySiteChannel?>().firstWhere(
          (c) => c != null && c.enabled,
          orElse: () => null,
        );
    if (cfg == null) return false;

    try {
      final cleanTopic = cfg.topic.trim().replaceAll('/', '');
      final uri = Uri.parse('${cfg.normalizedBaseUrl}/$cleanTopic');
      final headers = <String, String>{
        'Title': title,
        'Priority': priority.toString(),
      };
      if (tags != null && tags.trim().isNotEmpty) {
        headers['Tags'] = tags.trim();
      }
      if (cfg.authToken != null && cfg.authToken!.trim().isNotEmpty) {
        headers['Authorization'] = 'Bearer ${cfg.authToken!.trim()}';
      }
      final resp = await http
          .post(uri, headers: headers, body: message)
          .timeout(const Duration(seconds: 6));
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  Future<void> reconnectAll() async {
    for (final id in _sockets.keys.toList()) {
      _closeChannel(id);
    }
    _syncConnections();
    await fetchAllFromSupabase();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final id in _sockets.keys.toList()) {
      _closeChannel(id);
    }
    super.dispose();
  }
}

Future<void> showNtfyChannelsPopup(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const NtfyChannelsPopupDialog(),
  );
}

class NtfyChannelsPopupDialog extends StatefulWidget {
  const NtfyChannelsPopupDialog({super.key});

  @override
  State<NtfyChannelsPopupDialog> createState() =>
      _NtfyChannelsPopupDialogState();
}

class _NtfyChannelsPopupDialogState extends State<NtfyChannelsPopupDialog> {
  final NtfyService _service = NtfyService.instance;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onChanged);
    _service.init();
  }

  @override
  void dispose() {
    _service.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _editChannel({NtfySiteChannel? existing}) async {
    final siteCtrl = TextEditingController(text: existing?.siteName ?? '');
    final serverCtrl = TextEditingController(
      text: existing?.serverUrl ?? 'https://ntfy.sh',
    );
    final topicCtrl = TextEditingController(text: existing?.topic ?? '');
    final tokenCtrl = TextEditingController(text: existing?.authToken ?? '');

    int minPriority = existing?.minPriority ?? 4;
    bool bypassSilentOrDnd = existing?.bypassSilentOrDnd ?? true;
    bool enabled = existing?.enabled ?? true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: const Color(0xFF141428),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: const BorderSide(color: Colors.tealAccent, width: 1.5),
            ),
            title: Text(
              existing == null
                  ? 'Új telephely ntfy csatorna'
                  : 'Csatorna szerkesztése',
              style: const TextStyle(
                color: Colors.amberAccent,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: siteCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: const InputDecoration(
                      labelText: 'Telephely neve',
                      labelStyle: TextStyle(color: Colors.tealAccent),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: serverCtrl,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontFamily: 'monospace',
                    ),
                    decoration: const InputDecoration(
                      labelText: 'ntfy szerver URL',
                      labelStyle: TextStyle(color: Colors.amberAccent),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: topicCtrl,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontFamily: 'monospace',
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Csatorna (topic)',
                      labelStyle: TextStyle(color: Colors.amberAccent),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: tokenCtrl,
                    obscureText: true,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: const InputDecoration(
                      labelText: 'Access Token (opcionális)',
                      labelStyle: TextStyle(color: Colors.white60),
                    ),
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<int>(
                    initialValue: minPriority,
                    dropdownColor: const Color(0xFF0F172A),
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: const InputDecoration(
                      labelText: 'Riasztási küszöb prioritás',
                      labelStyle: TextStyle(color: Colors.amberAccent),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 4,
                        child: Text('Magas (4) és Kritikus (5)'),
                      ),
                      DropdownMenuItem(
                        value: 5,
                        child: Text('Kizárólag Kritikus (5)'),
                      ),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => minPriority = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeThumbColor: Colors.redAccent,
                    title: const Text(
                      'Némításon / DND módon is átmegy',
                      style: TextStyle(color: Colors.white, fontSize: 12.5),
                    ),
                    value: bypassSilentOrDnd,
                    onChanged: (v) =>
                        setDialogState(() => bypassSilentOrDnd = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeThumbColor: Colors.tealAccent,
                    title: const Text(
                      'Csatorna aktív',
                      style: TextStyle(color: Colors.white, fontSize: 12.5),
                    ),
                    value: enabled,
                    onChanged: (v) => setDialogState(() => enabled = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text(
                  'Mégse',
                  style: TextStyle(color: Colors.white54),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text(
                  'Mentés',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          );
        },
      ),
    );

    if (saved == true) {
      final cleanUrl = serverCtrl.text.trim();
      final cleanTopic = topicCtrl.text.trim();
      if (cleanUrl.isNotEmpty && cleanTopic.isNotEmpty) {
        await _service.upsertChannel(
          NtfySiteChannel(
            id: existing?.id ?? 'NTFY_${DateTime.now().millisecondsSinceEpoch}',
            siteName: siteCtrl.text.trim().isEmpty
                ? cleanTopic
                : siteCtrl.text.trim(),
            serverUrl: cleanUrl,
            topic: cleanTopic,
            authToken: tokenCtrl.text.trim().isEmpty
                ? null
                : tokenCtrl.text.trim(),
            minPriority: minPriority,
            bypassSilentOrDnd: bypassSilentOrDnd,
            enabled: enabled,
          ),
        );
      }
    }

    siteCtrl.dispose();
    serverCtrl.dispose();
    topicCtrl.dispose();
    tokenCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final channels = _service.channels;

    return Dialog(
      backgroundColor: const Color(0xFF0F172A),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: Colors.amberAccent, width: 1.8),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
              decoration: const BoxDecoration(
                color: Color(0xFF141428),
                borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                border: Border(bottom: BorderSide(color: Colors.white12)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.notifications_active,
                    color: Colors.amberAccent,
                    size: 22,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'ntfy Csatornák (Telephelyek)',
                      style: TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Betöltés Supabase-ből',
                    icon: _service.isSyncing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.tealAccent,
                            ),
                          )
                        : const Icon(Icons.refresh, color: Colors.tealAccent),
                    onPressed: () => _service.fetchAllFromSupabase(),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white70),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                padding: const EdgeInsets.all(16),
                shrinkWrap: true,
                children: [
                  const Text(
                    'Telephely–csatorna párosítások a Supabase-ből. Csak a magas/kritikus (4–5) üzenetek riasztanak azonnal (némításon is), a reggeli teendők és esti statisztikák a naptárban maradnak.',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (channels.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141428),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: const Text(
                        'Még nincs telephely–ntfy párosítás a Supabase-ben.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white54, fontSize: 12.5),
                      ),
                    )
                  else
                    for (final ch in channels) ...[
                      Builder(
                        builder: (context) {
                          final connected = _service.isChannelConnected(ch.id);
                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFF141428),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: !ch.enabled
                                    ? Colors.white12
                                    : (connected
                                          ? Colors.tealAccent.withAlpha(160)
                                          : Colors.amberAccent.withAlpha(140)),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      connected
                                          ? Icons.notifications_active
                                          : Icons.notifications_off_outlined,
                                      size: 20,
                                      color: !ch.enabled
                                          ? Colors.white38
                                          : (connected
                                                ? Colors.tealAccent
                                                : Colors.amberAccent),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            ch.siteName,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 14,
                                            ),
                                          ),
                                          Text(
                                            '${ch.normalizedBaseUrl}/${ch.topic}',
                                            style: const TextStyle(
                                              color: Colors.white60,
                                              fontSize: 11,
                                              fontFamily: 'monospace',
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Switch(
                                      value: ch.enabled,
                                      activeThumbColor: Colors.tealAccent,
                                      onChanged: (v) => _service.upsertChannel(
                                        ch.copyWith(enabled: v),
                                      ),
                                    ),
                                  ],
                                ),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    TextButton.icon(
                                      onPressed: () =>
                                          _editChannel(existing: ch),
                                      icon: const Icon(
                                        Icons.edit,
                                        color: Colors.amberAccent,
                                        size: 16,
                                      ),
                                      label: const Text(
                                        'Szerkesztés',
                                        style: TextStyle(
                                          color: Colors.amberAccent,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                    TextButton.icon(
                                      onPressed: () =>
                                          _service.removeChannel(ch.id),
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        color: Colors.redAccent,
                                        size: 16,
                                      ),
                                      label: const Text(
                                        'Törlés',
                                        style: TextStyle(
                                          color: Colors.redAccent,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ],
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              decoration: const BoxDecoration(
                color: Color(0xFF141428),
                borderRadius: BorderRadius.vertical(
                  bottom: Radius.circular(20),
                ),
                border: Border(top: BorderSide(color: Colors.white12)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 46,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.amber,
                          foregroundColor: Colors.black,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () => _editChannel(),
                        icon: const Icon(Icons.add, size: 20),
                        label: const Text(
                          'Új csatorna',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    height: 46,
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Bezárás'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
