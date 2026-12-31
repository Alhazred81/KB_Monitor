// Bottom scanner action bar displaying large, beekeeping-glove-friendly buttons
// for launching the QR camera scanner and toggling continuous NFC tag reading.

import 'package:flutter/material.dart';

/// Bottom-docked overlay row providing Camera QR and NFC scan trigger buttons.
class ScannerControls extends StatelessWidget {
  /// Optional text controller associated with manual asset ID input.
  final TextEditingController? idController;

  /// Whether an NFC scanning session is currently active.
  final bool isNfcScanning;

  /// Color animation driving the pulsing border/label while NFC scanning is active.
  final Animation<Color?> nfcColorAnim;

  /// Optional callback invoked when an ID is submitted manually.
  final ValueChanged<String>? onSubmitted;

  /// Callback invoked when the user taps the Camera QR scan button.
  final VoidCallback onCameraPressed;

  /// Callback invoked to start an NFC scan when idle.
  final VoidCallback onNfcPressed;

  /// Callback invoked to stop the active NFC scan when [isNfcScanning] is true.
  final VoidCallback onNfcStop;

  /// Creates a [ScannerControls] bar with required scan state and callbacks.
  const ScannerControls({
    super.key,
    this.idController,
    required this.isNfcScanning,
    required this.nfcColorAnim,
    this.onSubmitted,
    required this.onCameraPressed,
    required this.onNfcPressed,
    required this.onNfcStop,
  });

  /// Builds the positioned bottom row with equally sized Camera and NFC buttons.
  @override
  Widget build(BuildContext context) {
    return Positioned(
      bottom: 12,
      left: 12,
      right: 12,
      child: Row(
        children: [
          // Left half: large Camera QR scanner trigger button.
          Expanded(
            child: SizedBox(
              height: 120,
              child: ElevatedButton(
                onPressed: onCameraPressed,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xBF000000),
                  foregroundColor: Colors.amberAccent,
                  side: const BorderSide(color: Colors.amber, width: 3),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
                child: const Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.qr_code_scanner, size: 50),
                    SizedBox(height: 6),
                    Text(
                      'KAMERA',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          // Right half: animated NFC button toggling between start and stop actions.
          Expanded(
            child: SizedBox(
              height: 120,
              child: AnimatedBuilder(
                animation: nfcColorAnim,
                builder: (context, child) {
                  // Fallback to white if the color tween has not emitted a value yet.
                  Color activeColor = nfcColorAnim.value ?? Colors.white;
                  return ElevatedButton(
                    onPressed: isNfcScanning ? onNfcStop : onNfcPressed,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isNfcScanning
                          ? Colors.black
                          : const Color(0xBF000000),
                      foregroundColor: isNfcScanning
                          ? activeColor
                          : Colors.amberAccent,
                      side: BorderSide(
                        color: isNfcScanning ? activeColor : Colors.amber,
                        width: isNfcScanning ? 6 : 3,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.nfc,
                          size: 50,
                          color: isNfcScanning
                              ? activeColor
                              : Colors.amberAccent,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          isNfcScanning ? 'OLVASÁS...' : 'NFC',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.2,
                            color: isNfcScanning
                                ? activeColor
                                : Colors.amberAccent,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
