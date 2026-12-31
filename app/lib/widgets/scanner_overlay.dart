// Full-screen QR/barcode camera scanner overlay with input validation,
// glove-friendly camera switching, torch control, and back/right-click close.

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../services/scan_input_validator.dart';
import 'safe_camera_controller.dart';
export 'safe_camera_controller.dart';

/// Full-screen camera scanner overlay widget for reading hive and asset codes.
class ScannerOverlay extends StatefulWidget {
  /// Controller driving the underlying [MobileScanner] preview and hardware.
  final MobileScannerController cameraController;

  /// Callback invoked once with the sanitized code when a valid barcode is detected.
  final Function(String code) onDetect;

  /// Callback invoked when the user closes or cancels the scanner overlay.
  final VoidCallback onClose;

  /// Creates a [ScannerOverlay] bound to [cameraController].
  const ScannerOverlay({
    super.key,
    required this.cameraController,
    required this.onDetect,
    required this.onClose,
  });

  @override
  State<ScannerOverlay> createState() => _ScannerOverlayState();
}

// State managing torch indicator state and single-shot detection deduplication.
class _ScannerOverlayState extends State<ScannerOverlay> {
  // Tracks local torch toggle state for icon styling.
  bool _isTorchOn = false;
  // Prevents duplicate onDetect callbacks while frames continue arriving.
  bool _hasDetected = false;

  @override
  Widget build(BuildContext context) {
    // Intercept hardware/system back navigation so the overlay closes cleanly via onClose.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          widget.onClose();
        }
      },
      // Allow desktop/mouse secondary click anywhere on the overlay to dismiss it.
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTap: widget.onClose,
        child: Stack(
          children: [
        // Live camera feed with error fallback and validated barcode handling.
        MobileScanner(
          controller: widget.cameraController,
          errorBuilder: (context, error) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.videocam_off, color: Colors.amberAccent, size: 52),
                  const SizedBox(height: 12),
                  const Text(
                    'Nem érhető el a kamerakép',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Hiba: ${error.errorCode}',
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                      minimumSize: const Size(180, 48),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.cameraswitch, size: 24),
                    label: const Text('Kamera váltása', style: TextStyle(fontWeight: FontWeight.bold)),
                    onPressed: () => widget.cameraController.safeSwitchCamera(),
                  ),
                ],
              ),
            );
          },
          onDetect: (capture) {
            // Ignore subsequent frames after a valid code has already been accepted.
            if (_hasDetected) return;
            final List<Barcode> barcodes = capture.barcodes;
            for (final barcode in barcodes) {
              final raw = barcode.rawValue;
              if (raw != null && raw.isNotEmpty) {
                // Sanitize and enforce security/format rules before accepting the scan.
                final check = ScanInputValidator.validateAssetCode(raw);
                if (!check.isValid) {
                  // Rate-limit rejection SnackBars so continuous camera frames do not flood UI.
                  if (mounted && ScanInputValidator.canShowRejectionFeedback()) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          'Biztonsági szűrő: ${check.errorReason ?? 'Érvénytelen QR-kód'}',
                        ),
                        backgroundColor: Colors.red.shade900,
                      ),
                    );
                  }
                  continue;
                }
                _hasDetected = true;
                widget.onDetect(check.sanitizedValue);
                break;
              }
            }
          },
        ),
        // Semi-transparent dimming backdrop over the live preview.
        Container(
          decoration: BoxDecoration(color: Colors.black.withAlpha(100)),
        ),
        // Top control bar: torch toggle, glove-friendly camera switcher, and close button.
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // Flashlight / torch toggle button.
                IconButton(
                  onPressed: () async {
                    await widget.cameraController.safeToggleTorch();
                    if (mounted) {
                      setState(() {
                        _isTorchOn = !_isTorchOn;
                      });
                    }
                  },
                  icon: Icon(
                    _isTorchOn ? Icons.flash_on : Icons.flash_off,
                    color: _isTorchOn ? Colors.amberAccent : Colors.white,
                    size: 30,
                  ),
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black87,
                    padding: const EdgeInsets.all(12),
                  ),
                ),

                // Oversized beekeeping-glove-friendly camera switch button.
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.black87,
                    foregroundColor: Colors.amberAccent,
                    side: const BorderSide(color: Colors.amberAccent, width: 2),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    minimumSize: const Size(150, 52),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    elevation: 6,
                  ),
                  onPressed: () => widget.cameraController.safeSwitchCamera(),
                  icon: const Icon(Icons.cameraswitch, size: 26, color: Colors.amberAccent),
                  label: const Text(
                    'Kamera váltás',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),

                // Close / cancel overlay button.
                IconButton(
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close, color: Colors.white, size: 30),
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black87,
                    padding: const EdgeInsets.all(12),
                  ),
                ),
              ],
            ),
          ),
        ),
        // Centered viewfinder target box guiding QR alignment.
        Center(
          child: Container(
            width: 250,
            height: 250,
            decoration: BoxDecoration(
              border: Border.all(color: Colors.amberAccent, width: 3),
              borderRadius: BorderRadius.circular(16),
            ),
          ),
        ),
          ],
        ),
      ),
    );
  }
}
