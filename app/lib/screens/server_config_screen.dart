// Server and Weather Station Configuration Screen:
// Hosts a 7-tab management interface covering system overview/weather telemetry,
// Wi-Fi/AP, sensors, GSM/SIM, IoT/cloud sync, notifications, and diagnostics.

import 'package:flutter/material.dart';

import '../services/hive_repository.dart';
import '../widgets/serverconfigform.dart';
import 'ble_pairing_screen.dart';
import 'weather_history_screen.dart';

/// Multi-tab configuration screen for the ESP32/SIM7000G server, connected
/// weather station telemetry, and BLE pairing workflow.
class ServerAndWeatherConfigScreen extends StatefulWidget {
  /// Optional tab index selected when opening this screen.
  final int initialTabIndex;

  const ServerAndWeatherConfigScreen({super.key, this.initialTabIndex = 0});

  @override
  State<ServerAndWeatherConfigScreen> createState() =>
      _ServerAndWeatherConfigScreenState();
}

/// State managing the 7-section [TabController] and the expandable weather card.
class _ServerAndWeatherConfigScreenState
    extends State<ServerAndWeatherConfigScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  bool _isWeatherExpanded = true;

  @override
  void initState() {
    super.initState();
    // Initialize the 7 configuration tabs matching the embedded web portal layout.
    _tabController = TabController(
      length: 7,
      vsync: this,
      initialIndex: widget.initialTabIndex,
    );
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF111827),
      // AppBar with BLE pairing shortcut and scrollable 7-tab navigation bar.
      appBar: AppBar(
        title: const Text('Szerver & Rendszer Konfig'),
        backgroundColor: const Color(0xFF1a1a2e),
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Bluetooth Párosítás (Mágnes + QR)',
            icon: const Icon(Icons.qr_code_scanner, color: Colors.tealAccent),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => const BlePairingScreen(),
                ),
              );
            },
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          isScrollable:
              true, // Allow horizontal scrolling so all 7 tab labels remain readable.
          indicatorColor: const Color(0xFF10b981),
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white60,
          tabs: const [
            Tab(icon: Icon(Icons.dashboard), text: 'Áttekintés'),
            Tab(icon: Icon(Icons.wifi), text: 'Wi-Fi & AP'),
            Tab(icon: Icon(Icons.sensors), text: 'Szenzorok'),
            Tab(icon: Icon(Icons.cell_tower), text: 'GSM & SIM'),
            Tab(icon: Icon(Icons.cloud_sync), text: 'IoT / Felhő'),
            Tab(icon: Icon(Icons.notifications), text: 'Jelentések'),
            Tab(icon: Icon(Icons.bug_report), text: 'Diagnosztika'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          // ─── Tab 1: System Overview & Weather Station Telemetry ───
          ListView(
            padding: const EdgeInsets.all(16.0),
            children: [
              // Server connectivity & live Supabase sync status card.
              Card(
                color: const Color(0xFF1f2937),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Szerver Státusz',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Divider(color: Colors.grey),
                      const ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.circle,
                          color: Colors.green,
                          size: 12,
                        ),
                        title: Text(
                          'Modem & Adatkapcsolat',
                          style: TextStyle(color: Colors.white70),
                        ),
                        trailing: Text(
                          'Aktív (SIM7000G)',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      ListenableBuilder(
                        listenable: HiveRepository.instance,
                        builder: (context, _) {
                          final bool isOnline =
                              HiveRepository.instance.isOnline;
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.circle,
                              color: isOnline ? Colors.green : Colors.red,
                              size: 12,
                            ),
                            title: const Text(
                              'Supabase Szinkronizáció',
                              style: TextStyle(color: Colors.white70),
                            ),
                            trailing: Text(
                              isOnline
                                  ? 'Kapcsolódva (Zöld)'
                                  : 'Nincs kapcsolat (Piros)',
                              style: TextStyle(
                                color: isOnline
                                    ? Colors.greenAccent
                                    : Colors.redAccent,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Collapsible weather station telemetry card with history & settings shortcuts.
              GestureDetector(
                onTap: () {
                  setState(() {
                    _isWeatherExpanded = !_isWeatherExpanded;
                  });
                },
                child: Card(
                  color: const Color(0xFF1f2937),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Row(
                              children: [
                                Icon(
                                  Icons.cloud_queue,
                                  color: Colors.blueAccent,
                                ),
                                SizedBox(width: 8),
                                Text(
                                  'Időjárás-állomás',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                            Icon(
                              _isWeatherExpanded
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              color: Colors.white70,
                            ),
                          ],
                        ),
                        if (_isWeatherExpanded) ...[
                          const Divider(color: Colors.grey, height: 24),
                          const Text(
                            'Aktuális Szenzoradatok:',
                            style: TextStyle(color: Colors.grey, fontSize: 12),
                          ),
                          const SizedBox(height: 8),
                          _buildSensorRow(
                            Icons.thermostat,
                            'Hőmérséklet',
                            '28.1 °C',
                            Colors.orange,
                          ),
                          _buildSensorRow(
                            Icons.water_drop,
                            'Páratartalom',
                            '55 %',
                            Colors.blue,
                          ),
                          _buildSensorRow(
                            Icons.speed,
                            'Légnyomás',
                            '1013.2 hPa',
                            Colors.purple,
                          ),
                          _buildSensorRow(
                            Icons.air,
                            'Szélsebesség & Irány',
                            '14 km/h (ÉNY)',
                            Colors.tealAccent,
                          ),
                          _buildSensorRow(
                            Icons.wb_sunny,
                            'UV Index / Fény',
                            'UVI 2.4 | 4500 lx',
                            Colors.amber,
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.amber,
                                foregroundColor: Colors.black,
                              ),
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => WeatherHistoryScreen(
                                      repository: HiveRepository.instance,
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.timeline_rounded),
                              label: const Text(
                                'Időjárás History (Ma / Tegnap / Heti)',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF3b82f6),
                              ),
                              onPressed: () => _tabController.animateTo(
                                2,
                              ), // Jump directly to the Sensors configuration tab.
                              icon: const Icon(
                                Icons.settings_applications,
                                color: Colors.white,
                              ),
                              label: const Text(
                                'Szenzor Beállítások Szerkesztése',
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),

          // ─── Tab 2: Wi-Fi & Access Point Settings ───
          const ServerConfigForm(section: 'wifi'),

          // ─── Tab 3: Sensors & RS485 Bus ───
          const ServerConfigForm(section: 'sensors'),

          // ─── Tab 4: GSM & SIM Modem Settings ───
          const ServerConfigForm(section: 'gsm'),

          // ─── Tab 5: IoT & Supabase Cloud Sync ───
          const ServerConfigForm(section: 'iot'),

          // ─── Tab 6: Reports & ntfy Notifications ───
          const ServerConfigForm(section: 'reports'),

          // ─── Tab 7: Diagnostics & System Logs ───
          const ServerConfigForm(section: 'diag'),
        ],
      ),
    );
  }

  /// Builds a single key-value telemetry row with a colored leading icon.
  Widget _buildSensorRow(
    IconData icon,
    String label,
    String value,
    Color color,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Text(label, style: const TextStyle(color: Colors.white70)),
            ],
          ),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
