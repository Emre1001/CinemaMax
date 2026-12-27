package com.cinemamax.cinemamax

import android.app.ActivityManager
import android.app.PictureInPictureParams
import android.app.UiModeManager
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Rational
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

private const val EXTERNAL_REQUEST = 4711

/// Unterstützte externe Player und ihre Pakete (MX Player: Pro vor der kostenlosen Version).
private val EXTERNAL = mapOf(
    "vlc" to listOf("org.videolan.vlc"),
    "mx" to listOf("com.mxtech.videoplayer.pro", "com.mxtech.videoplayer.ad"),
    // Verstehen die MX-Player-Extras (Titel, Position, Rückgabe); Kodi spielt nur ab
    "mpv" to listOf("is.xyz.mpv"),
    "just" to listOf("com.brouken.player"),
    "kodi" to listOf("org.xbmc.kodi"),
)

class MainActivity : FlutterActivity() {
    // Vom Player gesetzt: beim Verlassen der App automatisch Bild-in-Bild
    private var autoPip = false

    // Externer Link (Öffnen mit / Teilen), bis Flutter ihn abholt
    private var pendingLink: String? = null

    // Externer Player (VLC, MX Player) läuft: Antwort mit Position, sobald er zurückkehrt
    private var externalResult: MethodChannel.Result? = null
    private var channel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Nach Drehen/Neuaufbau nicht erneut öffnen
        if (savedInstanceState == null) pendingLink = linkOf(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        linkOf(intent)?.let { channel?.invokeMethod("link", it) }
    }

    @Suppress("DEPRECATION")
    private fun linkOf(i: Intent?): String? = when (i?.action) {
        Intent.ACTION_VIEW -> i.dataString
        // Geteilte Datei zuerst: Dateimanager legen oft zusätzlich den Dateinamen als Text bei
        Intent.ACTION_SEND -> (i.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))?.toString()
            ?: i.getStringExtra(Intent.EXTRA_TEXT)
        else -> null
    }

    /// Liest höchstens [max] Bytes einer content://-Adresse als Text (Playlist erkennen/übernehmen).
    private fun readText(uri: String, max: Int, result: MethodChannel.Result) {
        Thread {
            try {
                val bytes = contentResolver.openInputStream(Uri.parse(uri))!!.use { s ->
                    val out = java.io.ByteArrayOutputStream()
                    val buf = ByteArray(65536)
                    while (out.size() < max) {
                        val n = s.read(buf, 0, minOf(buf.size, max - out.size()))
                        if (n < 0) break
                        out.write(buf, 0, n)
                    }
                    out.toByteArray()
                }
                runOnUiThread { result.success(String(bytes, Charsets.UTF_8)) }
            } catch (e: Exception) {
                runOnUiThread { result.error("read", e.message, null) }
            }
        }.start()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cinemamax/device")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "initialLink" -> {
                    result.success(pendingLink)
                    pendingLink = null
                }
                "installApk" -> {
                    try {
                        val uri = FileProvider.getUriForFile(this, "$packageName.files", java.io.File(call.arguments as String))
                        startActivity(Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        })
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("install", e.message, null)
                    }
                }
                "readText" -> readText(call.argument<String>("uri") ?: "", call.argument<Int>("max") ?: 65536, result)
                // Meldet Flutter, ob die App auf Android TV läuft (für TV-Oberfläche)
                "isTv" -> {
                    val ui = getSystemService(UI_MODE_SERVICE) as UiModeManager
                    result.success(
                        ui.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                            packageManager.hasSystemFeature("android.software.leanback")
                    )
                }
                // Echte Auflösung für „Bildschirmauflösung: Automatisch“ (Fernseher: 4K trotz 1080p-Oberfläche)
                "displaySize" -> result.success(io.flutter.plugins.videoplayer.IptvTuning.displaySize(this).toList())
                // Leistungsmodus „Automatisch“: wenig RAM/Kerne heißt schwaches Gerät
                "perfInfo" -> {
                    val am = getSystemService(ACTIVITY_SERVICE) as ActivityManager
                    val mem = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
                    result.success(mapOf(
                        "lowRam" to am.isLowRamDevice,
                        "ramMb" to (mem.totalMem / (1024 * 1024)).toInt(),
                        "cores" to Runtime.getRuntime().availableProcessors(),
                    ))
                }
                "matchFrameRate" -> result.success(matchFrameRate(call.arguments as? Double))
                "restoreFrameRate" -> {
                    setDisplayMode(0)
                    result.success(null)
                }
                "deviceCheck" -> Thread {
                    val r = runCatching { deviceCheck() }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("check", it.message, null) }) }
                }.start()
                "externalPlayers" -> result.success(EXTERNAL.filterValues { pkgs -> pkgs.any(::installed) }.keys.toList())
                "playExternal" -> playExternal(call, result)
                "pipSupported" -> result.success(pipSupported())
                "pip" -> result.success(enterPip())
                "autoPip" -> {
                    autoPip = call.arguments as? Boolean ?: false
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /// Geräte-Check der Einrichtung: Decoder je Format ("hw", "sw", "none"), 4K-Decoder, HDMI-Durchreichen,
    /// Bildschirm (echte Auflösung, Bildrate, HDR-Arten wie Display.HdrCapabilities).
    private fun deviceCheck(): Map<String, Any> {
        val decoders = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { !it.isEncoder }
        fun hw(c: MediaCodecInfo) = if (Build.VERSION.SDK_INT >= 29) c.isHardwareAccelerated
            else !c.name.startsWith("OMX.google.") && !c.name.startsWith("c2.android.")
        fun of(mime: String) = decoders.filter { c -> c.supportedTypes.any { it.equals(mime, ignoreCase = true) } }
        val mimes = listOf(
            "video/avc", "video/hevc", "video/av01", "video/x-vnd.on2.vp9", "video/mpeg2",
            "audio/mp4a-latm", "audio/ac3", "audio/eac3", "audio/vnd.dts", "audio/true-hd", "audio/opus",
        )
        val codecs = mimes.associateWith { m ->
            val list = of(m)
            if (list.any(::hw)) "hw" else if (list.isNotEmpty()) "sw" else "none"
        }
        val uhd = listOf("video/hevc", "video/avc").any { m ->
            of(m).any { c -> runCatching { c.getCapabilitiesForType(m).videoCapabilities?.isSizeSupported(3840, 2160) == true }.getOrDefault(false) }
        }
        @Suppress("DEPRECATION")
        val d = if (Build.VERSION.SDK_INT >= 30) display else windowManager.defaultDisplay
        @Suppress("DEPRECATION")
        val hdr = if (Build.VERSION.SDK_INT >= 24) d?.hdrCapabilities?.supportedHdrTypes?.toList() ?: emptyList() else emptyList()
        val size = io.flutter.plugins.videoplayer.IptvTuning.displaySize(this)
        return mapOf(
            "codecs" to codecs,
            "uhd" to uhd,
            "passthrough" to io.flutter.plugins.videoplayer.IptvTuning.passthrough(this),
            "width" to size[0],
            "height" to size[1],
            "refresh" to (d?.refreshRate?.toDouble() ?: 0.0),
            "hdr" to hdr,
        )
    }

    /// Anzeigemodus passend zur Bildrate des Videos wählen (gleiche Auflösung). [requested] null = die vom
    /// ExoPlayer gemessene. Ergebnis: null = Bildrate noch unbekannt, true = umgeschaltet.
    private fun matchFrameRate(requested: Double?): Boolean? {
        if (Build.VERSION.SDK_INT < 23) return false
        val fps = requested ?: io.flutter.plugins.videoplayer.IptvTuning.frameRate().toDouble()
        if (fps < 10) return null
        @Suppress("DEPRECATION")
        val d = if (Build.VERSION.SDK_INT >= 30) display else windowManager.defaultDisplay
        val now = d?.mode ?: return false
        // Ganzes Vielfaches der Bildrate (24 → 24/48/120 Hz, 25 → 50 Hz), bei Gleichstand die höhere Rate
        fun error(hz: Float): Double {
            val k = Math.round(hz / fps)
            return if (k < 1) Double.MAX_VALUE else Math.abs(hz / k - fps)
        }
        val best = d.supportedModes
            .filter { it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight }
            .filter { error(it.refreshRate) < 0.1 }
            .minWithOrNull(compareBy({ Math.round(error(it.refreshRate) * 100) }, { -it.refreshRate }))
            ?: return false
        if (best.modeId == now.modeId) return false
        setDisplayMode(best.modeId)
        return true
    }

    private fun setDisplayMode(id: Int) {
        if (Build.VERSION.SDK_INT < 23 || window.attributes.preferredDisplayModeId == id) return
        window.attributes = window.attributes.also { it.preferredDisplayModeId = id }
    }

    private fun installed(pkg: String) = try {
        packageManager.getPackageInfo(pkg, 0)
        true
    } catch (e: PackageManager.NameNotFoundException) {
        false
    }

    /// Stream in VLC oder MX Player öffnen. Ergebnis: {position, duration} in ms, sobald der Player zurückkehrt.
    private fun playExternal(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        val player = call.argument<String>("player") ?: ""
        val pkg = EXTERNAL[player]?.firstOrNull(::installed)
            ?: return result.error("missing", player, null)
        val url = call.argument<String>("url") ?: ""
        val title = call.argument<String>("title") ?: ""
        val position = call.argument<Number>("position")?.toLong() ?: 0L
        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
        // Heruntergeladene Datei: nur diese eine Datei freigeben
        val uri = if (url.startsWith("/")) FileProvider.getUriForFile(this, "$packageName.files", java.io.File(url)) else Uri.parse(url)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setPackage(pkg)
            setDataAndType(uri, "video/*")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            putExtra("title", title)
            if (player == "vlc") {
                // shortcut: VLC nimmt keine HTTP-Header per Intent an, Streams mit Pflicht-User-Agent dann in MX Player
                putExtra("from_start", position == 0L)
                if (position > 0) putExtra("position", position)
            } else {
                putExtra("return_result", true)
                if (position > 0) putExtra("position", position.toInt())
                if (headers.isNotEmpty()) putExtra("headers", headers.flatMap { listOf(it.key, it.value) }.toTypedArray())
            }
        }
        externalResult?.success(null)
        externalResult = result
        try {
            startActivityForResult(intent, EXTERNAL_REQUEST)
        } catch (e: Exception) {
            externalResult = null
            result.error("start", e.message, null)
        }
    }

    @Deprecated("Ergebnis der externen Player")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != EXTERNAL_REQUEST) return
        val x = data?.extras
        // VLC: extra_position/extra_duration (Long), MX Player: position/duration (Int)
        fun ms(vararg keys: String) = keys.firstNotNullOfOrNull { k -> (x?.get(k) as? Number)?.toLong() } ?: 0L
        externalResult?.success(mapOf("position" to ms("extra_position", "position"), "duration" to ms("extra_duration", "duration")))
        externalResult = null
    }

    private fun pipSupported() =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun enterPip(): Boolean {
        if (!pipSupported()) return false
        return try {
            enterPictureInPictureMode(PictureInPictureParams.Builder().setAspectRatio(Rational(16, 9)).build())
        } catch (e: IllegalStateException) {
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (autoPip) enterPip()
    }
}
