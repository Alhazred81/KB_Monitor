// Site-level ntfy push/WebSocket notification service and channel management UI.
// Maintains persistent per-site WebSocket subscriptions to ntfy servers, filters incoming
// frames by priority threshold, triggers foreground alert audio/state, publishes alerts via
// UTF-8 JSON POST, and syncs channel configurations with Supabase and SecureKvStore.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'alarm_sound_service.dart';
import 'auth_service.dart';
import 'hive_repository.dart';
import 'secure_kv_store.dart';

/// Configuration for a single apiary site's ntfy server/topic subscription.
class NtfySiteChannel {
  /// Unique identifier for this channel record (e.g., `NTFY_...`).
  final String id;

  /// Human-readable apiary site name displayed in alerts and channel lists.
  final String siteName;

  /// Base URL of the ntfy server (defaults to `https://ntfy.sh` when empty).
  final String serverUrl;

  /// Subscribed ntfy topic name.
  final String topic;

  /// Optional bearer access token for authenticated/private ntfy topics.
  final String? authToken;

  /// Minimum ntfy priority required to raise a foreground alert (4 = high, 5 = critical).
  final int minPriority;

  /// Whether matching alerts trigger audible alarm playback even on silent/DND devices.
  final bool bypassSilentOrDnd;

  /// Whether WebSocket subscription is active for this site channel.
  final bool enabled;

  /// Creates an [NtfySiteChannel] configuration.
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

  /// Returns a canonical base URL with scheme enforced and trailing slashes stripped.
  ///
  /// Upgrades `http://` to `https://` whenever [authToken] is configured so bearer
  /// credentials are never transmitted in cleartext.
  String get normalizedBaseUrl {
    var u = serverUrl.trim();
    if (u.isEmpty) return 'https://ntfy.sh';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    // Never allow unencrypted http:// connections when an auth token is configured.
    if ((authToken ?? '').trim().isNotEmpty && u.startsWith('http://')) {
      u = 'https://${u.substring(7)}';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  /// Builds the WebSocket endpoint URI (`/<topic>/ws`) corresponding to [normalizedBaseUrl].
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

  /// Returns a copy of this channel with the specified fields replaced.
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

  /// Serializes this channel configuration into a Supabase-compatible JSON map.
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

  /// Deserializes an [NtfySiteChannel] from snake_case (Supabase) or camelCase JSON.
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

  /// Encodes a list of [NtfySiteChannel] items as a JSON array string for local caching.
  static String encodeList(List<NtfySiteChannel> list) {
    final rawList = [];
    for (final item in list) {
      rawList.add(item.toJson());
    }
    return jsonEncode(rawList);
  }

  /// Decodes a JSON array string into [NtfySiteChannel] entries, skipping entries without a topic.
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

/// High-priority alert received over an ntfy WebSocket stream while the app is active.
class NtfyHighPriorityAlert {
  /// Message identifier from ntfy (or microsecond fallback).
  final String id;

  /// ID of the [NtfySiteChannel] that received the frame.
  final String channelId;

  /// Display name of the originating apiary site.
  final String siteName;

  /// Originating ntfy topic name.
  final String topic;

  /// Prefixed alert title (`[SiteName] ...`).
  final String title;

  /// Alert message body.
  final String message;

  /// Parsed numeric ntfy priority (typically 4 or 5).
  final int priority;

  /// Local timestamp when the alert frame was processed.
  final DateTime receivedAt;

  /// Creates an [NtfyHighPriorityAlert] instance.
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

/// Singleton service managing per-site ntfy WebSocket connections, Supabase persistence,
/// secure local channel caching, and high-priority foreground alert dispatch.
class NtfyService extends ChangeNotifier {
  NtfyService._();

  /// Global singleton instance of [NtfyService].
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
  bool _inForeground = true;

  // Shared IOClient with bounded host connections and idle timeout for Supabase/ntfy HTTP calls.
  http.Client? _httpClientInstance;
  http.Client get _http {
    if (_httpClientInstance != null) return _httpClientInstance!;
    final raw = HttpClient()
      ..maxConnectionsPerHost = 2
      ..idleTimeout = const Duration(seconds: 5);
    _httpClientInstance = IOClient(raw);
    return _httpClientInstance!;
  }

  /// Closes the pooled HTTP client so idle sockets do not linger when backgrounded.
  void closeNetworkConnections() {
    final c = _httpClientInstance;
    _httpClientInstance = null;
    try {
      c?.close();
    } catch (_) {}
  }

  /// Reacts to app foreground/background transitions by tearing down or restoring network sockets.
  void onAppLifecycleChanged(bool inForeground) {
    if (_inForeground == inForeground) return;
    _inForeground = inForeground;
    if (!inForeground) {
      // Tear down HTTP pool, WebSockets, and pending reconnect timers when entering background.
      closeNetworkConnections();
      for (final id in _sockets.keys.toList()) {
        _closeChannel(id);
      }
      for (final t in _reconnectTimers.values) {
        t.cancel();
      }
      _reconnectTimers.clear();
    } else if (_initialized && !_disposed) {
      _syncConnections();
    }
  }

  /// Snapshot copy of all configured site channels.
  List<NtfySiteChannel> get channels => List<NtfySiteChannel>.from(_channels);

  /// Most recent unconsumed high-priority alert received in the foreground, if any.
  NtfyHighPriorityAlert? get latestForegroundAlert => _latestForegroundAlert;

  /// Whether a Supabase fetch/sync request is currently in progress.
  bool get isSyncing => _isSyncing;

  /// Last network or HTTP error string encountered during Supabase sync, if any.
  String? get lastError => _lastError;

  /// Returns `true` if the WebSocket for [channelId] is currently connected.
  bool isChannelConnected(String channelId) =>
      _connectedStatus[channelId] ?? false;

  /// Clears [latestForegroundAlert] after the UI has presented it to the user.
  void consumeForegroundAlert() {
    _latestForegroundAlert = null;
  }

  /// Initializes the service once: loads cached channels, connects WebSockets, and syncs Supabase.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    await _loadCachedChannels();
    _syncConnections();
    await fetchAllFromSupabase();
  }

  // Normalizes the configured Supabase base URL and strips trailing slashes.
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

  // Builds Supabase REST headers using the active user JWT when authenticated, else the anon key.
  Map<String, String> _supabaseHeaders() {
    final key = HiveRepository.instance.supabaseAnonKey.trim();
    final auth = AuthService.instance;
    final String bearer =
        (auth.isUserManagementEnabled &&
            auth.accessToken != null &&
            auth.accessToken!.trim().isNotEmpty)
        ? auth.accessToken!.trim()
        : key;
    return {
      'apikey': key,
      'Authorization': 'Bearer $bearer',
      'Content-Type': 'application/json',
      'Prefer': 'resolution=merge-duplicates,return=representation',
    };
  }

  // Loads persisted channel configurations from encrypted local storage (migrating legacy prefs).
  Future<void> _loadCachedChannels() async {
    final raw = await SecureKvStore.instance.read(
      _prefsKey,
      legacyPrefsKey: _prefsKey,
    );
    _channels
      ..clear()
      ..addAll(NtfySiteChannel.decodeList(raw));
    notifyListeners();
  }

  // Persists the current channel list into SecureKvStore and removes any legacy plaintext copy.
  Future<void> _saveCachedChannels() async {
    await SecureKvStore.instance.write(
      _prefsKey,
      NtfySiteChannel.encodeList(List<NtfySiteChannel>.from(_channels)),
      removeLegacyPrefsKey: _prefsKey,
    );
  }

  /// Pulls all site channel configurations from Supabase `ntfy_site_channels`, updates cache,
  /// and reconciles active WebSocket connections. Returns `true` on success.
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
      final res = await _http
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

  /// Inserts or updates [config] locally, reconnects if endpoint/auth/enabled changed,
  /// and upserts the record to Supabase when configured.
  Future<void> upsertChannel(NtfySiteChannel config) async {
    final idx = _channels.indexWhere((c) => c.id == config.id);
    if (idx >= 0) {
      final prev = _channels[idx];
      _channels[idx] = config;
      // Tear down the existing socket when connection parameters or enabled state changed.
      if (prev.normalizedBaseUrl != config.normalizedBaseUrl ||
          prev.topic.trim() != config.topic.trim() ||
          prev.authToken != config.authToken ||
          prev.enabled != config.enabled) {
        _closeChannel(config.id);
      }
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
        await _http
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

  /// Removes the channel matching [channelId] from local cache, closes its socket,
  /// and deletes it from Supabase when configured.
  Future<void> removeChannel(String channelId) async {
    _channels.removeWhere((c) => c.id == channelId);
    await _saveCachedChannels();
    _closeChannel(channelId);
    notifyListeners();

    final baseUrl = _cleanSupabaseUrl();
    final anonKey = HiveRepository.instance.supabaseAnonKey.trim();
    if (baseUrl.isNotEmpty && anonKey.isNotEmpty) {
      try {
        final encodedId = Uri.encodeQueryComponent(channelId);
        final uri = Uri.parse('$baseUrl/rest/v1/$_tableName?id=eq.$encodedId');
        await _http
            .delete(uri, headers: _supabaseHeaders())
            .timeout(const Duration(seconds: 6));
      } catch (e) {
        _lastError = e.toString();
      }
    }
  }

  // Reconciles open WebSocket connections with the set of currently enabled channels.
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

  // Cancels timers/subscriptions and closes the WebSocket sink for [channelId].
  void _closeChannel(String channelId) {
    _reconnectTimers.remove(channelId)?.cancel();
    _subscriptions.remove(channelId)?.cancel();
    try {
      _sockets.remove(channelId)?.sink.close();
    } catch (_) {}
    _connectedStatus[channelId] = false;
  }

  // Opens an authenticated WebSocket stream to [cfg.wsUri] with 30s keepalive pings.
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

  // Cleans up a dropped WebSocket and schedules a single 10-second delayed reconnect attempt.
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

  // Parses an incoming ntfy WebSocket JSON frame and raises an alert if priority >= minPriority.
  void _handleIncomingFrame(NtfySiteChannel cfg, dynamic rawEvent) {
    if (rawEvent == null) return;
    final text = rawEvent.toString().trim();
    if (text.isEmpty) return;

    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) return;

      // Ignore non-message frames (e.g., `open`, `keepalive`).
      final eventType = (decoded['event'] ?? '').toString();
      if (eventType != 'message') return;

      final int priority = _parsePriority(decoded['priority']);
      // Filter out low-priority messages (morning tasks / evening stats, P <= 3).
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

  // Maps numeric or string ntfy priority representations to integers 1..5 (default 3).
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

  /// Publishes a notification to [targetChannel] (or the first enabled channel if omitted).
  ///
  /// Uses a UTF-8 JSON POST body against the ntfy root endpoint rather than HTTP headers so
  /// accented Hungarian characters and emojis never trigger `FormatException`.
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
      final cleanTopic = cfg.topic
          .trim()
          .replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '');
      if (cleanTopic.isEmpty) return false;
      final cleanTitle = title.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
      // STAB-APP-03: Use JSON root POST instead of HTTP headers so Hungarian ő/ű
      // and emoji characters (🚨, ❄️) NEVER throw FormatException!
      final uri = Uri.parse(cfg.normalizedBaseUrl);
      final headers = <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
      };
      if (cfg.authToken != null && cfg.authToken!.trim().isNotEmpty) {
        headers['Authorization'] = 'Bearer ${cfg.authToken!.trim()}';
      }
      final List<String> tagList = (tags != null && tags.trim().isNotEmpty)
          ? tags
                .split(',')
                .map((t) => t.trim())
                .where((t) => t.isNotEmpty)
                .toList()
          : const <String>[];
      final payload = <String, dynamic>{
        'topic': cleanTopic,
        'title': cleanTitle,
        'message': message,
        'priority': priority,
        if (tagList.isNotEmpty) 'tags': tagList,
      };
      final resp = await _http
          .post(uri, headers: headers, body: jsonEncode(payload))
          .timeout(const Duration(seconds: 6));
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  /// Closes all active WebSocket connections, re-opens enabled channels, and refreshes from Supabase.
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

/// Opens the modal dialog for viewing, adding, editing, and syncing per-site ntfy channels.
Future<void> showNtfyChannelsPopup(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const NtfyChannelsPopupDialog(),
  );
}

/// Modal dialog widget for managing [NtfySiteChannel] configurations in [NtfyService].
class NtfyChannelsPopupDialog extends StatefulWidget {
  /// Creates an [NtfyChannelsPopupDialog].
  const NtfyChannelsPopupDialog({super.key});

  @override
  State<NtfyChannelsPopupDialog> createState() =>
      _NtfyChannelsPopupDialogState();
}

// Manages dialog state for creating, editing, deleting, and toggling ntfy site channels.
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

  // Shows a form dialog to create a new channel or edit an [existing] one, then persists changes.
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

    // Delay controller disposal until the dialog's exit animation finishes to avoid dispose-while-in-use errors.
    Future<void>.delayed(const Duration(milliseconds: 350), () {
      siteCtrl.dispose();
      serverCtrl.dispose();
      topicCtrl.dispose();
      tokenCtrl.dispose();
    });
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
