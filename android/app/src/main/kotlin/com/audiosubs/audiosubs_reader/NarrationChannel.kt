package com.audiosubs.audiosubs_reader

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

@UnstableApi
class NarrationChannel(private val context: Context, messenger: BinaryMessenger) : Player.Listener {
    private val channel = MethodChannel(messenger, "audiosubs_reader/narration")
    private val handler = Handler(Looper.getMainLooper())
    private var controller: MediaController? = null
    private var connection: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null
    private var loading: MethodChannel.Result? = null
    private var owner = 0L
    private val skip: (Int) -> Unit = { delta ->
        if (controller != null && loading == null) send("skip", delta)
    }
    private val sleep = Runnable {
        controller?.pause()
        controller?.let { send("position", it.currentPosition) }
    }
    private var background = false
    private val timeout = Runnable { failed("Timed out waiting for narration.") }
    private val tick = object : Runnable {
        override fun run() {
            val player = controller ?: return
            send("position", player.currentPosition)
            if (player.isPlaying) handler.postDelayed(this, if (background) 350L else 60L)
        }
    }

    init { channel.setMethodCallHandler(::handle) }

    private fun send(name: String, value: Any?) {
        channel.invokeMethod(name, mapOf("owner" to owner, "value" to value))
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val id = (call.argument<Number>("owner") ?: return result.error("owner", "No reader", null)).toLong()
        if (call.method == "connect") {
            disconnect()
            owner = id
            val token = SessionToken(context, ComponentName(context, NarrationService::class.java))
            val future = MediaController.Builder(context, token).buildAsync()
            connection = future
            future.addListener({
                if (connection !== future) {
                    result.error("closed", "Reader closed", null)
                } else try {
                    controller = future.get().also { it.addListener(this) }
                    NarrationService.skip = skip
                    result.success(null)
                } catch (e: Exception) {
                    result.error("connect", "Cannot connect to the audio service.", null)
                }
            }, { handler.post(it) })
            return
        }
        if (owner != id) return result.success(null)
        if (call.method == "release") {
            disconnect()
            return result.success(null)
        }
        val player = controller ?: return result.error("audio", "Audio service disconnected.", null)
        try {
            when (call.method) {
                "load" -> {
                    val path = requireNotNull(call.argument<String>("path"))
                    val uri = if (call.argument<Boolean>("remote") == true) Uri.parse(path) else Uri.fromFile(File(path))
                    val metadata = MediaMetadata.Builder()
                        .setTitle(call.argument<String>("title"))
                        .setArtist(call.argument<String>("track"))
                        .setAlbumTitle(call.argument<String>("title"))
                        .setAlbumArtist(call.argument<String>("author"))
                        .setMediaType(MediaMetadata.MEDIA_TYPE_AUDIO_BOOK)
                    call.argument<ByteArray>("cover")?.takeIf { it.size <= 327680 }?.let {
                        metadata.setArtworkData(it, MediaMetadata.PICTURE_TYPE_FRONT_COVER)
                    }
                    val item = MediaItem.Builder().setUri(uri)
                        .setMediaMetadata(metadata.build()).build()
                    player.setMediaItem(item)
                    loading = result
                    handler.postDelayed(timeout, 30000)
                    player.prepare()
                    return
                }
                "background" -> {
                    background = call.argument<Boolean>("hidden") == true
                    handler.removeCallbacks(tick)
                    tick.run()
                }
                // The native pause also runs if the Flutter UI is suspended.
                "sleep" -> {
                    handler.removeCallbacks(sleep)
                    val remaining = call.argument<Number>("delay")?.toLong() ?: 0L
                    if (remaining > 0L) handler.postDelayed(sleep, remaining)
                }
                "rate" -> player.setPlaybackSpeed(requireNotNull(call.argument<Double>("rate")).toFloat())
                "duration" -> return result.success(player.duration.takeIf { it > 0 })
                "seek" -> player.seekTo(requireNotNull(call.argument<Number>("position")).toLong())
                "pause" -> player.pause()
                "play" -> player.play()
                // Keep the current item and notification until setMediaItem replaces
                // it. Emptying the queue drops foreground status between chapters,
                // and Android then rejects a restart while the screen is off.
                "stop" -> player.pause()
                else -> return result.notImplemented()
            }
            result.success(null)
        } catch (e: Exception) {
            handler.removeCallbacks(timeout)
            loading = null
            result.error("audio", "Cannot perform audio command: ${call.method}", null)
        }
    }

    override fun onPlaybackStateChanged(state: Int) {
        if (state == Player.STATE_READY) {
            handler.removeCallbacks(timeout)
            loading?.success(null)
            loading = null
            controller?.duration?.takeIf { it > 0 }?.let { send("duration", it) }
        } else if (state == Player.STATE_ENDED) {
            send("complete", null)
        }
    }

    override fun onIsPlayingChanged(isPlaying: Boolean) {
        handler.removeCallbacks(tick)
        tick.run()
    }

    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
        controller?.let { send("position", it.currentPosition) }
        send("playing", playWhenReady)
    }

    override fun onPositionDiscontinuity(old: Player.PositionInfo, new: Player.PositionInfo, reason: Int) {
        if (reason == Player.DISCONTINUITY_REASON_SEEK) {
            send("seeked", new.positionMs)
        }
    }

    override fun onPlayerError(error: PlaybackException) = failed(error.errorCodeName)

    private fun failed(message: String) {
        handler.removeCallbacks(timeout)
        val pending = loading
        loading = null
        if (pending != null) pending.error("audio", message, null) else send("error", message)
    }

    private fun disconnect() {
        if (NarrationService.skip === skip) NarrationService.skip = null
        handler.removeCallbacks(sleep)
        handler.removeCallbacks(tick)
        handler.removeCallbacks(timeout)
        loading?.error("closed", "Reader closed", null)
        loading = null
        controller?.run {
            removeListener(this@NarrationChannel)
            pause()
            clearMediaItems()
            context.stopService(Intent(context, NarrationService::class.java))
        }
        controller = null
        connection?.let { MediaController.releaseFuture(it) }
        connection = null
        owner = 0
    }

    fun close() {
        channel.setMethodCallHandler(null)
        disconnect()
    }
}
