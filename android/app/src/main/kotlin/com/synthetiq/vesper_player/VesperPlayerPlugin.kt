package com.synthetiq.vesper_player

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackGroup
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.ui.PlayerView
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import com.synthetiq.vesper_player.exoplayer.ParallelDataSource
import com.synthetiq.vesper_player.exoplayer.DelayRenderersFactory
import org.json.JSONArray
import org.json.JSONObject

class VesperPlayerPlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        binding.platformViewRegistry.registerViewFactory(
            "vesper/exoplayer",
            VesperPlayerViewFactory(binding.binaryMessenger)
        )
    }
    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {}
}

class VesperPlayerViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *> ?: emptyMap<Any, Any>()
        return VesperPlayerView(context, messenger, viewId, params)
    }
}

@UnstableApi
class VesperPlayerView(
    private val context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    params: Map<*, *>
) : PlatformView {
    private val container = FrameLayout(context)
    private val playerView: PlayerView
    private val channel = MethodChannel(messenger, "vesper/exoplayer/$viewId")
    private val events = EventChannel(messenger, "vesper/exoplayer_events/$viewId")
    private var player: ExoPlayer
    private var mediaSession: MediaSession? = null
    private var currentUrl: String = ""
    private var retried = false
    private var asHls = false
    private var speed = 1f
    private var currentHeaders: Map<String, String> = emptyMap()
    private val handler = Handler(Looper.getMainLooper())
    private val delays = DelayRenderersFactory.Delays()
    private var eventSink: EventChannel.EventSink? = null
    private var ticker: Runnable? = null
    private val renderersFactory = DefaultRenderersFactory(context)
        .setEnableDecoderFallback(true)
        .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_OFF)

    init {
        // Extra connections when one is too slow; falls back if the server refuses.
        ParallelDataSource.setEnabled(true)
        playerView = LayoutInflater.from(context)
            .inflate(R.layout.vesper_player_view, container, false) as PlayerView
        container.addView(playerView, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        container.setKeepScreenOn(true)
        playerView.keepScreenOn = true
        val upstream = DefaultHttpDataSource.Factory()
        val dataSourceFactory = ParallelDataSource.Factory(upstream)
        val mediaSourceFactory = DefaultMediaSourceFactory(dataSourceFactory)
        val factory = DelayRenderersFactory(context, delays)
            .setEnableDecoderFallback(true)
        player = ExoPlayer.Builder(context)
            .setRenderersFactory(factory)
            .setMediaSourceFactory(mediaSourceFactory)
            .build()
        playerView.player = player
        playerView.useController = false
        mediaSession = MediaSession.Builder(context, player).build()

        events.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
                eventSink = sink
                startTicker()
            }
            override fun onCancel(arguments: Any?) {
                eventSink = null
                stopTicker()
            }
        })

        attachListener()

        load(params)

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "play" -> { player.play(); result.success(null) }
                "pause" -> { player.pause(); result.success(null) }
                "seekTo" -> {
                    val ms = (call.argument<Number>("ms"))?.toLong() ?: 0L
                    player.seekTo(ms)
                    result.success(null)
                }
                "setVolume" -> {
                    val v = (call.argument<Number>("value"))?.toFloat() ?: 1f
                    player.volume = v
                    result.success(null)
                }
                "load" -> {
                    val url = call.argument<String>("url")
                    val start = (call.argument<Number>("startMs"))?.toLong() ?: 0L
                    val rawHeaders = call.argument<Map<*, *>>("headers") ?: emptyMap<Any, Any>()
                    val headers = rawHeaders.mapKeys { it.key.toString() }.mapValues { it.value.toString() } as Map<String, String>
                    if (url != null) {
                        retried = false
                        loadUrl(url, headers, start)
                    }
                    result.success(null)
                }
                "getTracks" -> result.success(tracksJson())
                "selectTrack" -> {
                    val type = call.argument<String>("type")
                    val id = call.argument<String>("id")
                    selectTrack(type, id)
                    result.success(null)
                }
                "addSubtitle" -> {
                    val url = call.argument<String>("url")
                    if (url != null && currentUrl.isNotEmpty()) {
                        val mime = when {
                            url.lowercase().endsWith(".vtt") -> androidx.media3.common.MimeTypes.TEXT_VTT
                            url.lowercase().endsWith(".srt") -> androidx.media3.common.MimeTypes.APPLICATION_SUBRIP
                            else -> androidx.media3.common.MimeTypes.TEXT_UNKNOWN
                        }
                        val pos = player.currentPosition
                        val config = androidx.media3.common.MediaItem.SubtitleConfiguration.Builder(android.net.Uri.parse(url))
                            .setMimeType(mime).build()
                        val item = androidx.media3.common.MediaItem.Builder()
                            .setUri(currentUrl)
                            .setSubtitleConfigurations(listOf(config)).build()
                        player.setMediaItem(item, pos)
                        player.prepare()
                        player.play()
                    }
                    result.success(null)
                }
                "setResizeMode" -> {
                    val mode = call.argument<String>("mode")
                    playerView.resizeMode = when (mode) {
                        "fill" -> androidx.media3.ui.AspectRatioFrameLayout.RESIZE_MODE_FILL
                        else -> androidx.media3.ui.AspectRatioFrameLayout.RESIZE_MODE_FIT
                    }
                    result.success(null)
                }
                "setSpeed" -> {
                    speed = (call.argument<Number>("speed"))?.toFloat() ?: 1f
                    player.setPlaybackSpeed(speed)
                    result.success(null)
                }
                "setAudioDelay" -> {
                    val seconds = (call.argument<Number>("seconds"))?.toDouble() ?: 0.0
                    delays.audioDelayUs = (seconds * 1_000_000).toLong()
                    result.success(null)
                }
                "release" -> { player.release(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    private fun load(params: Map<*, *>) {
        val url = params["url"] as? String ?: return
        val headers = ((params["headers"] as? Map<*, *>)?.mapKeys { it.key.toString() }?.mapValues { it.value.toString() } ?: emptyMap()) as Map<String, String>
        val start = (params["startMs"] as? Number)?.toLong() ?: 0L
        loadUrl(url, headers, start)
    }

    // Every new ExoPlayer needs this, or its errors never reach Dart.
    private fun attachListener() {
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                sendEvent()
                if (state == Player.STATE_READY) sendTracks()
            }
            override fun onIsPlayingChanged(isPlaying: Boolean) { sendEvent() }
            override fun onPlayerError(error: PlaybackException) {
                // Some playlists have no .m3u8 in their address: try once as HLS.
                if (!asHls && error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED) {
                    asHls = true
                    val position = player.currentPosition
                    handler.post { loadUrl(currentUrl, currentHeaders, position) }
                } else if (!retried) {
                    retried = true
                    val position = player.currentPosition
                    handler.post { loadUrl(currentUrl, currentHeaders, position) }
                } else {
                    val cause = error.cause?.message ?: error.message ?: "playback error"
                    sendError("${error.errorCodeName}: $cause")
                }
            }
        })
    }

    private fun loadUrl(url: String, headers: Map<String, String>, startMs: Long) {
        if (url != currentUrl) {
            retried = false
            asHls = false
        }
        currentUrl = url
        currentHeaders = headers
        player.release()
        val httpFactory = DefaultHttpDataSource.Factory()
        httpFactory.setDefaultRequestProperties(headers)
        httpFactory.setAllowCrossProtocolRedirects(true)
        val dsFactory = DefaultDataSource.Factory(context, ParallelDataSource.Factory(httpFactory))
        val mediaSourceFactory = DefaultMediaSourceFactory(dsFactory)
        val factory = DelayRenderersFactory(context, delays)
            .setEnableDecoderFallback(true)
        player = ExoPlayer.Builder(context)
            .setRenderersFactory(factory)
            .setMediaSourceFactory(mediaSourceFactory)
            .build()
        playerView.player = player
        mediaSession?.release()
        mediaSession = MediaSession.Builder(context, player).build()
        attachListener()
        player.setPlaybackSpeed(speed)
        val builder = MediaItem.Builder().setUri(url)
        if (asHls) builder.setMimeType(androidx.media3.common.MimeTypes.APPLICATION_M3U8)
        val item = builder.build()
        player.setMediaItem(item)
        if (startMs > 0) player.seekTo(startMs)
        player.prepare()
        player.play()
    }

    private fun tracksJson(): String {
        val obj = JSONObject()
        val video = JSONArray()
        val audio = JSONArray()
        val subs = JSONArray()
        for ((gi, group) in player.currentTracks.groups.withIndex()) {
            val type = group.type
            for (i in 0 until group.length) {
                val format = group.getTrackFormat(i)
                val track = JSONObject()
                track.put("id", "$gi:$i")
                track.put("language", format.language ?: "")
                track.put("title", format.label ?: "")
                track.put("mimeType", format.sampleMimeType ?: format.containerMimeType ?: "")
                if (type == androidx.media3.common.C.TRACK_TYPE_VIDEO) video.put(track)
                if (type == androidx.media3.common.C.TRACK_TYPE_AUDIO) audio.put(track)
                if (type == androidx.media3.common.C.TRACK_TYPE_TEXT) subs.put(track)
            }
        }
        obj.put("video", video)
        obj.put("audio", audio)
        obj.put("subtitle", subs)
        return obj.toString()
    }

    private fun selectTrack(type: String?, id: String?) {
        if (id == null) return
        val paramsBuilder = player.trackSelectionParameters.buildUpon()
        val textType = androidx.media3.common.C.TRACK_TYPE_TEXT
        if (type == "subtitle") paramsBuilder.setTrackTypeDisabled(textType, id.isEmpty())
        val parts = id.split(":")
        if (parts.size == 2) {
            val gi = parts[0].toIntOrNull()
            val ti = parts[1].toIntOrNull()
            if (gi != null && ti != null && gi < player.currentTracks.groups.size) {
                val group = player.currentTracks.groups[gi]
                if (ti < group.length) {
                    paramsBuilder.setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, ti))
                }
            }
        }
        player.trackSelectionParameters = paramsBuilder.build()
    }

    private fun sendError(message: String) {
        eventSink?.success(mapOf("event" to "error", "message" to message))
    }

    private fun sendTracks() {
        eventSink?.success(mapOf("event" to "tracks", "tracks" to tracksJson()))
    }

    private fun sendEvent() {
        eventSink?.success(mapOf(
            "event" to "state",
            "positionMs" to player.currentPosition,
            "durationMs" to player.duration.coerceAtLeast(0),
            "bufferedMs" to player.bufferedPosition,
            "buffering" to (player.playbackState == Player.STATE_BUFFERING),
            "playing" to player.isPlaying
        ))
    }

    private fun startTicker() {
        stopTicker()
        val r = object : Runnable {
            override fun run() {
                sendEvent()
                handler.postDelayed(this, 500)
            }
        }
        ticker = r
        handler.post(r)
    }

    private fun stopTicker() {
        ticker?.let { handler.removeCallbacks(it) }
        ticker = null
    }

    override fun getView(): View = container

    override fun dispose() {
        stopTicker()
        handler.removeCallbacksAndMessages(null)
        events.setStreamHandler(null)
        channel.setMethodCallHandler(null)
        mediaSession?.release()
        player.release()
    }
}
