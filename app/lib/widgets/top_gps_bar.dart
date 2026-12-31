// Top-docked GPS and compass status overlay bar displaying location fix
// status, magnetic heading (or figure-8 calibration warning), and refresh.

import 'package:flutter/material.dart';

/// Top overlay status bar showing GPS fix status, compass heading, and refresh trigger.
class TopGpsBar extends StatelessWidget {
  /// Whether a valid GPS position fix is currently available.
  final bool hasGpsFix;

  /// Whether the compass requires calibration (triggers flashing red warning).
  final bool isRedFlashing;

  /// Opacity animation driving the flashing warning icon when [isRedFlashing] is true.
  final Animation<double> redOpacityAnim;

  /// Accent color reflecting compass accuracy/health for borders and text.
  final Color compassColor;

  /// Primary GPS/location status message displayed on the top line.
  final String statusMessage;

  /// Formatted compass heading text shown when calibration is healthy.
  final String headingText;

  /// Callback invoked when the user taps the manual GPS/compass refresh button.
  final VoidCallback onRefresh;

  /// Creates a [TopGpsBar] with the current navigation and calibration state.
  const TopGpsBar({
    super.key,
    required this.hasGpsFix,
    required this.isRedFlashing,
    required this.redOpacityAnim,
    required this.compassColor,
    required this.statusMessage,
    required this.headingText,
    required this.onRefresh,
  });

  /// Builds the positioned top banner with status icon, text column, and refresh button.
  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 12,
      left: 12,
      right: 12,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xB3000000),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: compassColor, width: 2),
        ),
        child: Row(
          children: [
            // Show flashing warning icon if compass needs calibration, else steady compass icon.
            isRedFlashing
                ? FadeTransition(
                    opacity: redOpacityAnim,
                    child: const Icon(
                      Icons.warning_amber_rounded,
                      color: Colors.redAccent,
                      size: 30,
                    ),
                  )
                : Icon(Icons.explore, color: compassColor, size: 30),
            const SizedBox(width: 10),
            // Primary GPS status text and secondary heading / figure-8 calibration prompt.
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    statusMessage,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    isRedFlashing
                        ? '⚠️ Pontatlan irány: Nyolcasolj!'
                        : 'Irány: $headingText',
                    style: TextStyle(
                      color: compassColor,
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ),
            // Manual location/sensor refresh button (48x48 touch target).
            SizedBox(
              width: 48,
              height: 48,
              child: IconButton(
                icon: const Icon(Icons.refresh, color: Colors.amber, size: 30),
                onPressed: onRefresh,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
