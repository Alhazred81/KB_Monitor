/**
 * @file spectrum_analysis.cpp
 * @brief Audio spectrum analysis and automatic microphone channel calibration for hive monitors.
 *
 * Captures stereo 32-bit I2S audio from MEMS microphones (e.g., INMP441), performs
 * DC removal, Zero-Crossing Rate (ZCR) calculation, Hamming windowing, and FFT
 * binning into 8 acoustic frequency bands. Dynamically allocates FFT working buffers
 * only during measurement to conserve static RAM across deep-sleep wakeups.
 */

#include "config.h"

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR

#include "spectrum_analysis.h"
#include <driver/i2s.h>
#include <arduinoFFT.h>

/// Latest computed sound levels (dB) across the 8 frequency bands.
double currentBands[8] = {0};
/// Latest computed Zero-Crossing Rate (ZCR) over the sampled frame.
double currentZCR = 0;

// RES-FW-05: The 20.5 KB FFT working buffers are NOT allocated permanently in static .bss RAM
// on every wakeup; instead, they are allocated on the heap strictly during active audio
// measurement (updateSpecAna) and freed immediately afterward.
bool micCalibrated = false;
int internalMicChannel = 0; // 0 = Left channel, 1 = Right channel

/**
 * @brief Initializes the ESP32 I2S peripheral in master RX stereo mode for MEMS microphone input.
 */
void initSpecAna() {
    // Configure 32-bit stereo I2S reception using DMA buffers sized to FFT_SAMPLES.
    const i2s_config_t i2s_config = {
        .mode = i2s_mode_t(I2S_MODE_MASTER | I2S_MODE_RX),
        .sample_rate = (uint32_t)FFT_SAMPLING_FREQ,
        .bits_per_sample = I2S_BITS_PER_SAMPLE_32BIT,
        .channel_format = I2S_CHANNEL_FMT_RIGHT_LEFT, 
        .communication_format = i2s_comm_format_t(I2S_COMM_FORMAT_STAND_I2S),
        .intr_alloc_flags = ESP_INTR_FLAG_LEVEL1,
        .dma_buf_count = 4,
        .dma_buf_len = FFT_SAMPLES,
        .use_apll = false,
        .tx_desc_auto_clear = false,
        .fixed_mclk = 0
    };

    // Map I2S clock, word-select, and data-in pins (preferring INMP-specific defines if present).
    const i2s_pin_config_t pin_config = {
    #ifdef PIN_INMP_SCK
        .bck_io_num = PIN_INMP_SCK,
        .ws_io_num = PIN_INMP_WS,
        .data_out_num = I2S_PIN_NO_CHANGE,
        .data_in_num = PIN_INMP_SD
    #else
        .bck_io_num = I2S_SCK_PIN,
        .ws_io_num = I2S_WS_PIN,
        .data_out_num = I2S_PIN_NO_CHANGE,
        .data_in_num = I2S_SD_PIN
    #endif
    };

    i2s_driver_install(I2S_PORT, &i2s_config, 0, NULL);
    i2s_set_pin(I2S_PORT, &pin_config);
}

/**
 * @brief Runs FFT spectral binning and optional ZCR calculation on a single mono audio channel.
 *
 * @param inputChannel Pointer to FFT_SAMPLES raw sample values for one channel.
 * @param outputBands  Destination array of 8 doubles receiving calibrated dB levels per band.
 * @param outputZCR    Optional pointer to store the Zero-Crossing Rate count (may be nullptr).
 */
void processChannelFFT(double* inputChannel, double* outputBands, double* outputZCR = nullptr) {
    // Allocate temporary real/imaginary FFT buffers on the heap to avoid permanent .bss bloat.
    double* vReal = static_cast<double*>(malloc(sizeof(double) * FFT_SAMPLES));
    double* vImag = static_cast<double*>(malloc(sizeof(double) * FFT_SAMPLES));
    if (!vReal || !vImag) {
        free(vReal);
        free(vImag);
        return;
    }
    arduinoFFT FFT(vReal, vImag, FFT_SAMPLES, FFT_SAMPLING_FREQ);

    // Copy samples and compute the DC mean so it can be subtracted before ZCR and FFT.
    double mean = 0;
    for (uint16_t i = 0; i < FFT_SAMPLES; i++) {
        vReal[i] = inputChannel[i];
        vImag[i] = 0.0;
        mean += vReal[i];
    }
    mean /= FFT_SAMPLES;

    for (uint16_t i = 0; i < FFT_SAMPLES; i++) {
        vReal[i] -= mean;
    }

    // Count sign transitions across the DC-centered signal to measure Zero-Crossing Rate.
    int zcrCount = 0;
    for (uint16_t i = 1; i < FFT_SAMPLES; i++) {
        if ((vReal[i] > 0 && vReal[i-1] <= 0) || (vReal[i] < 0 && vReal[i-1] >= 0)) {
            zcrCount++;
        }
    }
    
    if (outputZCR != nullptr) {
        *outputZCR = (double)zcrCount;
    }

    // Apply Hamming windowing, compute forward FFT, and convert complex bins to magnitudes.
    FFT.Windowing(FFT_WIN_TYP_HAMMING, FFT_FORWARD);
    FFT.Compute(FFT_FORWARD);
    FFT.ComplexToMagnitude();

    int binCounts[8] = {0};
    for (int i = 0; i < 8; i++) {
        outputBands[i] = 0;
    }

    // Aggregate FFT magnitude bins (skipping DC/sub-fundamental bins 0..1) into 8 frequency bands.
    for (uint16_t i = 2; i < (FFT_SAMPLES / 2); i++) {
        double freq = (i * 1.0 * FFT_SAMPLING_FREQ) / FFT_SAMPLES;
        double magnitude = vReal[i] / (FFT_SAMPLES / 2.0); 

        int bandIndex = 0;
        if (freq <= 100) bandIndex = 0;
        else if (freq <= 200) bandIndex = 1;
        else if (freq <= 300) bandIndex = 2;
        else if (freq <= 400) bandIndex = 3;
        else if (freq <= 500) bandIndex = 4;
        else if (freq <= 1000) bandIndex = 5;
        else if (freq <= 3000) bandIndex = 6; 
        else bandIndex = 7; 

        outputBands[bandIndex] += magnitude;
        binCounts[bandIndex]++;
    }

    // Average each band's magnitude, apply logarithmic dB scaling, and clamp negative values to 0.
    const float CALIBRATION_OFFSET = 30.0; 
    for (int i = 0; i < 8; i++) {
        if (binCounts[i] > 0) {
            outputBands[i] /= binCounts[i];
        }
        if (outputBands[i] < 1.0) outputBands[i] = 1.0; 
        outputBands[i] = 20.0 * log10(outputBands[i]) - CALIBRATION_OFFSET;
        if (outputBands[i] < 0) outputBands[i] = 0;
    }
    free(vReal);
    free(vImag);
}

/**
 * @brief Reads a stereo I2S audio frame, auto-calibrates the internal microphone channel on
 *        first run, and updates `currentBands` and `currentZCR`.
 */
void updateSpecAna() {
    size_t bytesIn = 0;

    // Dynamically allocate interleaved I2S DMA buffer and separate L/R sample arrays.
    int32_t* sampleBuffer = static_cast<int32_t*>(malloc(sizeof(int32_t) * FFT_SAMPLES * 2));
    double* leftChannel = static_cast<double*>(malloc(sizeof(double) * FFT_SAMPLES));
    double* rightChannel = static_cast<double*>(malloc(sizeof(double) * FFT_SAMPLES));
    if (!sampleBuffer || !leftChannel || !rightChannel) {
        free(sampleBuffer);
        free(leftChannel);
        free(rightChannel);
        return;
    }

    // Capture one interleaved stereo frame from the I2S DMA driver (350 ms timeout).
    esp_err_t readErr = i2s_read(I2S_PORT, sampleBuffer, sizeof(int32_t) * FFT_SAMPLES * 2, &bytesIn, pdMS_TO_TICKS(350));
    if (readErr != ESP_OK || bytesIn == 0) {
        free(sampleBuffer);
        free(leftChannel);
        free(rightChannel);
        return;
    }

    // De-interleave stereo 32-bit slots and right-shift by 8 to extract signed 24-bit samples.
    for (uint16_t i = 0; i < FFT_SAMPLES; i++) {
        leftChannel[i] = (double)(sampleBuffer[i * 2] >> 8);
        rightChannel[i] = (double)(sampleBuffer[i * 2 + 1] >> 8);
    }

    // One-time auto-calibration: determine which channel corresponds to the internal hive mic.
    if (!micCalibrated) {
        double leftBands[8], rightBands[8];
        processChannelFFT(leftChannel, leftBands);
        processChannelFFT(rightChannel, rightBands);

        // Sum low-frequency hive buzz energy (<= 300 Hz, bands 0..2) on both channels.
        double leftEnergy = leftBands[0] + leftBands[1] + leftBands[2];
        double rightEnergy = rightBands[0] + rightBands[1] + rightBands[2];

        Serial.printf("Kalibracio - Bal energia: %.1f, Jobb energia: %.1f\n", leftEnergy, rightEnergy);

        if (leftEnergy < 5.0 && rightEnergy > 5.0) {
            internalMicChannel = 1; 
            Serial.println("Csak jobb mikrofon (L/R=3.3V) detektalva.");
        } 
        else if (rightEnergy < 5.0 && leftEnergy > 5.0) {
            internalMicChannel = 0; 
            Serial.println("Csak bal mikrofon (L/R=GND) detektalva.");
        } 
        else if (leftEnergy < 5.0 && rightEnergy < 5.0) {
            internalMicChannel = 0;
            Serial.println("Hiba: Egyik mikrofon sem ad jelet!");
        }
        else {
            // Dual microphones present: the internal hive mic has relatively less high-frequency
            // ambient noise (>1 kHz) compared to low-frequency hive resonance than the external mic.
            double leftIndex = (leftBands[6] + leftBands[7]) / (leftEnergy + 0.1);
            double rightIndex = (rightBands[6] + rightBands[7]) / (rightEnergy + 0.1);

            if (leftIndex < rightIndex) {
                internalMicChannel = 0;
                Serial.println("Ket mikrofon: Bal csatorna a belso.");
            } else {
                internalMicChannel = 1;
                Serial.println("Ket mikrofon: Jobb csatorna a belso.");
            }
        }
        micCalibrated = true;
    }

    // Analyze the calibrated internal channel and update global telemetry outputs.
    if (internalMicChannel == 0) {
        processChannelFFT(leftChannel, currentBands, &currentZCR);
    } else {
        processChannelFFT(rightChannel, currentBands, &currentZCR);
    }
    free(sampleBuffer);
    free(leftChannel);
    free(rightChannel);
}

#endif // ROLE_MONITOR