import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../i18n.dart';
import '../store.dart';
import 'motion.dart';

// ---------------- Farben ----------------
/// Helles Erscheinungsbild aktiv (Einstellung „Erscheinungsbild“, „system“ folgt dem Gerät). Von der App gesetzt.
bool isLight = false;

/// Hell oder dunkel nach Einstellung und Gerät.
bool resolveLight() {
  final t = store.get('theme', 'system');
  return t == 'light' || (t == 'system' && PlatformDispatcher.instance.platformBrightness == Brightness.light);
}

/// Hell/Dunkel wechseln: das neue Aussehen wächst als Kreis aus dem gewählten Element.
void setTheme(String v) {
  final old = resolveLight(), next = v == 'system' ? PlatformDispatcher.instance.platformBrightness == Brightness.light : v == 'light';
  void change() => store.set('theme', v);
  old == next ? change() : FxReveal.run(change, origin: FxOrigin.recent);
}

/// Sprache wechseln: alle Texte blenden gemeinsam über.
void setLang(String v) => FxReveal.run(() => store.set('lang', v));

Color get bg => isLight ? const Color(0xFFF5F5F7) : kBg;
Color get surface => isLight ? const Color(0xFFFFFFFF) : kSurface;
Color get surface2 => isLight ? const Color(0xFFE8E8ED) : kSurface2;
Color get line => isLight ? const Color(0xFFDADAE0) : kLine;
Color get textDim => isLight ? const Color(0xFF62626B) : kDim;

/// Schrift- und Symbolfarbe auf dem Hintergrund.
Color get fg => isLight ? const Color(0xFF111114) : Colors.white;

/// [fg] mit Deckkraft [a] (Rahmen, Flächen, gedimmte Schrift): ersetzt ink(.1) … white70.
Color ink(double a) => fg.withValues(alpha: a);

// Immer dunkel: Player über dem Video
const kBg = Color(0xFF08080A);
const kSurface = Color(0xFF151518);
const kSurface2 = Color(0xFF202025);
const kLine = Color(0xFF2B2B31);
const kDim = Color(0xFF9A9AA3);

// ---------------- Gerätetyp ----------------
enum Ff { phone, tablet, tv, desktop }

/// Wird beim Start per Platform-Channel gesetzt (Android TV / Leanback).
bool isAndroidTv = false;

Ff formFactor(BuildContext c) {
  switch (store.layout) {
    case 'phone': return Ff.phone;
    case 'tv': return Ff.tv;
    case 'desktop': return Ff.desktop;
  }
  if (isAndroidTv) return Ff.tv;
  if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) return Ff.desktop;
  return MediaQuery.sizeOf(c).shortestSide < 600 ? Ff.phone : Ff.tablet;
}

bool isWide(BuildContext c) => formFactor(c) != Ff.phone;

// ---------------- Fokussierbares Element (Touch, Maus, D-Pad) ----------------
final _activate = {
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.space,
  LogicalKeyboardKey.gameButtonA,
};

/// Fokussierbare Fläche: skaliert und umrandet sich bei Fokus.
/// OK = [onTap], OK lange halten / Menü-Taste = [onLongPress].
class Tap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final ValueChanged<bool>? onFocus;
  final bool autofocus;
  final FocusNode? focusNode;
  final double radius;
  final double scale;
  final bool fill; // Hintergrund bei Fokus aufhellen statt nur Rahmen

  const Tap({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onFocus,
    this.autofocus = false,
    this.focusNode,
    this.radius = 10,
    this.scale = 1.05,
    this.fill = false,
  });

  @override
  State<Tap> createState() => _TapState();
}

class _TapState extends State<Tap> {
  bool _focus = false, _hover = false, _longFired = false, _down = false, _press = false, _autofocused = false;
  FocusNode? _own;
  FocusNode get _node => widget.focusNode ?? (_own ??= FocusNode());

  // Autofokus nur auf der obersten Seite: Flutters eigener Autofokus holt sich den Fokus auch
  // hinter einem offenen Dialog (z. B. Update-Hinweis, während die Liste lädt) und die
  // Fernbedienung steuert dann etwas Unsichtbares. Sonst wartet er, bis der Dialog zu ist.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.autofocus || _autofocused || !(ModalRoute.isCurrentOf(context) ?? true)) return;
    _autofocused = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || FocusScope.of(context).focusedChild != null) return;
      _node.requestFocus();
      // Gewählter Eintrag weit unten in einer Liste (z. B. „Alle Länder“, 15. Tonspur): hinscrollen, sonst
      // steht der Fokus unsichtbar außerhalb und die Fernbedienung scheint nicht zu reagieren
      Scrollable.ensureVisible(context, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    });
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_mode);
  }

  void _mode(FocusHighlightMode _) {
    if (_focus && mounted) setState(() {});
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_mode);
    _own?.dispose();
    super.dispose();
  }

  /// Fokus sichtbar machen: Fernseher immer, sonst nur nach Tastatur-/Pfeil-Eingabe (nicht nach Tippen).
  bool get _ring => _focus && (isAndroidTv || FocusManager.instance.highlightMode == FocusHighlightMode.traditional);

  void _tap() {
    FxOrigin.mark(context);
    widget.onTap?.call();
  }

  void _long() {
    FxOrigin.mark(context);
    widget.onLongPress?.call();
  }

  void _pressed(bool v) {
    if (_press != v && mounted) setState(() => _press = v);
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.contextMenu && e is KeyDownEvent && widget.onLongPress != null) {
      _long();
      return KeyEventResult.handled;
    }
    if (!_activate.contains(k)) return KeyEventResult.ignored;
    if (e is KeyDownEvent) {
      _longFired = false;
      _down = true;
      _pressed(true);
    } else if (e is KeyRepeatEvent) {
      if (!_longFired && widget.onLongPress != null) {
        _longFired = true;
        _pressed(false);
        _long();
      }
    } else if (e is KeyUpEvent) {
      // Nur auslösen, wenn der Tastendruck hier begann (nicht nach Fokuswechsel/Seitenwechsel)
      _pressed(false);
      if (_down && !_longFired) _tap();
      _down = false;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final r = BorderRadius.circular(widget.radius);
    return Focus(
      focusNode: _node,
      onKeyEvent: _key,
      onFocusChange: (v) {
        setState(() {
          _focus = v;
          if (!v) _down = _press = false;
        });
        widget.onFocus?.call(v);
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap == null ? null : _tap,
          onLongPress: widget.onLongPress == null ? null : _long,
          onTapDown: widget.onTap == null ? null : (_) => _pressed(true),
          onTapUp: (_) => _pressed(false),
          onTapCancel: () => _pressed(false),
          child: AnimatedScale(
            // Drücken gibt nach, Fokus federt nach vorn
            scale: (_ring ? widget.scale : (_hover ? 1 + (widget.scale - 1) / 2 : 1)) * (_press ? .965 : 1),
            duration: fxMs(_press ? 90 : (_ring || _hover ? 460 : 220)),
            curve: _press || !(_ring || _hover) ? Curves.easeOutCubic : Motion.spring,
            child: AnimatedContainer(
              duration: store.anim,
              decoration: BoxDecoration(
                borderRadius: r,
                color: widget.fill && (_ring || _hover) ? ink(_ring ? .12 : .06) : null,
                boxShadow: _ring && !widget.fill
                    ? [BoxShadow(color: Colors.black.withValues(alpha: isLight ? .18 : .6), blurRadius: 24, offset: const Offset(0, 10))]
                    : null,
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: r,
                border: Border.all(
                  color: _ring ? (widget.fill ? accent : fg) : Colors.transparent,
                  width: 2,
                ),
              ),
              child: ClipRRect(borderRadius: r, child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------- Bild mit Platzhalter ----------------
class Artwork extends StatefulWidget {
  final String? url;
  final String label;
  final BoxFit fit;
  final double width;

  const Artwork(this.url, this.label, {super.key, this.fit = BoxFit.cover, this.width = 200});

  @override
  State<Artwork> createState() => _ArtworkState();
}

class _ArtworkState extends State<Artwork> {
  // Logo-Server brechen ab, wenn eine Liste Dutzende Bilder gleichzeitig anfragt: zweimal neu versuchen,
  // beim letzten Mal ohne Player-Kennung (manche Bild-Server sperren den VLC-User-Agent)
  int _try = 0;
  Timer? _retry;

  @override
  void didUpdateWidget(Artwork old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _retry?.cancel();
      _retry = null;
      _try = 0;
    }
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  void _failed(ImageProvider p, Object e) {
    if (_try >= 2 || _retry != null) return;
    debugPrint('Bild nicht geladen (${_try + 1}. Versuch): ${widget.url}: $e');
    _retry = Timer(Duration(seconds: _try == 0 ? 2 : 5), () async {
      await p.evict(); // Fehlschlag nicht aus dem Bild-Cache wiederholen
      if (!mounted) return;
      setState(() {
        _try++;
        _retry = null;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final Artwork(:url, :fit, :width) = widget;
    // Ohne Bild: ruhiges Symbol statt Buchstaben-Kürzel (Name steht ohnehin unter der Kachel)
    final placeholder = Container(
      color: surface2,
      alignment: Alignment.center,
      child: Icon(fit == BoxFit.contain ? Icons.tv_rounded : Icons.movie_outlined,
          color: ink(.24), size: fit == BoxFit.contain ? 30 : 38),
    );
    if (url == null || !store.get('showLogos', true)) return placeholder;
    final provider = ResizeImage.resizeIfNeeded(
      // Bild auf Anzeigegröße dekodieren: spart RAM, scrollt flüssig auf TV-Boxen
      (width * MediaQuery.devicePixelRatioOf(context)).round(),
      null,
      // Manche Logo-Server liefern nur an bekannte Player aus
      NetworkImage(url, headers: _try < 2 ? {'User-Agent': store.userAgent} : null),
    );
    final img = Image(
      key: ValueKey(_try), // neuer Versuch: Bild neu anfordern
      image: provider,
      fit: fit,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      errorBuilder: (_, e, _) {
        _failed(provider, e);
        return placeholder;
      },
      frameBuilder: (_, child, frame, sync) => sync || store.reduceMotion
          ? child
          : AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: const Duration(milliseconds: 220), child: child),
    );
    // Dunkle Senderlogos sind auf dunklem Grund unsichtbar: optional heller Hintergrund
    if (fit == BoxFit.contain && store.get('logoBg', 'dark') == 'light') {
      return DecoratedBox(
        decoration: BoxDecoration(color: const Color(0xFFE9E9EC), borderRadius: BorderRadius.circular(6)),
        child: Padding(padding: const EdgeInsets.all(6), child: img),
      );
    }
    return img;
  }
}

/// Sanfter Farbhintergrund aus einem Bild. Der Weichzeichner läuft nur einmal auf einem winzigen Bild, danach
/// wird das Ergebnis groß gezogen: kein Aufwand je Bild wie bei einem echten Weichzeichner (TV-Boxen).
class SoftBackdrop extends StatefulWidget {
  final String? url;
  const SoftBackdrop(this.url, {super.key});

  @override
  State<SoftBackdrop> createState() => _SoftBackdropState();
}

class _SoftBackdropState extends State<SoftBackdrop> {
  static const _w = 40;
  static final _cache = <String, ui.Image>{}; // je ~10 KB
  ui.Image? _image;
  ImageStream? _stream;
  late final _listener = ImageStreamListener(_loaded, onError: (_, _) {});
  bool _instant = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(SoftBackdrop old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _load();
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _image?.dispose();
    super.dispose();
  }

  void _load() {
    _stream?.removeListener(_listener);
    _stream = null;
    final u = widget.url;
    final hit = _cache[u];
    _image?.dispose();
    _image = hit?.clone();
    _instant = hit != null;
    if (hit != null || u == null || !u.startsWith('http') || !store.get('showLogos', true)) return;
    _stream = ResizeImage(NetworkImage(u, headers: {'User-Agent': store.userAgent}), width: _w).resolve(ImageConfiguration.empty)
      ..addListener(_listener);
  }

  Future<void> _loaded(ImageInfo info, bool _) async {
    final u = widget.url!, src = info.image;
    final h = (_w * src.height / src.width).round().clamp(8, 90);
    final rec = ui.PictureRecorder();
    Canvas(rec).drawImageRect(
      src,
      Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()),
      Rect.fromLTWH(0, 0, _w.toDouble(), h.toDouble()),
      Paint()
        ..filterQuality = FilterQuality.medium
        ..imageFilter = ui.ImageFilter.blur(sigmaX: 5, sigmaY: 5, tileMode: TileMode.clamp),
    );
    final pic = rec.endRecording();
    try {
      final out = await pic.toImage(_w, h);
      if (_cache.length >= 40) _cache.remove(_cache.keys.first)?.dispose();
      _cache.remove(u)?.dispose();
      _cache[u] = out;
      if (mounted && widget.url == u) {
        setState(() {
          _image?.dispose();
          _image = out.clone();
        });
      }
    } catch (_) {
      // Grafikspeicher knapp: dann ohne Hintergrund
    } finally {
      pic.dispose();
      info.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
        opacity: _image == null ? 0 : 1,
        duration: _instant ? Duration.zero : fxMs(500),
        child: SizedBox.expand(child: RawImage(image: _image, fit: BoxFit.cover, filterQuality: FilterQuality.medium)),
      );
}

/// Liste, die bei [offset] beginnt. Hält den ScrollController über Neuaufbauten und gibt ihn wieder frei.
class ScrollFrom extends StatefulWidget {
  final double offset;
  final Widget Function(ScrollController) builder;
  const ScrollFrom({super.key, required this.offset, required this.builder});

  @override
  State<ScrollFrom> createState() => _ScrollFromState();
}

class _ScrollFromState extends State<ScrollFrom> {
  late final _c = ScrollController(initialScrollOffset: math.max(0, widget.offset));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_c);
}

class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionTitle(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 22, 4, 10),
        child: Row(children: [
          Expanded(
            child: Text(text, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -.4)),
          ),
          ?trailing,
        ]),
      );
}

/// Kleine Pille-Schaltfläche, z. B. für Kategorien und Aktionen.
class Pill extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback? onTap;
  final bool autofocus;
  final bool primary;
  final FocusNode? focusNode;

  const Pill(this.label,
      {super.key,
      this.icon,
      this.selected = false,
      this.onTap,
      this.autofocus = false,
      this.primary = false,
      this.focusNode});

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final on = selected || primary;
    return Tap(
      onTap: onTap,
      autofocus: autofocus,
      focusNode: focusNode,
      radius: 100,
      scale: 1.06,
      child: AnimatedContainer(
        duration: fxMs(240),
        curve: Curves.easeOut,
        padding: EdgeInsets.symmetric(horizontal: primary ? 22 : 15, vertical: primary ? 12 : 9),
        color: on ? (primary ? accent : fg) : ink(isLight ? .07 : .1),
        // Breite wächst mit, wenn sich die Beschriftung ändert („Favorit“ → „In Favoriten“)
        child: AnimatedSize(
          duration: fxMs(260),
          curve: Motion.enter,
          alignment: Alignment.centerLeft,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[
              FxMorph(id: icon, turn: true, alignment: Alignment.center, child: Icon(icon, size: 18, color: on ? (primary ? store.onAccent : bg) : fg)),
              const SizedBox(width: 7),
            ],
            Flexible(
              child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: on ? (primary ? store.onAccent : bg) : fg,
                    fontWeight: FontWeight.w600,
                    fontSize: primary ? 15 : 13.5))),
          ]),
        ),
      ),
    );
  }
}

void toast(BuildContext c, String msg) {
  // Handy: Abstand zum Rand statt fester Breite (420 ist breiter als der Bildschirm)
  final narrow = MediaQuery.sizeOf(c).width < 460;
  ScaffoldMessenger.of(c)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(msg),
      behavior: SnackBarBehavior.floating,
      width: narrow ? null : 420,
      margin: narrow ? const EdgeInsets.fromLTRB(12, 0, 12, 12) : null,
    ));
}

/// Auswahlliste als Dialog, D-Pad-tauglich. Gibt gewählten Wert zurück.
/// Alle Einträge werden gebaut (nicht erst beim Scrollen): sonst existiert der gewählte Eintrag weit unten
/// noch nicht, bekommt keinen Fokus und die Fernbedienung bleibt hängen (lange Länder-/Sprachlisten).
Future<T?> pick<T>(BuildContext c, String title, Map<T, String> options, {T? current, Widget Function(T)? leading}) {
  final entries = options.entries.toList();
  final focusIndex = current == null ? 0 : entries.indexWhere((e) => e.key == current).clamp(0, entries.length);
  return fxDialog<T>(
    context: c,
    builder: (c) {
      Widget row(int i) {
        final e = entries[i];
        return Tap(
          fill: true,
          scale: 1,
          autofocus: i == focusIndex,
          onTap: () => Navigator.pop(c, e.key),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
            child: Row(children: [
              if (leading != null) ...[leading(e.key), const SizedBox(width: 14)],
              Expanded(child: Text(e.value, style: const TextStyle(fontSize: 15))),
              if (e.key == current) Icon(Icons.check, size: 20, color: Theme.of(c).colorScheme.primary),
            ]),
          ),
        );
      }

      const pad = EdgeInsets.fromLTRB(10, 0, 10, 14);
      // Sehr lange Listen (Hunderte Kategorien): doch erst beim Scrollen bauen, dafür zum Eintrag springen
      final list = entries.length <= 400
          ? SingleChildScrollView(
              padding: pad,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (var i = 0; i < entries.length; i++) row(i),
              ]),
            )
          : ScrollFrom(offset: focusIndex * 48.0 - 200, builder: (scroll) => ListView.builder(
              padding: pad,
              itemExtent: 48,
              controller: scroll,
              itemCount: entries.length,
              itemBuilder: (_, i) => row(i),
            ));
      return Dialog(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 420, maxHeight: math.min(560, MediaQuery.sizeOf(c).height * .86)),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            Flexible(child: list),
          ]),
        ),
      );
    },
  );
}

/// Textfelder geben Pfeil hoch/runter an die Fokus-Navigation weiter (sonst bleibt die Fernbedienung im Feld hängen).
Widget dpadField(Widget field) => Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(TraversalDirection.down),
        SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(TraversalDirection.up),
      },
      child: field,
    );

/// Textfeld für alle Geräte. Auf TV ein fokussierbares Feld, das mit OK einen Eingabedialog öffnet:
/// eine dauerhaft offene Tastatur-Verbindung würde sonst die Pfeiltasten der Fernbedienung schlucken.
class InputBox extends StatelessWidget {
  final TextEditingController controller;
  final InputDecoration decoration;
  final bool secret, autofocus;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged, onSubmitted;
  final FocusNode? focusNode;
  final TextStyle? style;

  const InputBox({
    super.key,
    required this.controller,
    this.decoration = const InputDecoration(),
    this.secret = false,
    this.autofocus = false,
    this.keyboardType,
    this.onChanged,
    this.onSubmitted,
    this.focusNode,
    this.style,
  });

  Future<void> _edit(BuildContext context) async {
    final c = TextEditingController(text: controller.text);
    final v = await fxDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(decoration.labelText ?? decoration.hintText ?? ''),
        content: SizedBox(
          width: 520,
          child: dpadField(TextField(
            controller: c,
            autofocus: true,
            obscureText: secret,
            keyboardType: keyboardType,
            autocorrect: false,
            onSubmitted: (v) => Navigator.pop(d, v),
          )),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(tr('Abbrechen'))),
          FilledButton(onPressed: () => Navigator.pop(d, c.text), child: Text(tr('OK'))),
        ],
      ),
    );
    c.dispose();
    if (v == null) return;
    controller.text = v;
    onChanged?.call(v);
    onSubmitted?.call(v);
  }

  @override
  Widget build(BuildContext context) {
    if (formFactor(context) != Ff.tv) {
      return dpadField(TextField(
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        obscureText: secret,
        keyboardType: keyboardType,
        autocorrect: false,
        style: style,
        textInputAction: onSubmitted != null ? TextInputAction.search : TextInputAction.next,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        decoration: decoration,
      ));
    }
    return Tap(
      focusNode: focusNode,
      autofocus: autofocus,
      scale: 1.01,
      radius: 10,
      onTap: () => _edit(context),
      child: ListenableBuilder(
        listenable: controller,
        builder: (_, _) => InputDecorator(
          // Unterstrich statt Rahmen: die schwebende Beschriftung bleibt im Feld, statt auf dem
          // (vom Fokus-Rahmen abgeschnittenen) Rand zu sitzen
          decoration: decoration.copyWith(
            suffixIcon: const Icon(Icons.keyboard_rounded),
            border: const UnderlineInputBorder(borderSide: BorderSide.none),
            enabledBorder: const UnderlineInputBorder(borderSide: BorderSide.none),
            focusedBorder: const UnderlineInputBorder(borderSide: BorderSide.none),
          ),
          textAlignVertical: decoration.labelText == null ? TextAlignVertical.center : null,
          isEmpty: controller.text.isEmpty,
          child: Text(secret ? '•' * controller.text.length : controller.text, style: style),
        ),
      ),
    );
  }
}

String hexColor(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// Wunschfarbe: Farbton, Sättigung, Helligkeit (Schieberegler, mit Pfeiltasten bedienbar) oder Hex-Code.
class ColorPickerDialog extends StatefulWidget {
  final Color initial;
  const ColorPickerDialog({super.key, required this.initial});

  @override
  State<ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<ColorPickerDialog> {
  late HSVColor _hsv = HSVColor.fromColor(widget.initial);
  late final _hex = TextEditingController(text: hexColor(widget.initial));

  void _set(HSVColor h) => setState(() {
        _hsv = h;
        _hex.text = hexColor(h.toColor());
      });

  Widget _slider(String label, double value, double max, ValueChanged<double> onChanged, List<Color> track) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(color: textDim, fontSize: 13)),
          const SizedBox(height: 6),
          Container(
            height: 10,
            margin: const EdgeInsets.symmetric(horizontal: 24),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(5), gradient: LinearGradient(colors: track)),
          ),
          Slider(value: value, max: max, onChanged: onChanged, activeColor: Colors.white, inactiveColor: Colors.transparent),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final c = _hsv.toColor();
    return AlertDialog(
      title: Text(tr('Eigene Farbe')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Container(width: 56, height: 56, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(14))),
              const SizedBox(width: 16),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(100)),
                child: Text(tr('Vorschau'),
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: ThemeData.estimateBrightnessForColor(c) == Brightness.dark ? Colors.white : Colors.black)),
              ),
            ]),
            _slider(tr('Farbton'), _hsv.hue, 360, (v) => _set(_hsv.withHue(v)),
                [for (var h = 0; h <= 360; h += 60) HSVColor.fromAHSV(1, h.toDouble(), 1, 1).toColor()]),
            _slider(tr('Sättigung'), _hsv.saturation, 1, (v) => _set(_hsv.withSaturation(v)),
                [_hsv.withSaturation(0).toColor(), _hsv.withSaturation(1).toColor()]),
            // Mindesthelligkeit, damit Texte und Fokus sichtbar bleiben
            _slider(tr('Helligkeit'), _hsv.value, 1, (v) => _set(_hsv.withValue(v.clamp(.35, 1))),
                [_hsv.withValue(.35).toColor(), _hsv.withValue(1).toColor()]),
            const SizedBox(height: 8),
            InputBox(
              controller: _hex,
              decoration: const InputDecoration(labelText: 'Hex (#3E8BFF)'),
              onChanged: (v) {
                final n = int.tryParse(v.replaceAll('#', '').trim(), radix: 16);
                if (n != null && v.replaceAll('#', '').trim().length == 6) {
                  setState(() => _hsv = HSVColor.fromColor(Color(0xFF000000 | n)));
                }
              },
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Abbrechen'))),
        FilledButton(onPressed: () => Navigator.pop(context, c), child: Text(tr('Übernehmen'))),
      ],
    );
  }
}
