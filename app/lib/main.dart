// Application entry point for the Apiary Hive Monitor & Server Flutter app.
// Configures global image cache limits for OpenStreetMap tiles and launches
// the authentication-gated map and scanner workspace.

import 'package:flutter/material.dart';

import 'screens/auth_gate_screen.dart';
import 'screens/map_screen.dart';

/// Initializes Flutter bindings, caps the image cache to prevent memory leaks
/// when panning/zooming OpenStreetMap tiles, and starts [HiveMonitorApp].
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Cap image cache size for OpenStreetMap tiles and frame photos to avoid OOM/leaks.
  PaintingBinding.instance.imageCache.maximumSize = 100;
  PaintingBinding.instance.imageCache.maximumSizeBytes =
      30 * 1024 * 1024; // 30 MB
  runApp(const HiveMonitorApp());
}

/// Root widget configuring the dark application theme and auth-gated home route.
class HiveMonitorApp extends StatelessWidget {
  /// Creates the root [HiveMonitorApp] widget.
  const HiveMonitorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Kaptármonitor & Szerver',
      theme: ThemeData(
        brightness: Brightness.dark,
        primarySwatch: Colors.blue,
        scaffoldBackgroundColor: const Color(0xFF111827),
      ),
      // Gate access to the live apiary map and scanner behind authentication.
      home: const AuthGateScreen(
        child: Scaffold(body: SafeArea(child: MapAndScannerScreen())),
      ),
    );
  }
}
