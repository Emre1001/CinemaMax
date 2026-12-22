import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../downloads.dart';
import '../epg.dart';
import '../i18n.dart';
import '../models.dart';
import '../repo.dart';
import '../store.dart';
import 'browse.dart';
import 'common.dart';
import 'downloads_view.dart';
import 'motion.dart';
import 'player.dart';

/// Breite eines Posters in den Reihen, je nach Gerät.
double posterWidth(BuildContext c) =>
    switch (formFactor(c)) { Ff.phone => 128.0, Ff.tv => 146.0, _ => 168.0 } * store.tileScale;

/// Platz für Titel (zwei Zeilen) und Jahr/Bewertung unter einem Poster, wächst mit der Schriftgröße.
double posterText(BuildContext c) {
  final s = MediaQuery.textScalerOf(c);
  return 10 + s.scale(13.5) * 1.25 * 2 + s.scale(12) * 1.5;
}

/// Poster- oder Senderreihe. Die ersten Kacheln tauchen nacheinander auf, beim Scrollen ist nichts verzögert.
class MediaRow extends StatefulWidget {
  final int count;
  final Kind kind;
  final IndexedWidgetBuilder builder;
  final double? tileWidth, tileHeight;
  const MediaRow({super.key, required this.count, required this.kind, required this.builder, this.tileWidth, this.tileHeight});

  @override
  State<MediaRow> createState() => _MediaRowState();
}

class _MediaRowState extends State<MediaRow> {
  final _born = Born();

  @override
  Widget build(BuildContext context) {
    final live = widget.kind == Kind.live;
    final w = widget.tileWidth ?? (live ? 200.0 : posterWidth(context));
    final h = widget.tileHeight ?? (live ? 150 + MediaQuery.textScalerOf(context).scale(20) : w * 1.5 + posterText(context));
    // Rand für die vergrößerte Kachel im Fokus
    return SizedBox(
      height: h + 14,
      child: FxGroup(
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: const EdgeInsets.only(right: 24, top: 7, bottom: 7),
          itemCount: widget.count,
          separatorBuilder: (_, _) => const SizedBox(width: 16),
          itemBuilder: (c, i) =>
              Rise(i, still: _born.still(i), distance: 22, child: SizedBox(width: w, child: widget.builder(c, i))),
        ),
      ),
    );
  }
}

// ---------------- Start: Bühne, Weiterschauen, Reihen ----------------

class MineView extends StatelessWidget {
  final Source source;
  final Library lib;

  /// Kopfzeile (Suche, Uhr): liegt auf breiten Geräten über der Bühne und scrollt mit ihr weg.
  final Widget? header;
  const MineView({super.key, required this.source, required this.lib, this.header});

  static final _topCache = Expando<Map<String, List<MediaItem>>>();

  /// Titel für die Bühne.
  static List<MediaItem> featured(Source s, Library lib) => MineView(source: s, lib: lib)._featured();

  /// Neueste (falls Datum bekannt) bzw. am besten bewertete Einträge, ohne Erwachsenen-Kategorien.
  /// Zwischengespeichert je Bibliothek: sonst wird bei jeder Store-Änderung (auch alle 15 s beim
  /// Speichern des Fortschritts) die ganze Film-Liste neu sortiert.
  List<MediaItem> _top(Kind k, {bool rating = false}) =>
      (_topCache[lib] ??= {})['${k.index}|$rating|${store.hideAdult}'] ??= _computeTop(k, rating: rating);

  List<MediaItem> _computeTop(Kind k, {bool rating = false}) {
    // Nur mitnehmen, was in Frage kommt, statt 100 000 Einträge zu sortieren
    final all = lib.of(k).where((m) => !store.hideAdult || !isAdult(m.group));
    if (k == Kind.live) return all.take(30).toList();
    if (!rating) return all.any((m) => m.added > 0) ? _best(all, (m) => m.added) : all.take(30).toList();
    return _best(all.where((m) => (double.tryParse(m.rating ?? '') ?? 0) > 0), (m) => double.parse(m.rating!));
  }

  static List<MediaItem> _best(Iterable<MediaItem> items, num Function(MediaItem) value, [int n = 30]) {
    final top = <(num, MediaItem)>[];
    for (final m in items) {
      final v = value(m);
      if (top.length == n && v <= top.last.$1) continue;
      // Hinter gleich hohe Werte: Reihenfolge des Anbieters bleibt
      var i = top.length;
      while (i > 0 && top[i - 1].$1 < v) {
        i--;
      }
      top.insert(i, (v, m));
      if (top.length > n) top.removeLast();
    }
    return [for (final t in top) t.$2];
  }

  List<MediaItem> _featured() {
    // Abwechselnd neue Filme und Serien, nur mit Bild
    final movies = _top(Kind.movie).where((m) => m.logo != null).take(4).toList();
    final series = _top(Kind.series).where((m) => m.logo != null).take(4).toList();
    final mixed = [
      for (var i = 0; i < 4; i++) ...[if (i < movies.length) movies[i], if (i < series.length) series[i]],
    ].take(6).toList();
    if (mixed.isNotEmpty) return mixed;
    final live = store.recentLive(source);
    return [...live, if (live.isEmpty) ..._top(Kind.live), ..._top(Kind.movie), ..._top(Kind.series)].take(5).toList();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final wide = isWide(context);
          final recent = store.recent(source).take(30).toList();
          final recentLive = store.recentLive(source);
          Widget tile(MediaItem m, [List<MediaItem>? siblings]) =>
              MediaTile(source: source, item: m, onTap: () => openItem(context, source, m, siblings: siblings));
          MediaRow items(Kind k, List<MediaItem> l) =>
              MediaRow(count: l.length, kind: k, builder: (_, i) => tile(l[i], k == Kind.live ? l : null));

          final rows = <(String, Widget, Widget?)>[
            if (recent.isNotEmpty)
              (
                tr('Weiterschauen'),
                MediaRow(
                  count: recent.length,
                  kind: Kind.movie,
                  tileWidth: wide ? 330 : 280,
                  tileHeight: 128,
                  builder: (_, i) => _ContinueCard(source: source, url: recent[i].key, entry: recent[i].value),
                ),
                Pill(tr('Verlauf löschen'), icon: Icons.delete_outline_rounded, onTap: () async {
                  final ok = await pick(context, tr('Verlauf löschen'), {false: tr('Abbrechen'), true: tr('Löschen')});
                  if (ok == true) store.clearHistory();
                }),
              ),
            for (final (title, k, l) in [
              (tr('Zuletzt gesehene Sender'), Kind.live, recentLive),
              (tr('Neu: Filme'), Kind.movie, _top(Kind.movie)),
              (tr('Neu: Serien'), Kind.series, _top(Kind.series)),
              (tr('Top bewertet'), Kind.movie, _top(Kind.movie, rating: true)),
              if (recentLive.isEmpty) (tr('Live TV'), Kind.live, _top(Kind.live)),
              for (final k in Kind.values)
                (
                  tr('Favoriten · {0}', [{Kind.live: tr('Live'), Kind.movie: tr('Filme'), Kind.series: tr('Serien')}[k]]),
                  k,
                  store.favsOf(source, k),
                ),
            ])
              if (l.isNotEmpty) (title, items(k, l), null),
          ];

          final featured = _featured();
          final dl = Padding(
            padding: const EdgeInsets.only(top: 16, right: 20),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Pill(tr('Downloads · {0}', [downloads.items.length]),
                  icon: Icons.download_rounded,
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DownloadsScreen()))),
            ),
          );
          return FxGroup(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 40),
              children: [
                if (featured.isNotEmpty)
                  FeatureHero(source: source, items: featured, header: header)
                else ...[
                  ?header,
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 120, 24, 60),
                    child: Text(tr('Hier erscheinen Favoriten und zuletzt Gesehenes.\nOK lange drücken fügt Favoriten hinzu.'),
                        textAlign: TextAlign.center, style: TextStyle(color: textDim, fontSize: 15)),
                  ),
                ],
                for (final (i, (title, row, action)) in rows.indexed)
                  Padding(
                    key: ValueKey(title),
                    padding: EdgeInsets.only(left: wide ? 32 : 18),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Rise(math.min(i, 2),
                          distance: 18,
                          child: SectionTitle(title,
                              trailing: action == null
                                  ? null
                                  : Padding(padding: const EdgeInsets.only(right: 20), child: action))),
                      row,
                    ]),
                  ),
                if (!wide) Padding(padding: const EdgeInsets.only(left: 18), child: dl),
              ],
            ),
          );
        },
      );
}

/// „Weiterschauen“: breites Kärtchen mit Bild, Restzeit und Fortschritt.
class _ContinueCard extends StatelessWidget {
  final Source source;
  final String url;
  final Map<String, dynamic> entry;
  const _ContinueCard({required this.source, required this.url, required this.entry});

  @override
  Widget build(BuildContext context) {
    final item = MediaItem.fromJson(entry['item']);
    final title = '${entry['title']}';
    final left = Duration(milliseconds: math.max(0, (entry['dur'] as int) - (entry['pos'] as int)));
    final series = item.kind == Kind.series;
    return Tap(
      radius: 14,
      scale: 1.04,
      onTap: () => resumeFromHistory(context, source, url, title, item),
      onLongPress: () => toggleFav(context, source, item),
      child: ColoredBox(
        color: surface,
        child: Stack(fit: StackFit.expand, children: [
          Opacity(opacity: .32, child: SoftBackdrop(item.logo)),
          Row(children: [
            AspectRatio(aspectRatio: 2 / 3, child: Artwork(item.logo, item.name, width: 240)),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(series && title != item.name ? '${item.name}\n$title' : title,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, height: 1.25)),
                    ),
                  ),
                  if (left.inMinutes > 0)
                    Text(tr('Noch {0} min', [left.inMinutes]),
                        maxLines: 1, style: TextStyle(color: ink(.7), fontSize: 12.5)),
                  const SizedBox(height: 7),
                  _GrowBar(store.progressOf(url)),
                ]),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}

/// Fortschrittsbalken, der sich beim Erscheinen und bei Änderungen füllt.
class _GrowBar extends StatelessWidget {
  final double value;
  const _GrowBar(this.value);

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: value),
          duration: fxMs(900),
          curve: Motion.enter,
          builder: (_, v, _) =>
              LinearProgressIndicator(value: v, minHeight: 4, color: store.accent, backgroundColor: ink(.16)),
        ),
      );
}

// ---------------- Bühne ----------------

/// Große Bühne oben auf der Startseite: neue Titel im Wechsel, mit Szenenbild (vom Anbieter) oder dem Poster
/// vor seinem eigenen Farbverlauf. Steht der Fokus oder die Maus darauf, wechselt nichts von allein: OK soll
/// nie einen anderen Titel treffen als den gelesenen.
class FeatureHero extends StatefulWidget {
  final Source source;
  final List<MediaItem> items;
  final Widget? header;
  const FeatureHero({super.key, required this.source, required this.items, this.header});

  @override
  State<FeatureHero> createState() => _FeatureHeroState();
}

class _FeatureHeroState extends State<FeatureHero> with SingleTickerProviderStateMixin {
  static const _stay = Duration(seconds: 9);
  int _i = 0;
  bool _focus = false, _hover = false, _back = false;
  final _info = <String, Map<String, dynamic>>{};
  Timer? _timer, _fetch;
  // Langsames Heranfahren an das Bild
  late final _zoom = AnimationController(vsync: this, duration: _stay + const Duration(seconds: 2));

  MediaItem get _m => widget.items[_i];

  @override
  void initState() {
    super.initState();
    _shown();
  }

  @override
  void didUpdateWidget(FeatureHero old) {
    super.didUpdateWidget(old);
    if (_i >= widget.items.length) _i = 0;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _fetch?.cancel();
    _zoom.dispose();
    super.dispose();
  }

  void _shown() {
    _timer?.cancel();
    if (widget.items.length > 1 && !store.reduceMotion) _timer = Timer(_stay, _auto);
    if (fxRich) _zoom.forward(from: 0);
    // Szenenbild und Handlung erst holen, wenn der Titel stehen bleibt (eine Anfrage, danach im Speicher)
    _fetch?.cancel();
    final m = _m;
    if (widget.source.type != SourceType.xtream || m.kind == Kind.live || _info.containsKey(m.id)) return;
    _fetch = Timer(const Duration(milliseconds: 500), () async {
      try {
        final i = await Repo.xtreamInfo(widget.source, m);
        if (mounted) setState(() => _info[m.id] = i);
      } catch (_) {/* dann eben nur das Poster */}
    });
  }

  void _auto() {
    if (!mounted) return;
    // Verdeckt, angewählt oder weggescrollt: später wieder versuchen
    final away = (Scrollable.maybeOf(context)?.position.pixels ?? 0) > 200;
    if (_focus || _hover || away || !(ModalRoute.of(context)?.isCurrent ?? true)) {
      _timer = Timer(_stay, _auto);
      return;
    }
    _go(1);
  }

  void _go(int d) {
    setState(() {
      _back = d < 0;
      _i = (_i + d) % widget.items.length;
    });
    _shown();
  }

  void _play() {
    if (_m.kind == Kind.movie) {
      PlayerScreen.open(context, widget.source, [PlayItem(_m.url!, _m.name, _m)], 0);
    } else {
      openItem(context, widget.source, _m, siblings: _m.kind == Kind.live ? widget.items : null);
    }
  }

  void _onFocus(bool v) {
    _focus = v;
    // Knöpfe erreicht: die ganze Bühne zeigen, nicht nur ihre untere Hälfte
    if (!v) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Scrollable.maybeOf(context)?.position.animateTo(0, duration: fxMs(320).atLeast, curve: Motion.enter);
    });
  }

  String? _s(String k) {
    final v = '${_info[_m.id]?[k] ?? ''}'.trim();
    return v.isEmpty ? null : v;
  }

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    final size = MediaQuery.sizeOf(context);
    final m = _m;
    final live = m.kind == Kind.live;
    final height = wide ? (size.height * .66).clamp(350.0, 640.0) : math.min(size.width * 1.12, size.height * .62);
    final drops = _info[m.id]?['backdrop_path'];
    final backdrop = drops is List && drops.isNotEmpty && '${drops[0]}'.startsWith('http') ? '${drops[0]}' : null;
    final now = live ? epg.now(widget.source, m.epgId) : null;
    final meta = [
      switch (m.kind) { Kind.live => tr('Live'), Kind.movie => tr('Film'), Kind.series => tr('Serie') },
      if ((_s('releasedate') ?? _s('releaseDate') ?? m.year)?.split('-').first case final String y when y.length == 4) y,
      if (live) ?now?.title else ?_s('genre'),
      if (double.tryParse(m.rating ?? '') case final double r when r > 0) '★ ${r.toStringAsFixed(1)}',
    ].join('   ·   ');
    final plot = live ? now?.desc : (_s('plot') ?? _s('description'));

    // Ebene je Titel: überblendet als Ganzes
    final picture = Stack(fit: StackFit.expand, children: [
      if (backdrop != null)
        AnimatedBuilder(
          animation: _zoom,
          child: Artwork(backdrop, m.name, width: math.min(size.width, 1280)),
          builder: (_, child) =>
              Transform.scale(scale: 1 + .06 * _zoom.value, alignment: const Alignment(.4, -.2), child: child),
        )
      else ...[
        Opacity(opacity: isLight ? .5 : .6, child: SoftBackdrop(m.logo)),
        if (wide || live)
          Align(
            alignment: Alignment(wide ? .86 : 0, wide ? .1 : -.45),
            child: FractionallySizedBox(
              heightFactor: live ? .38 : .74,
              child: AspectRatio(
                aspectRatio: live ? 16 / 9 : 2 / 3,
                child: live
                    ? Artwork(m.logo, m.name, fit: BoxFit.contain, width: 320)
                    : DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .4), blurRadius: 40, offset: const Offset(0, 18))],
                        ),
                        child: ClipRRect(borderRadius: BorderRadius.circular(16), child: Artwork(m.logo, m.name, width: 320)),
                      ),
              ),
            ),
          )
        else
          Artwork(m.logo, m.name, width: size.width),
      ],
    ]);

    final text = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(m.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: wide ? 46 : 30, fontWeight: FontWeight.w800, letterSpacing: wide ? -1.6 : -.9, height: 1.06)),
      const SizedBox(height: 10),
      Text(meta,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: ink(.82), fontSize: 14.5, fontWeight: FontWeight.w600)),
      if (plot != null && wide) ...[
        const SizedBox(height: 10),
        Text(plot, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: ink(.78), fontSize: 15, height: 1.45)),
      ],
    ]);

    return MouseRegion(
      onEnter: (_) => _hover = true,
      onExit: (_) => _hover = false,
      child: GestureDetector(
        onHorizontalDragEnd: widget.items.length < 2
            ? null
            : (d) {
                final v = d.primaryVelocity ?? 0;
                if (v.abs() > 200) _go(v < 0 ? 1 : -1);
              },
        child: SizedBox(
          height: height,
          child: Stack(fit: StackFit.expand, children: [
            ClipRect(
              child: AnimatedSwitcher(
                duration: fxMs(900),
                switchInCurve: Curves.easeInOut,
                switchOutCurve: Curves.easeInOut,
                layoutBuilder: (cur, prev) => Stack(fit: StackFit.expand, children: [...prev, ?cur]),
                child: KeyedSubtree(key: ValueKey('${m.id}|${backdrop != null}'), child: picture),
              ),
            ),
            // Läuft unten und links in den Hintergrund aus
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [bg, bg.withValues(alpha: isLight ? .88 : .78), bg.withValues(alpha: isLight ? .15 : 0), bg.withValues(alpha: wide ? (isLight ? .88 : .45) : .1)],
                  stops: wide ? const [0, .3, .72, 1] : const [0, .32, .68, 1],
                ),
              ),
            ),
            if (wide)
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [bg.withValues(alpha: isLight ? .94 : .88), bg.withValues(alpha: isLight ? .74 : .5), bg.withValues(alpha: 0)], stops: const [0, .42, .78]),
                ),
              ),
            if (widget.header != null) Positioned(left: 0, right: 0, top: 0, child: widget.header!),
            Positioned(
              left: wide ? 36 : 20,
              right: wide ? 36 : 20,
              bottom: wide ? 26 : 14,
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: math.min(620, size.width * (backdrop == null && wide ? .5 : .9))),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        AnimatedSwitcher(
                          duration: fxMs(520),
                          reverseDuration: fxMs(160),
                          switchInCurve: Motion.enter,
                          layoutBuilder: (cur, prev) => Stack(alignment: Alignment.bottomLeft, children: [...prev, ?cur]),
                          transitionBuilder: (c, a) => FadeTransition(
                            opacity: a,
                            child: SlideTransition(
                                position: Tween(begin: Offset(_back ? -.08 : .08, 0), end: Offset.zero).animate(a), child: c),
                          ),
                          child: KeyedSubtree(key: ValueKey('t${m.id}'), child: text),
                        ),
                        const SizedBox(height: 20),
                        Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onFocusChange: _onFocus,
                          child: Wrap(spacing: 12, runSpacing: 10, children: [
                            Pill(m.kind == Kind.movie ? tr('Abspielen') : tr('Ansehen'),
                                icon: Icons.play_arrow_rounded,
                                primary: true,
                                autofocus: formFactor(context) == Ff.tv,
                                onTap: _play),
                            if (!live)
                              _Quiet(tr('Details'), Icons.info_outline_rounded, () => openItem(context, widget.source, m)),
                          ]),
                        ),
                        if (!wide && widget.items.length > 1) Transform.translate(offset: const Offset(-3, 0), child: _dots()),
                      ]),
                    ),
                  ),
                ),
                if (wide && widget.items.length > 1) _dots(),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  /// Punkte: der aktive zieht sich in die Länge. Mit der Maus anklickbar.
  Widget _dots() => Padding(
        padding: isWide(context) ? const EdgeInsets.only(left: 12, bottom: 14) : const EdgeInsets.only(top: 10),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (var k = 0; k < widget.items.length; k++)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => k == _i ? null : _go(k - _i),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
                child: AnimatedContainer(
                  duration: fxMs(460),
                  curve: Motion.enter,
                  width: k == _i ? 22 : 7,
                  height: 7,
                  decoration: BoxDecoration(color: ink(k == _i ? .95 : .32), borderRadius: BorderRadius.circular(4)),
                ),
              ),
            ),
        ]),
      );
}

extension on Duration {
  /// animateTo verlangt eine Dauer über null.
  Duration get atLeast => this > Duration.zero ? this : const Duration(milliseconds: 1);
}

/// Zweiter Knopf neben dem Hauptknopf, gleich hoch, ruhig.
class _Quiet extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  const _Quiet(this.label, this.icon, this.onTap);

  @override
  Widget build(BuildContext context) => Tap(
        radius: 100,
        scale: 1.06,
        onTap: onTap,
        child: Container(
          color: ink(.14),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 18),
            const SizedBox(width: 7),
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          ]),
        ),
      );
}

/// Platzhalter in Form der Startseite, während die Liste lädt.
class LoadingHome extends StatelessWidget {
  final String text;
  const LoadingHome(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    final w = posterWidth(context);
    Widget box(double w, double h, [double r = 12]) =>
        Container(width: w, height: h, decoration: BoxDecoration(color: ink(.07), borderRadius: BorderRadius.circular(r)));
    return Stack(fit: StackFit.expand, children: [
      ExcludeSemantics(
        child: FxPulse(
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            child: Padding(
              padding: EdgeInsets.fromLTRB(wide ? 48 : 20, MediaQuery.sizeOf(context).height * .3, 0, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                box(wide ? 380 : 240, wide ? 42 : 30),
                const SizedBox(height: 14),
                box(wide ? 260 : 180, 16, 8),
                const SizedBox(height: 22),
                box(150, 44, 100),
                const SizedBox(height: 56),
                SizedBox(
                  height: w * 1.5,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    physics: const NeverScrollableScrollPhysics(),
                    children: [for (var i = 0; i < 10; i++) Padding(padding: const EdgeInsets.only(right: 16), child: box(w, w * 1.5))],
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
      Align(
        alignment: const Alignment(0, .92),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 12),
          Flexible(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: textDim))),
        ]),
      ),
    ]);
  }
}
