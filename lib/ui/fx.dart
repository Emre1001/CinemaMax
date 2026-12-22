import 'package:flutter/material.dart';

import '../perf.dart';
import '../store.dart';
import 'common.dart';
import 'motion.dart';

export 'motion.dart';

/// Knopf: [primary] in Akzentfarbe, sonst hell umrandet.
class GlowButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary, autofocus, big, leading;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  const GlowButton({
    super.key,
    required this.label,
    required this.onTap,
    this.focusNode,
    this.icon,
    this.primary = false,
    this.autofocus = false,
    this.big = false,
    this.leading = false,
  });

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final fg = primary ? store.onAccent : ink(1);
    final i = icon == null ? null : Icon(icon, size: big ? 22 : 19, color: fg);
    return Tap(
      autofocus: autofocus,
      focusNode: focusNode,
      onTap: onTap,
      radius: 14,
      scale: 1.06,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: big ? 32 : 20, vertical: big ? 18 : 13),
        decoration: BoxDecoration(
          color: primary ? accent : ink(.07),
          border: primary ? null : Border.all(color: ink(.12)),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (leading && i != null) ...[i, const SizedBox(width: 10)],
          Text(label, style: TextStyle(color: fg, fontSize: big ? 18 : 15, fontWeight: FontWeight.w700)),
          if (!leading && i != null) ...[const SizedBox(width: 10), i],
        ]),
      ),
    );
  }
}

/// Alte Seite im ersten Drittel des Wechsels ausblenden, wenn eine neue darüber kommt (und beim Zurück
/// erst im letzten Drittel wieder einblenden). Seiten sind durchsichtig (gemeinsamer Hintergrund):
/// ohne das sieht man beide Seiten übereinander.
final _fadeOut = Tween(begin: 1.0, end: 0.0).chain(CurveTween(curve: const Interval(0, .3, curve: Curves.easeIn)));
final _fadeIn = CurveTween(curve: Curves.easeOut);
final _shown = CurveTween(curve: const Interval(.3, 1, curve: Motion.enter));
final _grow = Tween(begin: .965, end: 1.0).chain(_shown);
// Tiefer hinein kommt von rechts, die alte Seite weicht nach links; Zurück spiegelt es
final _slideIn = Tween(begin: const Offset(.045, 0), end: Offset.zero).chain(_shown);
final _slideOut = Tween(begin: Offset.zero, end: const Offset(-.03, 0))
    .chain(CurveTween(curve: const Interval(0, .45, curve: Curves.easeIn)));

Widget fxOutgoing(Animation<double> secondary, Widget child) {
  if (store.reduceMotion) return child;
  // drive statt CurvedAnimation: Übergänge bauen bei jedem Bild neu, und jede CurvedAnimation hängt sich
  // dauerhaft an die Animation der Seite (Hunderte Zuhörer je Seitenwechsel)
  return FadeTransition(
    opacity: secondary.drive(_fadeOut),
    child: SlideTransition(position: secondary.drive(_slideOut), child: child),
  );
}

/// Einblenden ohne Gleiten (Startbild → App, Einrichtung → Start). Blendet auch selbst aus, wenn danach
/// eine Seite darüber geöffnet wird, z. B. IPTV oder M3U/Xtream/Stalker vom Startbildschirm.
Route<T> fxFadeRoute<T>(Widget page, {int ms = 360}) => PageRouteBuilder<T>(
      transitionDuration: fxMs(ms),
      reverseTransitionDuration: fxMs(280),
      pageBuilder: (_, _, _) => page,
      transitionsBuilder: (_, a, secondary, child) => fxOutgoing(
        secondary,
        FadeTransition(opacity: a.drive(_fadeIn), child: child),
      ),
    );

/// Seitenwechsel: neue Seite gleitet aus der Tiefe herein, leicht vergrößert, die alte weicht zur Seite.
class FxPageTransitions extends PageTransitionsBuilder {
  const FxPageTransitions();

  @override
  Duration get transitionDuration => fxMs(440);

  @override
  Duration get reverseTransitionDuration => fxMs(320);

  /// Seite darunter ist keine normale Seite (z. B. Startbildschirm nach Startbild/Einrichtung): Flutter friert
  /// dann deren eigenes Ausblenden ein und nimmt nur diese Übergabe. Ohne sie blieb der Startbildschirm beim
  /// Öffnen von IPTV oder M3U/Xtream/Stalker voll sichtbar und beide Seiten lagen übereinander.
  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      (_, _, secondaryAnimation, _, child) => fxOutgoing(secondaryAnimation, child ?? const SizedBox.shrink());

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    if (store.reduceMotion) return child;
    // Fade-Through: die alte Seite ist im ersten Drittel weg, erst danach kommt die neue.
    // Gleiche Kurve auch beim Zurück: oben liegende Seite geht zuerst, die darunter kommt danach
    return fxOutgoing(
      secondaryAnimation,
      FadeTransition(
        opacity: animation.drive(_shown),
        child: SlideTransition(
          position: animation.drive(_slideIn),
          child: Perf.lite ? child : ScaleTransition(scale: animation.drive(_grow), child: child),
        ),
      ),
    );
  }
}
