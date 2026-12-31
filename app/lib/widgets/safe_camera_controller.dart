// Safe extension helpers around `MobileScannerController` for glove-friendly
// field operation and external USB / multi-camera environments.

import 'package:flutter/foundation.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Safe [MobileScannerController] extensions tailored for beekeeping-glove
/// operation and external USB cameras without throwing on invalid states.
extension SafeMobileScannerController on MobileScannerController {
  /// Safely switches between available cameras without throwing if the
  /// controller is uninitialized, already starting, or using an external camera.
  Future<void> safeSwitchCamera() async {
    try {
      // 1. Guard against concurrent restarts while a camera start is in progress.
      if (value.isStarting) {
        return;
      }

      // 2. Initialize/start the camera if it is not yet initialized or running.
      if (!value.isInitialized || !value.isRunning) {
        await start();
        return;
      }

      // 3. Nothing to switch to when zero or only one camera is available.
      if (value.availableCameras != null && value.availableCameras! < 2) {
        return;
      }

      // 4. Toggle between front and back cameras, or restart unknown/external USB cameras.
      if (value.cameraDirection == CameraFacing.front) {
        await stop();
        await start(cameraDirection: CameraFacing.back);
      } else if (value.cameraDirection == CameraFacing.back) {
        await stop();
        await start(cameraDirection: CameraFacing.front);
      } else {
        // Unknown or external USB camera: attempt a clean stop/start cycle.
        try {
          await stop();
          await start();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('Kamera váltás hiba: $e');
    }
  }

  /// Safely toggles the camera torch/flash only when the controller is
  /// initialized, actively running, and not mid-startup.
  Future<void> safeToggleTorch() async {
    try {
      if (value.isInitialized && value.isRunning && !value.isStarting) {
        await toggleTorch();
      }
    } catch (e) {
      debugPrint('Vaku hiba: $e');
    }
  }
}
