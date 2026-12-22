import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../perf.dart';
import '../store.dart';

/// Bewegungssprache der App: Kurven, Dauern und Bausteine, die alle Ansichten teilen. Alles achtet auf
/// „Animationen reduzieren“ und den Leistungsmodus ([Perf]).

/// Animationsdauer: bei „Animationen reduzieren“ sofort, im Modus „Flüssig“ kürzer.
Duration fxMs(int ms) =>
    store.reduceMotion ? Duration.zero : Duration(milliseconds: Perf.lite ? (ms * .6).round() : ms);

/// Dauer-Animationen und bildschirmgroße Effekte nur bei voller Leistung.
bool get fxRich => !store.reduceMotion && !Perf.lite;

abstract final class Motion {
  /// Ankommen: schnell los, weich landen.
  static const enter = Cubic(.16, 1, .3, 1);

  /// Gehen: kurz und zügig.
  static const exit = Cubic(.7, 0, .84, 0);

  /// Bedienelemente: Feder mit rund 5 % Überschwingen.
  static const spring = _Spring();
}

class _Spring extends Curve {
  const _Spring();

  @override
  double transformInternal(double t) {
    const zeta = .69, omega = 9.0;
    final wd = omega * math.sqrt(1 - zeta * zeta);
    return 1 - math.exp(-zeta * omega * t) * (math.cos(wd * t) + zeta * omega / wd * math.sin(wd * t));
  }
}

/// Mitte des zuletzt ausgelösten Bedienelements: Dialoge wachsen von dort, der Farbwechsel startet dort.
abstract final class FxOrigin {
  static Offset? _point;
  static DateTime _at = DateTime(0);

  static void mark(BuildContext c) {
    final b = c.findRenderObject();
    if (b is! RenderBox || !b.hasSize) return;
    _point = b.localToGlobal(b.size.center(Offset.zero));
    _at = DateTime.now();
  }

  /// null, wenn die letzte Auslösung länger her ist (Dialog kam von selbst, z. B. Update-Hinweis).
  static Offset? get recent => DateTime.now().difference(_at) < const Duration(seconds: 2) ? _point : null;

  static Alignment alignment(Size s) {
    final p = recent;
    if (p == null || s.isEmpty) return Alignment.center;
    return Alignment((p.dx / s.width * 2 - 1).clamp(-1, 1), (p.dy / s.height * 2 - 1).clamp(-1, 1));
  }
}

/// Wie [showDialog], der Dialog wächst aber aus dem Element heraus, das ihn geöffnet hat.
Future<T?> fxDialog<T>({required BuildContext context, required WidgetBuilder builder, bool barrierDismissible = true}) {
  final from = FxOrigin.alignment(MediaQuery.sizeOf(context));
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: .62),
    transitionDuration: fxMs(380),
    pageBuilder: (c, _, _) => SafeArea(child: Builder(builder: builder)),
    transitionBuilder: (_, a, _, child) {
      final closing = a.status == AnimationStatus.reverse;
      final v = closing ? Curves.easeOut.transform(a.value) : Motion.spring.transform(a.value);
      return FadeTransition(
        opacity: a.drive(CurveTween(curve: const Interval(0, .45, curve: Curves.easeOut))),
        child: Transform.scale(scale: .86 + .14 * v, alignment: from, child: child),
      );
    },
  );
}

/// Taucht nach [index] Schritten von unten auf (gestaffelter Seitenaufbau).
class Rise extends StatefulWidget {
  final int index;
  final Widget child;
  final double distance;

  /// Gleich fertig zeigen (Kacheln, die erst beim Scrollen entstehen).
  final bool still;
  const Rise(this.index, {super.key, required this.child, this.distance = 28, this.still = false});

  @override
  State<Rise> createState() => _RiseState();
}

class _RiseState extends State<Rise> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: fxMs(420));
  late final _v = _c.drive(CurveTween(curve: Motion.enter));
  Timer? _t;

  @override
  void initState() {
    super.initState();
    if (store.reduceMotion || widget.still) {
      _c.value = 1;
    } else {
      // Höchstens ~0,5 s Staffelung: lange Listen sollen nicht warten
      final step = Perf.lite ? 25 : 45;
      _t = Timer(Duration(milliseconds: 30 + math.min(widget.index, 12) * step), _c.forward);
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    _c.dispose();
    super.dispose();
  }

  // Aufbau bleibt immer gleich: würde die Hülle am Ende entfernt, entstünde das Kind neu und verlöre dabei
  // Fokus und Bild. Volle Deckkraft kostet beim Zeichnen nichts.
  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: _v,
        child: AnimatedBuilder(
          animation: _v,
          child: widget.child,
          builder: (_, child) => Transform.translate(offset: Offset(0, (1 - _v.value) * widget.distance), child: child),
        ),
      );
}

/// Merkt sich den Aufbau einer Liste: nur die ersten Kacheln direkt danach staffeln, nicht die beim Scrollen.
class Born {
  final _at = DateTime.now();
  bool still(int i, [int max = 10]) =>
      i >= max || Perf.lite || DateTime.now().difference(_at) > const Duration(milliseconds: 500);
}

/// Wechselt den Inhalt mit Richtung: höherer [order] kommt von rechts (oder unten), niedrigerer von der
/// anderen Seite. Nur der neue Inhalt bewegt sich, der alte ist sofort weg: so laufen nie zwei schwere
/// Listen oder zwei Vorschau-Player gleichzeitig.
class FxSwitch extends StatefulWidget {
  final Object id;
  final int order;
  final Axis axis;
  final double distance;
  final Widget child;
  const FxSwitch({
    super.key,
    required this.id,
    this.order = 0,
    this.axis = Axis.horizontal,
    this.distance = 36,
    required this.child,
  });

  @override
  State<FxSwitch> createState() => _FxSwitchState();
}

class _FxSwitchState extends State<FxSwitch> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, value: 1);
  late final _v = _c.drive(CurveTween(curve: Motion.enter));
  int _dir = 1;

  @override
  void didUpdateWidget(FxSwitch old) {
    super.didUpdateWidget(old);
    if (old.id == widget.id) return;
    _dir = widget.order < old.order ? -1 : 1;
    _c.duration = fxMs(400);
    _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: _v,
        child: AnimatedBuilder(
          animation: _v,
          child: KeyedSubtree(key: ValueKey(widget.id), child: widget.child),
          builder: (_, child) {
            final d = (1 - _v.value) * widget.distance * _dir;
            return Transform.translate(
                offset: widget.axis == Axis.horizontal ? Offset(d, 0) : Offset(0, d), child: child);
          },
        ),
      );
}

/// Text oder Symbol, das bei jeder Änderung ([id]) weich ins neue übergeht.
class FxMorph extends StatelessWidget {
  final Object? id;
  final Widget child;
  final bool turn;
  final Alignment alignment;
  const FxMorph({super.key, required this.id, required this.child, this.turn = false, this.alignment = Alignment.centerLeft});

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: fxMs(340),
        reverseDuration: fxMs(150),
        switchInCurve: Motion.enter,
        switchOutCurve: Curves.easeIn,
        layoutBuilder: (cur, prev) => Stack(alignment: alignment, children: [...prev, ?cur]),
        transitionBuilder: (c, a) => FadeTransition(
          opacity: a,
          child: turn
              ? RotationTransition(turns: Tween(begin: -.15, end: 0.0).animate(a), child: ScaleTransition(scale: a, child: c))
              : SlideTransition(position: Tween(begin: const Offset(0, .35), end: Offset.zero).animate(a), child: c),
        ),
        child: KeyedSubtree(key: ValueKey(id), child: child),
      );
}

/// Ladeplatzhalter in Form des späteren Inhalts; atmet nur bei voller Leistung.
class FxPulse extends StatefulWidget {
  final Widget child;
  const FxPulse({super.key, required this.child});

  @override
  State<FxPulse> createState() => _FxPulseState();
}

class _FxPulseState extends State<FxPulse> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100), value: 1);

  @override
  void initState() {
    super.initState();
    if (fxRich) _c.repeat(reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _c.drive(Tween(begin: .45, end: 1.0).chain(CurveTween(curve: Curves.easeInOut))), child: widget.child);
}

/// Hell/Dunkel und Sprache wechseln: das alte Bild bleibt kurz stehen, das neue wächst als Kreis aus dem
/// angetippten Element ([origin]) oder blendet ohne Ursprung über.
class FxReveal extends StatefulWidget {
  final Widget child;
  const FxReveal({super.key, required this.child});

  static _FxRevealState? _state;

  static Future<void> run(VoidCallback change, {Offset? origin}) async {
    final s = _state;
    if (s == null || store.reduceMotion || s._shot != null) return change();
    await s._run(change, origin);
  }

  @override
  State<FxReveal> createState() => _FxRevealState();
}

class _FxRevealState extends State<FxReveal> with SingleTickerProviderStateMixin {
  final _key = GlobalKey();
  late final _c = AnimationController(vsync: this);
  ui.Image? _shot;
  Offset? _origin;

  @override
  void initState() {
    super.initState();
    FxReveal._state = this;
  }

  @override
  void dispose() {
    if (identical(FxReveal._state, this)) FxReveal._state = null;
    _c.dispose();
    _shot?.dispose();
    super.dispose();
  }

  Future<void> _run(VoidCallback change, Offset? origin) async {
    try {
      await WidgetsBinding.instance.endOfFrame;
      final dpr = mounted ? MediaQuery.devicePixelRatioOf(context) : 1.0;
      final shot = await (_key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
          .toImage(pixelRatio: Perf.lite ? 1 : dpr);
      if (!mounted || _shot != null) {
        shot.dispose();
        return change();
      }
      setState(() {
        _shot = shot;
        _origin = origin;
      });
    } catch (_) {
      return change(); // kein Abbild möglich: sofort umschalten
    }
    change();
    _c.duration = fxMs(origin == null ? 320 : 700);
    _c.value = 0;
    // Erst wenn das neue Bild gezeichnet ist: der Neuaufbau aller Texte und Farben dauert ein, zwei Bilder
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await _c.forward(from: 0).orCancel.catchError((_) {});
    if (!mounted) return;
    final old = _shot;
    setState(() => _shot = null);
    old?.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        RepaintBoundary(key: _key, child: widget.child),
        if (_shot != null)
          Positioned.fill(
            child: AbsorbPointer(
              child: _origin == null
                  ? FadeTransition(opacity: ReverseAnimation(_c), child: RawImage(image: _shot, fit: BoxFit.fill))
                  : ClipPath(clipper: _Hole(_c, _origin!), child: RawImage(image: _shot, fit: BoxFit.fill)),
            ),
          ),
      ]);
}

/// Altes Bild mit wachsendem Loch: darunter ist schon das neue zu sehen.
class _Hole extends CustomClipper<Path> {
  final Animation<double> t;
  final Offset origin;
  _Hole(this.t, this.origin) : super(reclip: t);

  @override
  Path getClip(Size s) {
    final far = Offset(math.max(origin.dx, s.width - origin.dx), math.max(origin.dy, s.height - origin.dy)).distance;
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & s)
      ..addOval(Rect.fromCircle(center: origin, radius: far * Curves.easeOutCubic.transform(t.value)));
  }

  @override
  bool shouldReclip(_Hole old) => old.origin != origin;
}

DateTime _lastFocus = DateTime(0);

/// Pfeiltasten: das Ziel weich in die Mitte holen statt den Bildschirm springen zu lassen. Bei gedrückter
/// Taste ohne Animation, sonst liefe der Fokus dem Scrollen (und noch nicht gebauten Kacheln) davon.
void _focusTo(FocusNode node,
    {ScrollPositionAlignmentPolicy? alignmentPolicy, double? alignment, Duration? duration, Curve? curve}) {
  final now = DateTime.now();
  final fast = now.difference(_lastFocus) < const Duration(milliseconds: 170);
  _lastFocus = now;
  node.requestFocus();
  final c = node.context;
  if (c == null) return;
  Scrollable.ensureVisible(c, alignment: .5, duration: fast ? Duration.zero : fxMs(260), curve: Motion.enter);
}

/// Fokusgruppe mit weichem Mitscrollen.
class FxGroup extends StatelessWidget {
  final Widget child;
  const FxGroup({super.key, required this.child});

  static final policy = ReadingOrderTraversalPolicy(requestFocusCallback: _focusTo);

  @override
  Widget build(BuildContext context) => FocusTraversalGroup(policy: policy, child: child);
}
