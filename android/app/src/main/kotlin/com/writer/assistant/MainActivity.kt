package com.writer.assistant

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import android.view.KeyEvent
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

/// 继承 [AudioServiceActivity] 而不是 FlutterActivity：
/// audio_service 需要在 Activity 重建时复用同一个 FlutterEngine，
/// 否则前台服务里的 handler 会和界面里的 engine 不一致，通知栏按钮点了没反应。
class MainActivity : AudioServiceActivity() {

    private val channelName = "moyue/native"
    private val ttsChannelName = "moyue/tts"
    private val pdfChannelName = "moyue/pdf"

    private var ttsChannel: MethodChannel? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var pendingInit: MethodChannel.Result? = null

    // ---------------- 应用内 PDF 渲染（PdfRenderer，系统 AOSP 实现） ----------------
    private var pdfFd: ParcelFileDescriptor? = null
    private var pdfRenderer: PdfRenderer? = null
    private var pdfPath: String? = null
    private var pdfPageWidth = 0f
    private var pdfPageHeight = 0f
    private var pdfSession = 0
    private val pdfExec = Executors.newSingleThreadExecutor()

    private var pendingPick: MethodChannel.Result? = null
    private val pickRequest = 4711

    /// 「其他应用打开 / 分享到墨月」待处理的文件
    private var incomingUri: Uri? = null

    // ---------------- 音量键翻页（v1.26.37） ----------------
    //
    // 为什么在原生侧拦：Flutter 的 `HardwareKeyboard` 在部分 ROM 上收不到
    // 音量键（系统先当成「调音量」消费掉了），而在 `dispatchKeyEvent` 里拦
    // 是唯一稳的位置 —— 它在系统音量服务之前，且能按 `action == ACTION_DOWN`
    // 只放一次（长按会连发 DOWN，得靠 repeatCount 去重）。
    //
    // 只做「上报」不做「决策」：翻几页、往哪个方向翻、当前是不是阅读页，
    // 全在 Dart 侧判（那里才知道现在有没有开音量键翻页、条漫还是翻页）。
    // 原生侧只在 [volumeKeyEnabled] 为 true 时拦截并吞掉事件。
    private var volumeChannel: MethodChannel? = null

    /// Dart 侧当前是否要接管音量键。false 时原样交还系统（用户还能调音量）。
    private var volumeKeyEnabled = false

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (volumeKeyEnabled) {
            val dir = when (event.keyCode) {
                KeyEvent.KEYCODE_VOLUME_DOWN -> 1
                KeyEvent.KEYCODE_VOLUME_UP -> -1
                else -> 0
            }
            if (dir != 0) {
                // repeatCount > 0 是长按连发：只认第一次，否则按住不放会翻几十页。
                if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                    volumeChannel?.invokeMethod("volumeKey", dir)
                }
                // DOWN 与 UP 都吞掉，否则松手时系统会补一次音量调节。
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        // 只在首次创建时处理启动意图；重建时不重复导入同一个文件
        if (savedInstanceState == null) captureIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureIntent(intent)
    }

    private fun captureIntent(i: Intent?) {
        if (i == null) return
        val uri: Uri? = when (i.action) {
            Intent.ACTION_VIEW -> i.data
            Intent.ACTION_SEND -> @Suppress("DEPRECATION") i.getParcelableExtra(Intent.EXTRA_STREAM)
            else -> null
        }
        if (uri != null) incomingUri = uri
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 系统语音：原生 TextToSpeech.synthesizeToFile → WAV → Dart 侧播放器。
        // 注册成 engine 级 FlutterPlugin，界面销毁后前台服务仍在朗读时通道依然可用。
        flutterEngine.plugins.add(SystemSpeechPlugin())

        // 音量键翻页：原生 → Dart 的单向上报通道。
        // 单独开一个 channel 而不是复用 `moyue/native`：那条是 Dart 主动调的
        // 请求-响应通道，原生侧没有往它上面推事件，混用会让命名对不上。
        volumeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "moyue/volume"
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "filesDir" -> result.success(filesDir.absolutePath)

                    // 电池状态：夜间索引预热用它放宽时间窗（插着电就随时可补）。
                    // ACTION_BATTERY_CHANGED 是粘性广播，传 null receiver 就能取到
                    // 最后一次的 Intent —— 不用注册监听、不用注销，也就不会泄漏。
                    "batteryState" -> {
                        try {
                            val it = registerReceiver(
                                null,
                                android.content.IntentFilter(Intent.ACTION_BATTERY_CHANGED)
                            )
                            if (it == null) {
                                result.success(null)
                            } else {
                                val status = it.getIntExtra(
                                    android.os.BatteryManager.EXTRA_STATUS, -1
                                )
                                val level = it.getIntExtra(
                                    android.os.BatteryManager.EXTRA_LEVEL, -1
                                )
                                val scale = it.getIntExtra(
                                    android.os.BatteryManager.EXTRA_SCALE, 100
                                )
                                val pct = if (level >= 0 && scale > 0) level * 100 / scale else -1
                                result.success(
                                    mapOf(
                                        "charging" to (
                                            status == android.os.BatteryManager.BATTERY_STATUS_CHARGING ||
                                                status == android.os.BatteryManager.BATTERY_STATUS_FULL
                                            ),
                                        "level" to pct
                                    )
                                )
                            }
                        } catch (e: Exception) {
                            result.success(null)
                        }
                    }

                    "startSourceSync" -> {
                        val title = call.argument<String>("title") ?: "正在更新书源"
                        val text = call.argument<String>("text") ?: "后台并行下载中"
                        val total = call.argument<Int>("total") ?: 0
                        try {
                            SourceSyncService.start(applicationContext, title, text, total)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("SOURCE_SYNC_START_FAILED", e.message, null)
                        }
                    }

                    "updateSourceSync" -> {
                        val text = call.argument<String>("text") ?: "后台并行下载中"
                        val total = call.argument<Int>("total") ?: 0
                        val done = call.argument<Int>("done") ?: 0
                        try {
                            SourceSyncService.update(applicationContext, text, total, done)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("SOURCE_SYNC_UPDATE_FAILED", e.message, null)
                        }
                    }

                    "stopSourceSync" -> {
                        SourceSyncService.stop(applicationContext)
                        result.success(true)
                    }

                    "startAiTask" -> {
                        val title = call.argument<String>("title") ?: "AI 助手正在执行"
                        val text = call.argument<String>("text") ?: "后台运行中"
                        try {
                            AiTaskService.start(applicationContext, title, text)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("AI_TASK_START_FAILED", e.message, null)
                        }
                    }

                    "updateAiTask" -> {
                        val text = call.argument<String>("text") ?: "后台运行中"
                        try {
                            AiTaskService.update(applicationContext, text)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("AI_TASK_UPDATE_FAILED", e.message, null)
                        }
                    }

                    "stopAiTask" -> {
                        AiTaskService.stop(applicationContext)
                        result.success(true)
                    }

                    // AI 任务结束或有重要结果时，发送可点击回到对应会话的普通通知。
                    "notifyAiResult" -> {
                        val title = call.argument<String>("title") ?: ""
                        val text = call.argument<String>("text") ?: ""
                        val sessionId = call.argument<String>("sessionId") ?: ""
                        val tag = call.argument<Int>("tag") ?: 0
                        try {
                            val notified = AiTaskService.notifyResult(
                                applicationContext,
                                title,
                                text,
                                sessionId,
                                tag,
                            )
                            result.success(notified)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }

                    "shareFile" -> {
                        val path = call.argument<String>("path")
                        val mime = call.argument<String>("mime") ?: "text/plain"
                        val subject = call.argument<String>("subject") ?: ""
                        if (path.isNullOrEmpty()) {
                            result.error("BAD_ARGS", "path is empty", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val f = File(path)
                            if (!f.exists()) {
                                result.error("NO_FILE", "file not found: $path", null)
                                return@setMethodCallHandler
                            }
                            val uri: Uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                f
                            )
                            val send = Intent(Intent.ACTION_SEND).apply {
                                type = mime
                                putExtra(Intent.EXTRA_STREAM, uri)
                                if (subject.isNotEmpty()) {
                                    putExtra(Intent.EXTRA_SUBJECT, subject)
                                    putExtra(Intent.EXTRA_TITLE, subject)
                                }
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            startActivity(Intent.createChooser(send, "分享到"))
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("SHARE_FAILED", e.message, null)
                        }
                    }

                    // 用其它应用打开（PDF / DOC / CAJ 不在应用内解析）
                    "openFile" -> {
                        val path = call.argument<String>("path")
                        val mime = call.argument<String>("mime")
                            ?: "application/octet-stream"
                        if (path.isNullOrEmpty()) {
                            result.error("BAD_ARGS", "path is empty", null)
                            return@setMethodCallHandler
                        }
                        val f = File(path)
                        if (!f.exists()) {
                            result.error("NO_FILE", "file not found: $path", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val uri: Uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                f
                            )
                            val view = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, mime)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(view)
                            result.success(true)
                        } catch (e: ActivityNotFoundException) {
                            // 手机上没有能打开这种格式的应用
                            result.success(false)
                        } catch (e: Exception) {
                            result.error("OPEN_FAILED", e.message, null)
                        }
                    }

                    // 用系统浏览器打开一个网页（文献的原文页 / 落地页）
                    //
                    // 为什么不交给 Flutter 层的插件办：本项目的原生桥只有这一个
                    // MethodChannel，为「打开一个链接」再拉一个插件不划算；
                    // 而且 Intent 的兜底行为（没有浏览器时返回 false）只有原生这侧
                    // 拿得到。只收 http(s)：其它 scheme 会被 `intent://` 一类的东西
                    // 借道拉起任意组件。
                    "openUrl" -> {
                        val url = call.argument<String>("url")
                        if (url.isNullOrEmpty()) {
                            result.error("BAD_ARGS", "url is empty", null)
                            return@setMethodCallHandler
                        }
                        val uri = Uri.parse(url)
                        val scheme = uri.scheme?.lowercase(Locale.ROOT)
                        if (scheme != "http" && scheme != "https") {
                            result.error("BAD_SCHEME", "only http(s): $scheme", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val view = Intent(Intent.ACTION_VIEW).apply {
                                data = uri
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(view)
                            result.success(true)
                        } catch (e: ActivityNotFoundException) {
                            result.success(false)
                        } catch (e: Exception) {
                            result.error("OPEN_URL_FAILED", e.message, null)
                        }
                    }

                    // 系统文件选择器（SAF）。选完把文件复制到缓存目录，返回路径与文件名
                    "pickFile" -> {
                        if (pendingPick != null) {
                            result.error("BUSY", "already picking", null)
                            return@setMethodCallHandler
                        }
                        try {
                            pendingPick = result
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                                // 部分 ROM（尤其国产）会严格按 EXTRA_MIME_TYPES 过滤，
                                // 少了 application/pdf 时 PDF 直接灰掉选不了——文献
                                // 之前「导不进来」就是这里没有 pdf / msword。
                                putExtra(
                                    Intent.EXTRA_MIME_TYPES,
                                    arrayOf(
                                        "text/plain",
                                        "application/epub+zip",
                                        "application/pdf",
                                        "application/msword",
                                        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                                        "application/zip",
                                        "application/x-cbz",
                                        "application/vnd.comicbook+zip",
                                        "application/octet-stream"
                                    )
                                )
                            }
                            startActivityForResult(intent, pickRequest)
                        } catch (e: Exception) {
                            pendingPick = null
                            result.error("PICK_FAILED", e.message, null)
                        }
                    }

                    // 「其他应用打开 / 分享到墨月」带进来的文件，取一次就清空
                    "takeIncoming" -> {
                        val uri = incomingUri
                        incomingUri = null
                        // 消费掉后就清空，避免 Activity 重建时又拿到同一个 Uri
                        setIntent(Intent(Intent.ACTION_MAIN))
                        if (uri == null) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        try {
                            val name = queryDisplayName(uri) ?: "imported.txt"
                            val f = copyToCache(uri, name)
                            result.success(mapOf("path" to f.absolutePath, "name" to name))
                        } catch (e: SecurityException) {
                            result.success(
                                mapOf("error" to "没有读取该文件的权限，请在文件管理里用「分享 / 打开方式」重新选择")
                            )
                        } catch (e: Exception) {
                            result.success(mapOf("error" to (e.message ?: "无法读取该文件")))
                        }
                    }

                    // ---- 国产 ROM 兼容：设备识别与权限跳转 ----
                    "deviceInfo" -> result.success(deviceInfo())

                    "notificationsEnabled" -> {
                        val nm = getSystemService(android.app.NotificationManager::class.java)
                        result.success(nm?.areNotificationsEnabled() ?: true)
                    }

                    "batteryUnrestricted" -> {
                        val pm = getSystemService(android.os.PowerManager::class.java)
                        result.success(pm?.isIgnoringBatteryOptimizations(packageName) ?: true)
                    }

                    "canDrawOverlays" -> {
                        result.success(android.provider.Settings.canDrawOverlays(this))
                    }

                    "openSetting" -> {
                        val which = call.argument<String>("which") ?: "details"
                        result.success(openSetting(which))
                    }

                    // 音量键是否交给 Dart 处理。阅读页/漫画页进入时 true，
                    // 退出时 false —— 回书架后用户还得能调音量。
                    "setVolumeKeyCapture" -> {
                        volumeKeyEnabled = call.argument<Boolean>("enabled") ?: false
                        result.success(true)
                    }

                    // 分类触感（AppHaptics → Haptics.kt）：按 level 与波形数组驱动马达，
                    // 不同交互对应不同节拍（轻点 / 选择 / 确认 / 长按 / 成功 / 报错…）。
                    // 返回是否真的振动（false = 无马达 / 系统关了触感 / 失败）。
                    "haptic" -> {
                        val level = call.argument<String>("level") ?: "light"
                        val timings = call.argument<List<Int>>("timings")?.toIntArray()
                        val amplitudes = call.argument<List<Int>>("amplitudes")?.toIntArray()
                        result.success(Haptics.play(this, level, timings, amplitudes))
                    }

                    else -> result.notImplemented()
                }
            }

        // ---------------- 应用内 PDF（PdfRenderer） ----------------
        //
        // 为什么要原生做：Flutter 侧没有不引第三方插件的 PDF 光栅化能力，
        // 而 AOSP 自带 PdfRenderer 能逐页出 Bitmap。Dart 只拿 PNG 字节，
        // 阅读器当一个「图片书」翻页，和漫画页共用同一套手势。
        //
        // 接口刻意做成「打开一次、反复取页」：每页都重开文件会让翻页慢到
        // 无法接受（一次 open 要解析全文档的交叉引用表）。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, pdfChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "open" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.error("BAD_ARGS", "path is empty", null)
                            return@setMethodCallHandler
                        }
                        pdfExec.execute {
                            try {
                                val info = openPdf(path)
                                runOnUiThread { result.success(info) }
                            } catch (e: Throwable) {
                                runOnUiThread {
                                    result.error("PDF_OPEN_FAILED", e.message ?: "打不开", null)
                                }
                            }
                        }
                    }

                    // 出一页的 PNG（缩放到给定像素宽度）
                    "page" -> {
                        val index = call.argument<Int>("index") ?: 0
                        val width = call.argument<Int>("width") ?: 1240
                        pdfExec.execute {
                            try {
                                val bytes = renderPdfPage(index, width)
                                runOnUiThread { result.success(bytes) }
                            } catch (e: Throwable) {
                                runOnUiThread {
                                    result.error("PDF_PAGE_FAILED", e.message ?: "渲染失败", null)
                                }
                            }
                        }
                    }

                    "close" -> {
                        val session = call.argument<Int>("session")
                        pdfExec.execute { closePdf(session) }
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }

        // ---------------- 旧版 TTS 通道（保留兼容，新代码走 audio_service） ----------------
        val tc = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ttsChannelName)
        ttsChannel = tc
        tc.setMethodCallHandler { call, result ->
            when (call.method) {
                "init" -> {
                    if (ttsReady) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    pendingInit = result
                    if (tts == null) {
                        tts = TextToSpeech(this) { status ->
                            ttsReady = status == TextToSpeech.SUCCESS
                            if (ttsReady) {
                                setupTts()
                            }
                            pendingInit?.success(ttsReady)
                            pendingInit = null
                        }
                    } else {
                        pendingInit?.success(ttsReady)
                        pendingInit = null
                    }
                }

                "voices" -> {
                    if (!ttsReady) {
                        result.success(emptyList<Map<String, Any>>())
                        return@setMethodCallHandler
                    }
                    val out = ArrayList<Map<String, Any>>()
                    try {
                        val cur = tts?.voice
                        tts?.voices?.forEach { v: Voice ->
                            if (v.locale.language == "zh" || out.size < 40) {
                                out.add(
                                    mapOf(
                                        "name" to v.name,
                                        "label" to humanVoice(v),
                                        "locale" to v.locale.toLanguageTag(),
                                        "current" to (cur?.name == v.name)
                                    )
                                )
                            }
                        }
                    } catch (_: Exception) {
                    }
                    result.success(out)
                }

                "setVoice" -> {
                    val name = call.argument<String>("name")
                    if (ttsReady && !name.isNullOrEmpty()) {
                        try {
                            tts?.voices?.firstOrNull { it.name == name }?.let { v ->
                                tts?.voice = v
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("VOICE_FAILED", e.message, null)
                        }
                    } else {
                        result.success(false)
                    }
                }

                "setRate" -> {
                    val r = call.argument<Double>("rate") ?: 1.0
                    tts?.setSpeechRate(r.toFloat())
                    result.success(true)
                }

                "setPitch" -> {
                    val p = call.argument<Double>("pitch") ?: 1.0
                    tts?.setPitch(p.toFloat())
                    result.success(true)
                }

                "speak" -> {
                    val text = call.argument<String>("text") ?: ""
                    val id = call.argument<String>("id") ?: "0"
                    val flush = call.argument<Boolean>("flush") ?: false
                    if (!ttsReady || text.isEmpty()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val mode = if (flush) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD
                    val code = tts?.speak(text, mode, null, id)
                    result.success(code == TextToSpeech.SUCCESS)
                }

                "stop" -> {
                    tts?.stop()
                    result.success(true)
                }

                "isSpeaking" -> {
                    result.success(ttsReady && tts?.isSpeaking == true)
                }

                else -> result.notImplemented()
            }
        }
    }

    // ------------------------------------------------------------------ //
    // 应用内 PDF
    // ------------------------------------------------------------------ //

    /**
     * 打开 PDF 并缓存 renderer。
     *
     * 只允许一条打开链：同一时刻只留一个 renderer，切书时先 [closePdf]
     * 再开，避免 ParcelFileDescriptor 泄漏（每个 fd 都占一个系统句柄，
     * 泄漏十几个之后 open 就会开始报 EMFILE）。
     */
    private fun openPdf(path: String): Map<String, Any> {
        closePdf(null)
        val f = File(path)
        if (!f.exists()) throw IllegalStateException("文件不存在：$path")

        val fd = ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = try {
            PdfRenderer(fd)
        } catch (e: Throwable) {
            fd.close()
            throw e
        }
        pdfFd = fd
        pdfRenderer = renderer
        pdfPath = path
        pdfSession++

        // 以第一页的尺寸当作整本的版式基准：绝大多数 PDF 每页同尺寸，
        // 个别页不同时 Dart 侧会按各自实际比例再缩放。
        if (renderer.pageCount > 0) {
            val p = renderer.openPage(0)
            pdfPageWidth = p.width.toFloat()
            pdfPageHeight = p.height.toFloat()
            p.close()
        }
        // 文件内容签名：同一路径被替换成新文件后，mtime / length 至少变一项，
        // Dart 侧据此丢弃旧页图缓存，避免把旧文件的图错配到新文件上。
        val stamp = "${f.lastModified()}-${f.length()}"
        return mapOf(
            "pageCount" to renderer.pageCount,
            "width" to pdfPageWidth,
            "height" to pdfPageHeight,
            "session" to pdfSession,
            "stamp" to stamp
        )
    }

    /** 渲染第 [index] 页，按目标像素宽度等比缩放，返回 PNG 字节。 */
    private fun renderPdfPage(index: Int, targetWidth: Int): ByteArray {
        val renderer = pdfRenderer ?: throw IllegalStateException("PDF 还没打开")
        if (index < 0 || index >= renderer.pageCount) {
            throw IndexOutOfBoundsException("页码越界：$index / ${renderer.pageCount}")
        }
        val page = renderer.openPage(index)
        try {
            val w = page.width.toFloat().coerceAtLeast(1f)
            val h = page.height.toFloat().coerceAtLeast(1f)
            // 上限防炸内存：A4 在 3x 下约 2480×3508，再大就没必要了。
            val outW = targetWidth.coerceIn(320, 2400)
            val outH = (outW * h / w).toInt().coerceAtLeast(1)

            val bmp = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
            // PdfRenderer 不会自己铺底色，透明区域在 Flutter 侧会变成黑；
            // 先填白，看起来才像纸。
            bmp.eraseColor(Color.WHITE)
            page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            page.close()

            val out = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
            bmp.recycle()
            return out.toByteArray()
        } finally {
            try {
                page.close()
            } catch (_: Throwable) {
            }
        }
    }

    private fun closePdf(session: Int?) {
        // 旧页面退出时带上打开时的代次：若原生侧已经打开另一本文档
        // （session 不匹配），本次 close 直接放弃，不误伤新文档的句柄。
        if (session != null && session != pdfSession) return
        try {
            pdfRenderer?.close()
        } catch (_: Throwable) {
        }
        try {
            pdfFd?.close()
        } catch (_: Throwable) {
        }
        pdfRenderer = null
        pdfFd = null
        pdfPath = null
    }

    private fun setupTts() {
        val t = tts ?: return
        val res = t.setLanguage(Locale.SIMPLIFIED_CHINESE)
        if (res == TextToSpeech.LANG_MISSING_DATA || res == TextToSpeech.LANG_NOT_SUPPORTED) {
            t.setLanguage(Locale.getDefault())
        }
        t.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}

            override fun onDone(utteranceId: String?) {
                runOnUiThread {
                    ttsChannel?.invokeMethod("done", utteranceId)
                }
            }

            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) {
                runOnUiThread {
                    ttsChannel?.invokeMethod("done", utteranceId)
                }
            }

            override fun onError(utteranceId: String?, errorCode: Int) {
                runOnUiThread {
                    ttsChannel?.invokeMethod("done", utteranceId)
                }
            }
        })
    }

    /// 把 Voice 转成可读标签：语言 + 音质描述
    private fun humanVoice(v: Voice): String {
        val lang = when (v.locale.language) {
            "zh" -> "中文"
            "en" -> "英语"
            "ja" -> "日语"
            "ko" -> "韩语"
            else -> v.locale.language
        }
        val region = if (v.locale.country.isNotEmpty()) "·${v.locale.country}" else ""
        val quality = when {
            v.quality >= Voice.QUALITY_VERY_HIGH -> "高清"
            v.quality >= Voice.QUALITY_HIGH -> "清晰"
            else -> "标准"
        }
        val net = if (v.isNetworkConnectionRequired) "" else "·离线"
        return "$lang$region $quality$net"
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != pickRequest) return
        val r = pendingPick
        pendingPick = null
        if (r == null) return

        if (resultCode != Activity.RESULT_OK) {
            r.success(null)
            return
        }
        val uri = data?.data
        if (uri == null) {
            r.success(null)
            return
        }
        try {
            val name = queryDisplayName(uri) ?: "imported.txt"
            val target = copyToCache(uri, name)
            r.success(mapOf("path" to target.absolutePath, "name" to name))
        } catch (e: Exception) {
            r.error("COPY_FAILED", e.message, null)
        }
    }

    /// 外部 ContentProvider 可控制 DISPLAY_NAME：只允许单层普通文件名。
    private fun safeImportName(raw: String): String {
        val base = raw.substringAfterLast('/').substringAfterLast('\\')
            .replace("\u0000", "").trim().trim('.')
        val cleaned = base.replace(Regex("[^\\p{L}\\p{N}._()\\[\\]-]"), "_").take(120)
        return if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") "imported.bin" else cleaned
    }

    private fun copyToCache(uri: Uri, name: String): File {
        val dir = File(cacheDir, "picked")
        if (!dir.exists()) dir.mkdirs()
        val target = File(dir, safeImportName(name))
        if (target.canonicalFile.parentFile != dir.canonicalFile) {
            throw SecurityException("invalid import file name")
        }
        val input = if (uri.scheme == "file") {
            val src = File(uri.path!!)
            // Android 10+ 分区存储下没有权限直接读 /sdcard，提前判断好给出可读的提示
            if (!src.canRead()) throw SecurityException("no read permission: ${src.path}")
            src.inputStream()
        } else {
            contentResolver.openInputStream(uri) ?: throw IllegalStateException("无法读取文件")
        }
        input.use { i ->
            target.outputStream().use { out -> i.copyTo(out) }
        }
        return target
    }

    private fun queryDisplayName(uri: Uri): String? {
        if (uri.scheme == "file") return uri.lastPathSegment
        return try {
            contentResolver.query(uri, null, null, null, null)?.use { c ->
                val idx = c.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                if (idx >= 0 && c.moveToFirst()) c.getString(idx) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    // ------------------------------------------------------------------ //
    // 国产 ROM 兼容
    // ------------------------------------------------------------------ //

    /** 识别厂商与 ROM，供 Dart 侧给出差异化的保活引导文案。 */
    private fun deviceInfo(): Map<String, Any> {
        val brand = Build.BRAND.lowercase(Locale.ROOT)
        val man = Build.MANUFACTURER.lowercase(Locale.ROOT)
        val romFamily = when {
            brand.contains("xiaomi") || brand.contains("redmi") ||
                man.contains("xiaomi") -> "xiaomi"
            brand.contains("huawei") || brand.contains("honor") ||
                man.contains("huawei") || man.contains("honor") -> "huawei"
            brand.contains("oppo") || brand.contains("oneplus") ||
                man.contains("oppo") || man.contains("oneplus") -> "oppo"
            brand.contains("vivo") || brand.contains("iqoo") ||
                man.contains("vivo") -> "vivo"
            brand.contains("realme") -> "realme"
            brand.contains("samsung") -> "samsung"
            else -> "other"
        }
        val romName = run {
            val prop = { key: String ->
                try {
                    val c = Class.forName("android.os.SystemProperties")
                    c.getMethod("get", String::class.java).invoke(null, key) as? String ?: ""
                } catch (_: Throwable) {
                    ""
                }
            }
            // 只认厂商专属属性。取不到就退回 Android 版本号，
            // 绝不能拿 ro.build.display.id 之类的系统构建号冒充 ROM 名——
            // 在模拟器/AOSP 机上那会是一长串 "xxx-userdebug ... test-keys"。
            val androidVer = "Android " + Build.VERSION.RELEASE
            when (romFamily) {
                "xiaomi" -> {
                    val hyper = prop("ro.mi.os.version.name")
                    val miui = prop("ro.miui.ui.version.name")
                    when {
                        hyper.isNotEmpty() -> "HyperOS $hyper"
                        miui.isNotEmpty() -> "MIUI $miui"
                        else -> androidVer
                    }
                }
                "huawei" -> {
                    val emui = prop("ro.build.version.emui")
                    val harmony = prop("hw_sc.build.platform.version")
                    when {
                        harmony.isNotEmpty() -> "HarmonyOS $harmony"
                        emui.isNotEmpty() -> emui
                        else -> androidVer
                    }
                }
                "oppo", "realme" -> {
                    val v = prop("ro.build.version.oplusrom")
                    if (v.isNotEmpty()) "ColorOS $v" else androidVer
                }
                "vivo" -> {
                    val v = prop("ro.vivo.os.version")
                    if (v.isNotEmpty()) "OriginOS $v" else androidVer
                }
                "samsung" -> {
                    val v = prop("ro.build.version.oneui")
                    if (v.isNotEmpty()) "One UI $v" else androidVer
                }
                else -> androidVer
            }
        }
        return mapOf(
            "brand" to brand,
            "manufacturer" to man,
            "model" to Build.MODEL,
            "sdk" to Build.VERSION.SDK_INT,
            "release" to Build.VERSION.RELEASE,
            "romFamily" to romFamily,
            "romName" to romName,
        )
    }

    /** 打开对应的系统设置页；失败时退回到应用详情页，保证「至少能点开」。 */
    private fun openSetting(which: String): Boolean {
        val detailIntent = Intent(
            android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:$packageName")
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        val intent: Intent = when (which) {
            "notifications" -> Intent(
                android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS
            ).apply {
                putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            "battery" ->
                @Suppress("BatteryLife")
                Intent(
                    android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:$packageName")
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            "batteryList" -> Intent(android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            "overlay" -> Intent(
                android.provider.Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:$packageName")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            // 设备没装/没启用 TTS 引擎时，直接把用户送到系统的
            // 「文字转语音」设置页，比一句「请自行安装」可操作得多。
            "tts" -> ttsSettingsIntent() ?: detailIntent
            "autostart" -> vendorAutostartIntent() ?: detailIntent
            "details" -> detailIntent
            else -> detailIntent
        }

        return try {
            startActivity(intent)
            true
        } catch (_: Throwable) {
            try {
                startActivity(detailIntent)
                true
            } catch (_: Throwable) {
                false
            }
        }
    }

    /**
     * 各厂商的「自启动 / 后台启动」管理页。
     *
     * 这些都不是公开 API，页面名会随 ROM 版本变化；调用方必须容忍失败，
     * 因此这里逐个尝试并在全部失败时返回 null 由上层回落到应用详情页。
     */
    /** 系统「文字转语音」设置页：AOSP / 小米 / 华为 / OPPO / vivo 的 action 不统一，逐个探测。 */
    private fun ttsSettingsIntent(): Intent? {
        val actions = listOf(
            "com.android.settings.TTS_SETTINGS",
            "android.settings.TTS_SETTINGS",
            android.provider.Settings.ACTION_ACCESSIBILITY_SETTINGS,
        )
        for (a in actions) {
            val i = Intent(a).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (i.resolveActivity(packageManager) != null) return i
        }
        return null
    }

    private fun vendorAutostartIntent(): Intent? {
        val candidates = listOf(
            // 小米 / 澎湃OS
            "com.miui.securitycenter" to "com.miui.permcenter.autostart.AutoStartManagementActivity",
            // 华为 / 鸿蒙
            "com.huawei.systemmanager" to "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
            "com.huawei.systemmanager" to "com.huawei.systemmanager.optimize.process.ProtectActivity",
            // OPPO / ColorOS / realme
            "com.coloros.safecenter" to "com.coloros.safecenter.permission.startup.StartupAppListActivity",
            "com.coloros.safecenter" to "com.coloros.safecenter.startupapp.StartupAppListActivity",
            "com.oplus.safecenter" to "com.oplus.safecenter.startupapp.StartupAppListActivity",
            // vivo / OriginOS / iQOO
            "com.vivo.permissionmanager" to "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
            "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity",
            "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager",
        )
        for ((pkg, cls) in candidates) {
            try {
                val i = Intent().apply {
                    setClassName(pkg, cls)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                // 先探测是否可解析，避免 startActivity 抛异常打断流程
                if (packageManager.resolveActivity(i, 0) != null) {
                    return i
                }
            } catch (_: Throwable) {
            }
        }
        return null
    }

    override fun onDestroy() {
        try {
            tts?.stop()
            tts?.shutdown()
        } catch (_: Exception) {
        }
        tts = null
        closePdf(null)
        pdfExec.shutdown()
        super.onDestroy()
    }
}
