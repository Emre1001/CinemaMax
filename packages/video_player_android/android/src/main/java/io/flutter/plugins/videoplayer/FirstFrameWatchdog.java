package io.flutter.plugins.videoplayer;

import android.os.Handler;
import androidx.annotation.NonNull;
import androidx.annotation.OptIn;
import androidx.media3.common.C;
import androidx.media3.common.Player;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.DecoderCounters;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector;

/**
 * CinemaMax: erkennt „Ton oder Ladekreis, aber schwarzes Bild“. Manche TV-Decoder nehmen einen 4K-Stream an und
 * liefern nie ein Bild, ohne einen Fehler zu melden. Dann erst den Decoder neu öffnen (ohne Tunneling), hilft das
 * nicht, einen Fehler melden: die App wechselt damit Videoausgabe oder Player.
 */
@OptIn(markerClass = UnstableApi.class)
final class FirstFrameWatchdog {
  /** Kennung in der Fehlermeldung, siehe ExoEngine in lib/playback.dart. */
  static final String ERROR = "NoVideoFrame";

  static final long TICK_MS = 1000;
  static final int LIMIT = 5; // Sekunden mit Decoder und Daten, aber ohne Bild

  private final ExoPlayer player;
  private final VideoPlayerCallbacks events;
  private final Handler handler;
  private int stuck = 0;
  private boolean retried = false;
  private boolean stopped = false;

  FirstFrameWatchdog(@NonNull ExoPlayer player, @NonNull VideoPlayerCallbacks events, @NonNull Handler handler) {
    this.player = player;
    this.events = events;
    this.handler = handler;
  }

  void start() {
    handler.postDelayed(this::tick, TICK_MS);
  }

  void stop() {
    stopped = true;
  }

  private void tick() {
    if (stopped) return;
    DecoderCounters c = player.getVideoDecoderCounters();
    if (c != null) {
      c.ensureUpdated();
      if (c.renderedOutputBufferCount > 0) return; // Bild da: fertig
    }
    int state = player.getPlaybackState();
    // Nur zählen, wenn es am Decoder liegt: offen, Daten sind da, Wiedergabe gewünscht
    boolean waiting =
        c != null
            && c.decoderInitCount > c.decoderReleaseCount
            && player.getPlayWhenReady()
            && (state == Player.STATE_READY || state == Player.STATE_BUFFERING)
            && player.getTotalBufferedDuration() >= 1500;
    stuck = waiting ? stuck + 1 : 0;
    if (stuck >= LIMIT) {
      stuck = 0;
      if (retried) {
        player.stop();
        events.onError("VideoError", "Video player had error " + ERROR + ": decoder delivered no picture", null);
        return;
      }
      retried = true;
      reopenDecoder();
    }
    start();
  }

  private void reopenDecoder() {
    if (player.getTrackSelector() instanceof DefaultTrackSelector) {
      DefaultTrackSelector selector = (DefaultTrackSelector) player.getTrackSelector();
      selector.setParameters(selector.buildUponParameters().setTunnelingEnabled(false));
    }
    setVideoDisabled(true);
    // Hardware-Decoder brauchen einen Moment, bis sie wieder frei sind
    handler.postDelayed(
        () -> {
          if (!stopped) setVideoDisabled(false);
        },
        300);
  }

  private void setVideoDisabled(boolean disabled) {
    player.setTrackSelectionParameters(
        player.getTrackSelectionParameters().buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, disabled).build());
  }
}
