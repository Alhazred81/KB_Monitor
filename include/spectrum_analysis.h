/**
 * @file spectrum_analysis.h
 * @brief I2S acoustic capture, 8-band FFT spectral analysis, and zero-crossing rate computation (`ROLE_MONITOR`).
 *
 * Samples dual-channel I2S MEMS microphone audio, auto-calibrates which channel corresponds
 * to the internal hive microphone on first run, and allocates FFT working buffers on the heap
 * only during active measurement to conserve static RAM across deep-sleep wakes.
 */
//spectrum_analysis.h

#pragma once
#include <Arduino.h>
#include "config.h"

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR

/**
 * @brief Most recently computed 8-band acoustic magnitudes (dB-scaled) for bands up to
 *        100, 200, 300, 400, 500, 1000, 3000, and >3000 Hz.
 */
extern double currentBands[8];

/**
 * @brief Zero-crossing count across the active microphone sample frame (`FFT_SAMPLES`).
 */
extern double currentZCR; 

/**
 * @brief Installs and configures the I2S driver and GPIO pins (`I2S_PORT`) for 32-bit stereo RX capture.
 */
void initSpecAna();

/**
 * @brief Captures `FFT_SAMPLES` stereo samples via I2S, auto-selects the internal mic channel if
 *        uncalibrated, and updates `currentBands` and `currentZCR`.
 */
void updateSpecAna();

#endif // ROLE_MONITOR