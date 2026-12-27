package io.flutter.plugins.videoplayer;

import android.media.MediaFormat;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.OptIn;
import androidx.media3.common.Format;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.video.VideoFrameMetadataListener;
import java.util.Arrays;

/**
 * CinemaMax: Bildrate des zuletzt geöffneten Videos für „Bildwiederholrate anpassen“ (MainActivity).
 *
 * <p>MPEG-TS und MKV nennen oft keine Bildrate, dann wird sie aus den Zeitstempeln der Bilder gemessen.
 */
@OptIn(markerClass = UnstableApi.class)
final class FrameRate implements VideoFrameMetadataListener {
  private static volatile float fps;

  /** 0 = noch unbekannt. */
  static float current() {
    return fps;
  }

  private final long[] times = new long[48];
  private int count;

  FrameRate() {
    fps = 0;
  }

  @Override
  public void onVideoFrameAboutToBeRendered(
      long presentationTimeUs, long releaseTimeNs, @NonNull Format format, @Nullable MediaFormat mediaFormat) {
    if (count >= times.length) return;
    if (format.frameRate > 0) {
      fps = format.frameRate;
      count = times.length;
      return;
    }
    times[count++] = presentationTimeUs;
    if (count == times.length) fps = measure(times);
  }

  /** Mittel der Bildabstände um den Median: Sprünge zählen nicht, auf ms gerundete Zeiten (MKV) gleichen sich aus. */
  static float measure(long[] times) {
    long[] steps = new long[times.length - 1];
    for (int i = 0; i < steps.length; i++) steps[i] = times[i + 1] - times[i];
    Arrays.sort(steps);
    long median = steps[steps.length / 2];
    if (median <= 0) return 0;
    long sum = 0;
    int n = 0;
    for (long s : steps) {
      if (s > median * 0.8 && s < median * 1.2) {
        sum += s;
        n++;
      }
    }
    return n == 0 ? 0 : 1_000_000f * n / sum;
  }
}
