package com.synthetiq.vesper_player

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import com.synthetiq.vesper_player.exoplayer.ParallelDataSource
import java.util.concurrent.ConcurrentHashMap

class VesperPlayerPlugin : FlutterPlugin {
    private lateinit var messenger: BinaryMessenger

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        messenger = binding.binaryMessenger
        binding.platformViewRegistry.registerViewFactory(
            "vesper/exoplayer",
            VesperPlayerViewFactory(messenger)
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
    private val playerView = PlayerView(context)
    private val channel = MethodChannel(messenger, "vesper/exoplayer/$viewId")
    private val player: ExoPlayer

    init {
        container.addView(playerView)
        val loadControl = androidx.media3.exoplayer.DefaultLoadControl.Builder()
            .setBufferDurationsMs(8000, 600000, 1500, 3000)
            .setBackBuffer(600000, false)
            .build()
        val upstream = DefaultHttpDataSource.Factory()
        val dataSourceFactory = ParallelDataSource.Factory(upstream)
        val mediaSourceFactory = DefaultMediaSourceFactory(dataSourceFactory)
        player = ExoPlayer.Builder(context)
            .setLoadControl(loadControl)
            .setMediaSourceFactory(mediaSourceFactory)
            .build()
        playerView.player = player
        playerView.useController = false

        val url = params["url"] as? String
        val headers = (params["headers"] as? Map<*, *>)?.mapValues { it.value.toString() } ?: emptyMap()
        if (url != null) {
            val mediaItem = MediaItem.fromUri(url)
            player.setMediaItem(mediaItem)
            player.prepare()
        }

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
                "release" -> { player.release(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = container

    override fun dispose() {
        player.release()
        channel.setMethodCallHandler(null)
    }
}
