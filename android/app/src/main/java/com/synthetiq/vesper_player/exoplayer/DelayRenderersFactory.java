package com.synthetiq.vesper_player.exoplayer;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.DefaultAudioSink;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.Renderer;
import androidx.media3.exoplayer.RendererCapabilities;
import androidx.media3.exoplayer.RendererConfiguration;
import androidx.media3.exoplayer.source.MediaSource;
import androidx.media3.exoplayer.source.SampleStream;
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector;
import androidx.media3.exoplayer.text.TextOutput;
import androidx.media3.exoplayer.video.VideoRendererEventListener;

import java.util.ArrayList;

/**
 * Renderers factory that lets the user shift subtitles and audio against the
 * picture.
 *
 * ExoPlayer has no delay setting, so each text and video renderer is wrapped
 * and handed a shifted playback position:
 * - Subtitle delay: text renderers see the position moved back by the delay,
 *   so a positive delay shows each cue later.
 * - Audio delay: audio drives the playback clock, so the picture is shifted
 *   instead. Video renderers see the position moved forward by the delay, so
 *   with a positive delay the sound comes later than the picture.
 */
@UnstableApi
public class DelayRenderersFactory extends DefaultRenderersFactory {

    /** Current delays, written from the UI thread and read on the playback thread. */
    public static final class Delays {
        public volatile float volumeGain = 1f;
        public volatile int soundMode;
        public volatile long subtitleDelayUs = 0;
        public volatile long audioDelayUs = 0;
    }

    public interface SoftwareVideoRendererProvider {
        Renderer createRenderer(long allowedVideoJoiningTimeMs, Handler eventHandler, VideoRendererEventListener eventListener, int maxDroppedFrames);
        boolean supports(Format format);
        boolean supportsMime(String mimeType);
    }

    @Nullable
    private static volatile SoftwareVideoRendererProvider softwareVideoRendererProvider;

    private final Delays delays;
    private boolean preferFfmpegVideoDecoder;

    public static void setSoftwareVideoRendererProvider(@Nullable SoftwareVideoRendererProvider provider) {
        softwareVideoRendererProvider = provider;
    }

    public static boolean supportsSoftwareVideoDecoder(@Nullable Format format) {
        SoftwareVideoRendererProvider provider = softwareVideoRendererProvider;
        return format != null && provider != null && provider.supports(format);
    }

    public static boolean supportsSoftwareVideoDecoderMime(@Nullable String mimeType) {
        SoftwareVideoRendererProvider provider = softwareVideoRendererProvider;
        return mimeType != null && provider != null && provider.supportsMime(mimeType);
    }

    public DelayRenderersFactory(Context context, Delays delays) {
        super(context);
        this.delays = delays;
    }

    public DelayRenderersFactory setPreferFfmpegVideoDecoder(boolean preferFfmpegVideoDecoder) {
        this.preferFfmpegVideoDecoder = preferFfmpegVideoDecoder;
        return this;
    }

    @Override
    protected AudioSink buildAudioSink(Context context, boolean enableFloatOutput,
            boolean enableAudioTrackPlaybackParams) {
        return new DefaultAudioSink.Builder(context)
                // Media3 converts other decoded PCM formats to 16-bit before this processor.
                .setEnableFloatOutput(false)
                .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                .setAudioProcessors(new AudioProcessor[]{})
                .build();
    }

    @Override
    protected void buildVideoRenderers(
            @NonNull Context context,
            int extensionRendererMode,
            @NonNull MediaCodecSelector mediaCodecSelector,
            boolean enableDecoderFallback,
            @NonNull Handler eventHandler,
            @NonNull VideoRendererEventListener eventListener,
            long allowedVideoJoiningTimeMs,
            @NonNull ArrayList<Renderer> out) {
        SoftwareVideoRendererProvider provider = softwareVideoRendererProvider;
        if (preferFfmpegVideoDecoder && provider != null) {
            out.add(new OffsetRenderer(
                    provider.createRenderer(allowedVideoJoiningTimeMs, eventHandler, eventListener,
                            MAX_DROPPED_VIDEO_FRAME_COUNT_TO_NOTIFY),
                    delays,
                    false));
        }
        ArrayList<Renderer> built = new ArrayList<>();
        super.buildVideoRenderers(context, extensionRendererMode, mediaCodecSelector,
                enableDecoderFallback, eventHandler, eventListener, allowedVideoJoiningTimeMs, built);
        for (Renderer renderer : built) {
            out.add(new OffsetRenderer(renderer, delays, false));
        }
        if (!preferFfmpegVideoDecoder && provider != null) {
            // Track selection picks the renderer with the best format support, so an uncapped
            // FFmpeg renderer would beat a hardware decoder that only reports
            // FORMAT_EXCEEDS_CAPABILITIES (4K or Dolby Vision on mid-range chips). Capping it
            // keeps MediaCodec first and leaves FFmpeg for formats no MediaCodec can take.
            out.add(new FallbackVideoRenderer(
                    provider.createRenderer(allowedVideoJoiningTimeMs, eventHandler, eventListener,
                            MAX_DROPPED_VIDEO_FRAME_COUNT_TO_NOTIFY),
                    delays));
        }
    }

    @Override
    protected void buildTextRenderers(
            @NonNull Context context,
            @NonNull TextOutput output,
            @NonNull Looper outputLooper,
            int extensionRendererMode,
            @NonNull ArrayList<Renderer> out) {
        ArrayList<Renderer> built = new ArrayList<>();
        super.buildTextRenderers(context, output, outputLooper, extensionRendererMode, built);
        for (Renderer renderer : built) {
            out.add(new OffsetRenderer(renderer, delays, true));
        }
    }

    private static final class FallbackVideoRenderer extends OffsetRenderer {
        private final RendererCapabilities capabilities;

        FallbackVideoRenderer(Renderer renderer, Delays delays) {
            super(renderer, delays, false);
            capabilities = new CappedCapabilities(renderer.getCapabilities());
        }

        @NonNull
        @Override
        public RendererCapabilities getCapabilities() {
            return capabilities;
        }
    }

    private static final class CappedCapabilities implements RendererCapabilities {
        private final RendererCapabilities delegate;

        CappedCapabilities(RendererCapabilities delegate) {
            this.delegate = delegate;
        }

        @NonNull
        @Override
        public String getName() {
            return delegate.getName();
        }

        @Override
        public int getTrackType() {
            return delegate.getTrackType();
        }

        @Override
        public int supportsFormat(@NonNull Format format) throws ExoPlaybackException {
            int support = delegate.supportsFormat(format);
            int formatSupport = RendererCapabilities.getFormatSupport(support);
            if (formatSupport <= C.FORMAT_EXCEEDS_CAPABILITIES) return support;
            return (support & ~RendererCapabilities.FORMAT_SUPPORT_MASK) | C.FORMAT_EXCEEDS_CAPABILITIES;
        }

        @Override
        public int supportsMixedMimeTypeAdaptation() throws ExoPlaybackException {
            return delegate.supportsMixedMimeTypeAdaptation();
        }

        @Override
        public void setListener(@NonNull Listener listener) {
            delegate.setListener(listener);
        }

        @Override
        public void clearListener() {
            delegate.clearListener();
        }
    }

    private static class OffsetRenderer implements Renderer {
        private final Renderer delegate;
        private final Delays delays;
        private final boolean isText;

        OffsetRenderer(Renderer renderer, Delays delays, boolean isText) {
            this.delegate = renderer;
            this.delays = delays;
            this.isText = isText;
        }


        @Override public String getName() { return delegate.getName(); }
        @Override public int getTrackType() { return delegate.getTrackType(); }
        @Override public RendererCapabilities getCapabilities() { return delegate.getCapabilities(); }
        @Override public void init(int index, androidx.media3.exoplayer.analytics.PlayerId playerId, androidx.media3.common.util.Clock clock) { delegate.init(index, playerId, clock); }
        @Override public androidx.media3.exoplayer.MediaClock getMediaClock() { return delegate.getMediaClock(); }
        @Override public int getState() { return delegate.getState(); }
        @Override public void start() throws ExoPlaybackException { delegate.start(); }
        @Override public void replaceStream(androidx.media3.common.Format[] formats, androidx.media3.exoplayer.source.SampleStream stream, long startPositionUs, long offsetUs, androidx.media3.exoplayer.source.MediaSource.MediaPeriodId mediaPeriodId) throws ExoPlaybackException { delegate.replaceStream(formats, stream, startPositionUs, offsetUs, mediaPeriodId); }
        @Override public androidx.media3.exoplayer.source.SampleStream getStream() { return delegate.getStream(); }
        @Override public boolean hasReadStreamToEnd() { return delegate.hasReadStreamToEnd(); }
        @Override public long getReadingPositionUs() { return delegate.getReadingPositionUs(); }
        @Override public void setCurrentStreamFinal() { delegate.setCurrentStreamFinal(); }
        @Override public boolean isCurrentStreamFinal() { return delegate.isCurrentStreamFinal(); }
        @Override public void maybeThrowStreamError() throws java.io.IOException { delegate.maybeThrowStreamError(); }
        @Override public void stop() { delegate.stop(); }
        @Override public void disable() { delegate.disable(); }
        @Override public void reset() { delegate.reset(); }
        @Override public void release() { delegate.release(); }
        @Override public void setTimeline(androidx.media3.common.Timeline timeline) { delegate.setTimeline(timeline); }
        @Override public boolean isReady() { return delegate.isReady(); }
        @Override public boolean isEnded() { return delegate.isEnded(); }
        @Override public void handleMessage(int messageType, Object message) throws ExoPlaybackException { delegate.handleMessage(messageType, message); }

        private long shift(long positionUs) {
            return isText
                    ? positionUs - delays.subtitleDelayUs
                    : positionUs + delays.audioDelayUs;
        }

        // The start and reset positions are shifted too, so after a seek the
        // renderer skips to the same shifted time it is then rendered at.
        @Override
        public void enable(
                @NonNull RendererConfiguration configuration,
                @NonNull Format[] formats,
                @NonNull SampleStream stream,
                long positionUs,
                boolean joining,
                boolean mayRenderStartOfStream,
                long startPositionUs,
                long offsetUs,
                @NonNull MediaSource.MediaPeriodId mediaPeriodId) throws ExoPlaybackException {
            delegate.enable(configuration, formats, stream, shift(positionUs), joining,
                    mayRenderStartOfStream, startPositionUs, offsetUs, mediaPeriodId);
        }

        @Override
        public void resetPosition(long positionUs) throws ExoPlaybackException {
            delegate.resetPosition(shift(positionUs));
        }

        @Override
        public void render(long positionUs, long elapsedRealtimeUs) throws ExoPlaybackException {
            delegate.render(shift(positionUs), elapsedRealtimeUs);
        }

        @Override
        public long getDurationToProgressUs(long positionUs, long elapsedRealtimeUs) {
            return delegate.getDurationToProgressUs(shift(positionUs), elapsedRealtimeUs);
        }
    }
}