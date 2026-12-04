package com.example.app

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.BluetoothLeAdvertiser
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private val alarmChannelName = "hive_monitor/alarm"
    private val bleBeaconChannelName = "hive_monitor/ble_beacon"
    private val reqCodeBleAdvertise = 4901

    private val mainHandler = Handler(Looper.getMainLooper())
    private var isSirenRunning = false
    private var toneGenerator: ToneGenerator? = null
    private var savedAlarmVolume: Int? = null

    // BLE "Főni / Segítő" háttérhirdető állapotok
    private var bleAdvertiser: BluetoothLeAdvertiser? = null
    private var activeAdvCallback: AdvertiseCallback? = null
    private var isBleAdvertising = false
    private var lastBleAdvError: String? = null
    private var pendingPayloadAfterPerm: ByteArray? = null
    private var pendingManufIdAfterPerm: Int = 0xBEE5

    private val sirenRunnable = object : Runnable {
        override fun run() {
            if (!isSirenRunning) return
            try {
                if (toneGenerator == null) {
                    toneGenerator = ToneGenerator(AudioManager.STREAM_ALARM, 100)
                }
                toneGenerator?.startTone(ToneGenerator.TONE_CDMA_EMERGENCY_RINGBACK, 430)
                pulseVibration(380)
            } catch (_: Exception) {
            }
            if (isSirenRunning) {
                mainHandler.postDelayed(this, 650)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, alarmChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startAlarm" -> {
                        startAlarmStreamOverrideMute()
                        result.success(true)
                    }
                    "stopAlarm" -> {
                        stopAlarmStream()
                        result.success(true)
                    }
                    "playOnce" -> {
                        playSingleAlertTone()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, bleBeaconChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startAdvertising" -> {
                        val manufId = call.argument<Int>("manufacturerId") ?: 0xBEE5
                        val rawBytes = call.argument<ByteArray>("payload")
                        val bytes: ByteArray? = rawBytes ?: run {
                            val intList = call.argument<List<Int>>("payload")
                            intList?.map { it.toByte() }?.toByteArray()
                        }
                        if (bytes == null || bytes.isEmpty()) {
                            result.success(mapOf("ok" to false, "error" to "empty_payload"))
                            return@setMethodCallHandler
                        }
                        val ok = startBossBleAdvertising(manufId, bytes)
                        result.success(
                            mapOf(
                                "ok" to ok,
                                "advertising" to isBleAdvertising,
                                "error" to lastBleAdvError
                            )
                        )
                    }
                    "stopAdvertising" -> {
                        stopBossBleAdvertising()
                        result.success(true)
                    }
                    "getBeaconState" -> {
                        val bm = getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
                        val adapter: BluetoothAdapter? = bm?.adapter
                        val btEnabled = adapter?.isEnabled == true
                        val advSupported = adapter?.isMultipleAdvertisementSupported == true
                        result.success(
                            mapOf(
                                "supported" to advSupported,
                                "bluetoothEnabled" to btEnabled,
                                "advertising" to isBleAdvertising,
                                "error" to lastBleAdvError
                            )
                        )
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun hasBleAdvertisePermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val advOk = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.BLUETOOTH_ADVERTISE
        ) == PackageManager.PERMISSION_GRANTED
        val connOk = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.BLUETOOTH_CONNECT
        ) == PackageManager.PERMISSION_GRANTED
        return advOk && connOk
    }

    private fun startBossBleAdvertising(manufacturerId: Int, payload: ByteArray): Boolean {
        try {
            if (!hasBleAdvertisePermission()) {
                pendingPayloadAfterPerm = payload
                pendingManufIdAfterPerm = manufacturerId
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    ActivityCompat.requestPermissions(
                        this,
                        arrayOf(
                            Manifest.permission.BLUETOOTH_ADVERTISE,
                            Manifest.permission.BLUETOOTH_CONNECT
                        ),
                        reqCodeBleAdvertise
                    )
                }
                lastBleAdvError = "permission_requested"
                return false
            }

            val bm = getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val adapter = bm?.adapter
            if (adapter == null || !adapter.isEnabled) {
                lastBleAdvError = "bluetooth_disabled"
                isBleAdvertising = false
                return false
            }

            val advertiser = adapter.bluetoothLeAdvertiser
            if (advertiser == null) {
                lastBleAdvError = "advertiser_unavailable"
                isBleAdvertising = false
                return false
            }

            stopBossBleAdvertising()
            bleAdvertiser = advertiser

            val settings = AdvertiseSettings.Builder()
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
                .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
                .setConnectable(false)
                .setTimeout(0)
                .build()

            val data = AdvertiseData.Builder()
                .setIncludeDeviceName(false)
                .setIncludeTxPowerLevel(false)
                .addManufacturerData(manufacturerId, payload)
                .build()

            val cb = object : AdvertiseCallback() {
                override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {
                    isBleAdvertising = true
                    lastBleAdvError = null
                }

                override fun onStartFailure(errorCode: Int) {
                    isBleAdvertising = false
                    lastBleAdvError = "adv_fail_$errorCode"
                }
            }

            activeAdvCallback = cb
            advertiser.startAdvertising(settings, data, cb)
            isBleAdvertising = true
            lastBleAdvError = null
            return true
        } catch (se: SecurityException) {
            isBleAdvertising = false
            lastBleAdvError = "security_${se.message}"
            return false
        } catch (e: Exception) {
            isBleAdvertising = false
            lastBleAdvError = e.message ?: "unknown_adv_error"
            return false
        }
    }

    private fun stopBossBleAdvertising() {
        try {
            val cb = activeAdvCallback
            if (cb != null) {
                bleAdvertiser?.stopAdvertising(cb)
            }
        } catch (_: Exception) {
        } finally {
            activeAdvCallback = null
            isBleAdvertising = false
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == reqCodeBleAdvertise) {
            val pending = pendingPayloadAfterPerm
            pendingPayloadAfterPerm = null
            if (pending != null && grantResults.isNotEmpty() &&
                grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            ) {
                startBossBleAdvertising(pendingManufIdAfterPerm, pending)
            }
        }
    }

    private fun startAlarmStreamOverrideMute() {
        try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (audioManager != null) {
                val currentVol = audioManager.getStreamVolume(AudioManager.STREAM_ALARM)
                val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_ALARM)
                if (savedAlarmVolume == null) {
                    savedAlarmVolume = currentVol
                }
                if (maxVol > 0 && currentVol < maxVol) {
                    audioManager.setStreamVolume(AudioManager.STREAM_ALARM, maxVol, 0)
                }
            }
        } catch (_: Exception) {
        }

        if (!isSirenRunning) {
            isSirenRunning = true
            mainHandler.removeCallbacks(sirenRunnable)
            mainHandler.post(sirenRunnable)
        }
    }

    private fun stopAlarmStream() {
        isSirenRunning = false
        mainHandler.removeCallbacks(sirenRunnable)
        try {
            toneGenerator?.stopTone()
            toneGenerator?.release()
        } catch (_: Exception) {
        }
        toneGenerator = null

        try {
            getVibratorInstance()?.cancel()
        } catch (_: Exception) {
        }

        val prevVol = savedAlarmVolume
        savedAlarmVolume = null
        if (prevVol != null) {
            try {
                val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                audioManager?.setStreamVolume(AudioManager.STREAM_ALARM, prevVol, 0)
            } catch (_: Exception) {
            }
        }
    }

    private fun playSingleAlertTone() {
        try {
            val singleTone = ToneGenerator(AudioManager.STREAM_ALARM, 90)
            singleTone.startTone(ToneGenerator.TONE_PROP_ACK, 260)
            pulseVibration(180)
            mainHandler.postDelayed({
                try {
                    singleTone.release()
                } catch (_: Exception) {
                }
            }, 400)
        } catch (_: Exception) {
        }
    }

    private fun getVibratorInstance(): Vibrator? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val vm = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
            vm?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
    }

    private fun pulseVibration(durationMs: Long) {
        try {
            val vibrator = getVibratorInstance() ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator.vibrate(
                    VibrationEffect.createOneShot(durationMs, VibrationEffect.DEFAULT_AMPLITUDE)
                )
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(durationMs)
            }
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        stopAlarmStream()
        stopBossBleAdvertising()
        super.onDestroy()
    }
}
