package com.writer.assistant

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings

/// 分类触感：`moyue/native` 通道 `haptic` 方法的原生实现。
///
/// Dart 侧 `AppHaptics` 为每一类交互定义了一段波形（timings + amplitudes）：
///   · Android O+ 且有振幅控制（线性马达）→ `createWaveform` 直接播放整段
///     起伏波形，包括主触、余韵、上行/下坠多拍；不同分类的节拍和强度都不同；
///   · Android O+ 无振幅控制 → 按节奏播 `createWaveform(timings)`；
///   · Android Q+ 且旧宿主没传波形 → 退回系统预设，但仍按语义分组映射；
///   · 更低版本 → 按时长/节奏退化。
///
/// 尊重系统「触摸时振动」开关：关掉直接返回 false，不绕过用户决定。
/// 返回 false 也表示无马达 / 调用失败 —— Dart 侧据此不再回退，避免重复振动。
object Haptics {
    /// 执行一次分类触感，返回是否成功下发。
    fun play(
        context: Context,
        level: String,
        timings: IntArray? = null,
        amplitudes: IntArray? = null,
    ): Boolean {
        if (!touchFeedbackEnabled(context)) return false
        val vibrator = vibratorOf(context) ?: return false
        if (!vibrator.hasVibrator()) return false
        return try {
            val validWave = timings != null && amplitudes != null &&
                timings.size >= 2 && timings.size == amplitudes.size
            val pattern = if (validWave) sanitizeTimings(timings!!) else null
            val amps = if (validWave) sanitizeAmplitudes(amplitudes!!) else null

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                when {
                    vibrator.hasAmplitudeControl() && pattern != null && amps != null -> {
                        vibrator.vibrate(VibrationEffect.createWaveform(pattern, amps, -1))
                    }
                    pattern != null -> {
                        vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1))
                    }
                    vibrator.hasAmplitudeControl() -> {
                        // 兼容旧宿主：只有 level 时按语义给基础单震。
                        val ms: Long
                        val amplitude: Int
                        when (level) {
                            "dock", "medium", "confirm", "success" -> {
                                ms = 14L
                                amplitude = 148
                            }
                            "heavy", "longPress", "warning", "error" -> {
                                ms = 24L
                                amplitude = 235
                            }
                            else -> {
                                ms = 7L
                                amplitude = 72
                            }
                        }
                        vibrator.vibrate(VibrationEffect.createOneShot(ms, amplitude))
                    }
                    else -> {
                        val effect = when (level) {
                            "tick", "light", "selection" -> VibrationEffect.EFFECT_TICK
                            "dock", "medium", "confirm" -> VibrationEffect.EFFECT_CLICK
                            "success" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                VibrationEffect.EFFECT_DOUBLE_CLICK
                            } else {
                                VibrationEffect.EFFECT_CLICK
                            }
                            "heavy", "longPress", "warning", "error" ->
                                VibrationEffect.EFFECT_HEAVY_CLICK
                            else -> VibrationEffect.EFFECT_CLICK
                        }
                        vibrator.vibrate(VibrationEffect.createPredefined(effect))
                    }
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && pattern != null) {
                vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1))
            } else {
                val ms = when (level) {
                    "dock", "medium", "confirm", "success" -> 16L
                    "heavy", "longPress", "warning", "error" -> 28L
                    else -> 9L
                }
                @Suppress("DEPRECATION")
                if (pattern != null) {
                    vibrator.vibrate(pattern, -1)
                } else {
                    @Suppress("DEPRECATION")
                    vibrator.vibrate(ms)
                }
            }
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun sanitizeTimings(src: IntArray): LongArray {
        val out = LongArray(src.size)
        for (i in src.indices) {
            val v = src[i].coerceIn(0, 2000)
            // 第 0 项是起始延时：固定 0，避免连点时叠加等待。
            out[i] = if (i == 0) 0L else v.toLong()
        }
        return out
    }

    private fun sanitizeAmplitudes(src: IntArray): IntArray {
        val out = IntArray(src.size)
        for (i in src.indices) {
            out[i] = src[i].coerceIn(0, 255)
        }
        out[0] = 0
        return out
    }

    private fun vibratorOf(context: Context): Vibrator? {
        val app = context.applicationContext
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val manager = app.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                manager?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                app.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
        } catch (e: Exception) {
            null
        }
    }

    /// 系统设置 → 声音与振动 →「触摸时振动」。
    private fun touchFeedbackEnabled(context: Context): Boolean {
        return try {
            Settings.System.getInt(
                context.contentResolver,
                Settings.System.HAPTIC_FEEDBACK_ENABLED,
                1
            ) != 0
        } catch (e: Exception) {
            true
        }
    }
}