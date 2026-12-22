package io.flutter.plugins.videoplayer;

import android.content.Context;
import android.os.Handler;
import android.util.Pair;
import androidx.annotation.NonNull;
import androidx.annotation.OptIn;
import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.Renderer;
import androidx.media3.exoplayer.RendererCapabilities;
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo;
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector;
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil;
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil.DecoderQueryException;
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer;
import androidx.media3.exoplayer.video.VideoRendererEventListener;
import java.util.ArrayList;
import java.util.List;

/**
 * CinemaMax: Video-Renderer für Fernseher.
 *
 * <p>Der Player lädt, bevor Flutter die SurfaceView anlegt. ExoPlayer öffnet den Decoder dann auf einer
 * unsichtbaren Ersatzfläche und tauscht sie später im Betrieb aus (MediaCodec.setOutputSurface). Bei 4K/HDR
 * kommen TV-Decoder (z. B. Nvidia Shield) damit nicht sicher zurecht: Ton läuft, das Bild bleibt schwarz.
 * Hier wartet der Decoder auf die echte Fläche und wird bei einem Wechsel neu geöffnet.
 */
@OptIn(markerClass = UnstableApi.class)
final class TvRenderersFactory extends DefaultRenderersFactory {
  private final boolean surfaceView;

  TvRenderersFactory(@NonNull Context context, boolean surfaceView) {
    super(context);
    this.surfaceView = surfaceView;
  }

  @Override
  protected void buildVideoRenderers(
      @NonNull Context context,
      int extensionRendererMode,
      @NonNull MediaCodecSelector selector,
      boolean enableDecoderFallback,
      @NonNull Handler eventHandler,
      @NonNull VideoRendererEventListener eventListener,
      long allowedVideoJoiningTimeMs,
      @NonNull ArrayList<Renderer> out) {
    // Andere Video-Renderer (libvpx, dav1d) sind nicht eingebaut: super würde nur denselben Renderer anlegen
    out.add(
        new TvVideoRenderer(
            new MediaCodecVideoRenderer.Builder(context)
                .setCodecAdapterFactory(getCodecAdapterFactory())
                .setMediaCodecSelector(selector)
                .setAllowedJoiningTimeMs(allowedVideoJoiningTimeMs)
                .setEnableDecoderFallback(enableDecoderFallback)
                .setEventHandler(eventHandler)
                .setEventListener(eventListener)
                .setMaxDroppedFramesToNotify(MAX_DROPPED_VIDEO_FRAME_COUNT_TO_NOTIFY),
            context,
            surfaceView));
  }

  /**
   * Dolby Vision Profil 7 (UHD-Blu-ray) enthält ein normales HDR10-Bild. Media3 kennt dafür keinen
   * Ersatz-Decoder und bliebe ohne passenden Dolby-Decoder schwarz: dann als HEVC abspielen.
   */
  static boolean hasHevcBase(@NonNull Format format) {
    if (!MimeTypes.VIDEO_DOLBY_VISION.equals(format.sampleMimeType)) return false;
    Pair<Integer, Integer> profile = MediaCodecUtil.getCodecProfileAndLevel(format);
    return profile != null
        && profile.first == android.media.MediaCodecInfo.CodecProfileLevel.DolbyVisionProfileDvheDtb;
  }

  private static final class TvVideoRenderer extends MediaCodecVideoRenderer {
    private final Context context;
    private final boolean surfaceView;

    TvVideoRenderer(Builder builder, Context context, boolean surfaceView) {
      super(builder);
      this.context = context;
      this.surfaceView = surfaceView;
    }

    @Override
    protected boolean codecNeedsSetOutputSurfaceWorkaround(@NonNull String name) {
      return surfaceView || super.codecNeedsSetOutputSurfaceWorkaround(name);
    }

    @Override
    protected int supportsFormat(@NonNull MediaCodecSelector selector, @NonNull Format format)
        throws DecoderQueryException {
      int support = super.supportsFormat(selector, format);
      if (RendererCapabilities.getFormatSupport(support) == C.FORMAT_HANDLED || !hasHevcBase(format)) return support;
      return super.supportsFormat(selector, hevc(format));
    }

    @NonNull
    @Override
    protected List<MediaCodecInfo> getDecoderInfos(
        @NonNull MediaCodecSelector selector, @NonNull Format format, boolean requiresSecureDecoder)
        throws DecoderQueryException {
      List<MediaCodecInfo> found = super.getDecoderInfos(selector, format, requiresSecureDecoder);
      if (!hasHevcBase(format)) return found;
      // Dolby-Decoder, die Profil 7 wirklich können, zuerst; danach HEVC, zuletzt der Rest
      List<MediaCodecInfo> out = new ArrayList<>(), rest = new ArrayList<>();
      for (MediaCodecInfo info : found) (info.isFormatSupported(context, format) ? out : rest).add(info);
      out.addAll(super.getDecoderInfos(selector, hevc(format), requiresSecureDecoder));
      out.addAll(rest);
      return out;
    }

    private static Format hevc(Format format) {
      return format.buildUpon().setSampleMimeType(MimeTypes.VIDEO_H265).setCodecs(null).build();
    }
  }
}
