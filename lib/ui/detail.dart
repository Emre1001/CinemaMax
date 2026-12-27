import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../i18n.dart';
import '../errors.dart';
import '../downloads.dart';
import '../external_player.dart';
import '../models.dart';
import '../repo.dart';
import '../store.dart';
import 'browse.dart';
import 'home.dart';
import 'common.dart';
import 'downloads_view.dart';
import 'player.dart';
import 'motion.dart';

/// Detailseite für Filme und Serien (Handlung, Staffeln, Episoden).
class DetailScreen extends StatefulWidget {
  final Source source;
  final MediaItem item;

  /// Kachel, aus der die Seite geöffnet wurde: ihr Poster fliegt an seinen Platz.
  final Object? heroTag;
  const DetailScreen({super.key, required this.source, required this.item, this.heroTag});

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  Map<String, dynamic> _info = {};
  List<Episode>? _eps;
  int _season = 1;
  Object? _error;
  final _scroll = ScrollController();
  List<String> _externals = []; // installierte externe Player

  /// Ähnliches: gleiche Kategorie, einmal bestimmt (Listen haben bis zu 100 000 Einträge).
  late final List<MediaItem> _similar = [
    ...?Repo.loaded(widget.source)
        ?.of(m.kind)
        .where((x) => x.group == m.group && x.id != m.id && x.logo != null && !(store.hideAdult && isAdult(x.group)))
        .take(20),
  ];

  MediaItem get m => widget.item;
  bool get _xtream => widget.source.type == SourceType.xtream;

  // Zurück aus dem Player: „Fortsetzen“, „Weiter: S1 E2“ und Fortschrittsbalken zeigen den neuen Stand
  void _onStore() => setState(() {});

  @override
  void dispose() {
    store.removeListener(_onStore);
    _scroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    store.addListener(_onStore);
    ExternalPlayer.available().then((v) {
      if (mounted) setState(() => _externals = v);
    });
    if (_xtream) {
      Repo.xtreamInfo(widget.source, m).then((i) {
        if (mounted) setState(() => _info = i);
      }).catchError((_) {});
    }
    if (m.kind == Kind.series) {
      Repo.episodes(widget.source, m).then(_setEps).catchError((e) {
        if (mounted) setState(() => _error = e);
      });
    }
  }

  void _setEps(List<Episode> eps) {
    if (!mounted) return;
    setState(() {
      _eps = eps;
      // Mit der Staffel der zuletzt gesehenen Folge starten
      final last = _lastEpisode;
      _season = last?.season ?? (eps.isEmpty ? 1 : eps.first.season);
    });
  }

  Episode? get _lastEpisode {
    final eps = _eps;
    if (eps == null) return null;
    Episode? best;
    var ts = 0;
    for (final e in eps) {
      final h = store.history[e.url];
      if (h != null && (h['ts'] as int) > ts) {
        ts = h['ts'];
        best = e;
      }
    }
    return best;
  }

  void _playEpisode(Episode e) {
    final eps = _eps!;
    PlayerScreen.open(
      context,
      widget.source,
      episodeList(m, eps),
      eps.indexOf(e),
    );
  }

  /// Film oder Folge in Kodi, VLC, MX Player … öffnen (bei mehreren mit Auswahl).
  Future<void> _external(PlayItem item) async {
    var id = _externals.length == 1 ? _externals.first : null;
    id ??= await pick<String>(context, tr('Externer Player'), {for (final x in _externals) x: ExternalPlayer.names[x]!});
    if (id == null || !mounted) return;
    await playExternal(context, widget.source, item, id);
  }

  String? _s(String k) {
    final v = _info[k];
    if (v == null || '$v'.trim().isEmpty) return null;
    return '$v';
  }

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    final backdrop = (_info['backdrop_path'] is List && (_info['backdrop_path'] as List).isNotEmpty)
        ? '${_info['backdrop_path'][0]}'
        : null;
    final plot = _s('plot') ?? _s('description');
    final meta = [
      (_s('releasedate') ?? _s('releaseDate') ?? m.year)?.split('-').first,
      _s('genre'),
      _s('duration'),
      if (m.rating != null && double.tryParse(m.rating!) != null && m.rating != '0')
        '★ ${double.parse(m.rating!).toStringAsFixed(1)}',
    ].whereType<String>().where((x) => x.isNotEmpty).join('   ·   ');
    final cast = _s('cast') ?? _s('actors');
    final director = _s('director');
    final resume = m.kind == Kind.movie ? store.resumeAt(m.url!) : null;
    final last = _lastEpisode;

    final buttons = Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
      if (m.kind == Kind.movie) ...[
        Pill(resume != null ? tr('Fortsetzen {0}', [_fmt(resume)]) : tr('Abspielen'),
            icon: Icons.play_arrow_rounded,
            primary: true,
            autofocus: true,
            onTap: () => PlayerScreen.open(context, widget.source, [PlayItem(m.url!, m.name, m)], 0)),
        if (resume != null)
          Pill(tr('Von vorne'),
              icon: Icons.replay_rounded,
              onTap: () => PlayerScreen.open(context, widget.source, [PlayItem(m.url!, m.name, m)], 0, fromStart: true)),
        DownloadButton(source: widget.source, item: m, url: m.url!, title: m.name),
        if (_externals.isNotEmpty)
          Pill(tr('Externer Player'), icon: Icons.open_in_new_rounded, onTap: () => _external(PlayItem(m.url!, m.name, m))),
      ],
      if (m.kind == Kind.series && _eps != null && _eps!.isNotEmpty)
        Pill(last != null ? tr('Weiter: S{0} E{1}', [last.season, last.number]) : tr('Erste Folge abspielen'),
            icon: Icons.play_arrow_rounded,
            primary: true,
            autofocus: true,
            onTap: () => _playEpisode(last ?? _eps!.first)),
      if (m.kind == Kind.series && _eps != null && _eps!.isNotEmpty && _externals.isNotEmpty)
        Pill(tr('Externer Player'),
            icon: Icons.open_in_new_rounded,
            onTap: () => _external(episodeList(m, [last ?? _eps!.first]).first)),
      ListenableBuilder(
        listenable: store,
        builder: (_, _) => Pill(store.isFav(widget.source, m) ? tr('In Favoriten') : tr('Favorit'),
            icon: store.isFav(widget.source, m) ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
            autofocus: m.kind == Kind.series && _eps == null,
            onTap: () => toggleFav(context, widget.source, m)),
      ),
    ]);

    final header = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Rise(0,
          child: Text(m.name,
              style: TextStyle(fontSize: wide ? 46 : 30, fontWeight: FontWeight.w800, letterSpacing: wide ? -1.6 : -.9, height: 1.06))),
      if (meta.isNotEmpty) ...[
        const SizedBox(height: 12),
        Rise(1, child: Text(meta, style: TextStyle(color: ink(.8), fontSize: 14.5, fontWeight: FontWeight.w600))),
      ],
      if (plot != null) ...[
        const SizedBox(height: 16),
        Rise(2,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Text(plot, maxLines: 5, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15.5, height: 1.5, color: ink(.9))),
            )),
      ],
      if (director != null || cast != null) ...[
        const SizedBox(height: 12),
        Rise(3, child: Text([if (director != null) tr('Regie: {0}', [director]), if (cast != null) tr('Mit: {0}', [cast])].join('\n'),
            maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(color: textDim, fontSize: 13, height: 1.5))),
      ],
      if (resume != null) ...[
        const SizedBox(height: 20),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: _Progress(store.progressOf(m.url)),
        ),
      ],
      const SizedBox(height: 24),
      Rise(2, child: buttons),
    ]);

    final seasons = {for (final e in _eps ?? const <Episode>[]) e.season}.toList()..sort();
    final eps = (_eps ?? const <Episode>[]).where((e) => e.season == _season).toList();

    final size = MediaQuery.sizeOf(context);
    final posterW = wide ? (size.height < 600 ? 210.0 : 270.0) : 178.0;
    // Gleiche Bildgröße im Speicher wie in der Kachel: das Poster ist beim Flug sofort da
    Widget poster = Artwork(m.logo, m.name, width: 240);
    if (widget.heroTag case final tag?) poster = Hero(tag: tag, child: poster);
    poster = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: isLight ? .22 : .5), blurRadius: 40, offset: const Offset(0, 18))],
      ),
      child: ClipRRect(borderRadius: BorderRadius.circular(16), child: AspectRatio(aspectRatio: 2 / 3, child: poster)),
    );

    final picture = SizedBox(
      height: size.height * (wide ? .88 : .62),
      width: double.infinity,
      child: Stack(fit: StackFit.expand, children: [
        AnimatedSwitcher(
          duration: fxMs(900),
          layoutBuilder: (cur, prev) => Stack(fit: StackFit.expand, children: [...prev, ?cur]),
          child: backdrop == null
              ? Opacity(key: const ValueKey('weich'), opacity: isLight ? .45 : .55, child: SoftBackdrop(m.logo))
              : Artwork(backdrop, m.name, key: ValueKey(backdrop), width: math.min(size.width, 1280)),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [bg.withValues(alpha: .3), bg.withValues(alpha: .62), bg],
              stops: const [0, .5, 1],
            ),
          ),
        ),
        if (wide)
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [bg.withValues(alpha: .75), bg.withValues(alpha: 0)], stops: const [.2, .85]),
            ),
          ),
      ]),
    );

    return Scaffold(
      body: Stack(children: [
        // Bild bleibt beim Scrollen zurück (halbes Tempo) und verblasst
        AnimatedBuilder(
          animation: _scroll,
          child: picture,
          builder: (_, child) {
            final y = _scroll.hasClients ? math.max(0.0, _scroll.offset) : 0.0;
            return Transform.translate(
              offset: Offset(0, -y * (store.reduceMotion ? 1 : .5)),
              child: Opacity(opacity: (1 - y / (size.height * .8)).clamp(0, 1), child: child),
            );
          },
        ),
        SafeArea(
          child: FxGroup(
           child: ListView(
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(wide ? 64 : 20, wide ? math.max(36, size.height * .12) : 8, wide ? 64 : 20, 48),
            children: [
              if (!wide) Align(alignment: Alignment.centerLeft, child: BackButton(onPressed: () => Navigator.pop(context))),
              wide
                  ? Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                      SizedBox(width: posterW, child: poster),
                      const SizedBox(width: 48),
                      Expanded(child: header),
                    ])
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Center(child: SizedBox(width: posterW, child: poster)),
                      const SizedBox(height: 26),
                      header,
                    ]),
              if (m.kind == Kind.series) ...[
                const SizedBox(height: 30),
                if (_error != null)
                  Text(tr('Episoden konnten nicht geladen werden: {0}', [explain(_error!)]), style: TextStyle(color: textDim))
                else if (_eps == null)
                  const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
                else ...[
                  SizedBox(
                    height: 44,
                    child: FxGroup(
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        clipBehavior: Clip.none,
                        itemCount: seasons.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, i) => Pill(tr('Staffel {0}', [seasons[i]]),
                            selected: seasons[i] == _season, onTap: () => setState(() => _season = seasons[i])),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Pill(tr('Staffel {0} herunterladen', [_season]), icon: Icons.download_rounded, onTap: () async {
                      // Einmal fragen, gilt für alle Folgen der Staffel
                      final q = eps.isEmpty ? 0 : await chooseDownloadQuality(context, widget.source, eps.first.url);
                      if (q == null || !context.mounted) return;
                      for (final e in eps) {
                        try {
                          downloads.add(widget.source, m, e.url, '${m.name} S${e.season}E${e.number}', maxHeight: q);
                        } catch (_) {/* z. B. HLS: überspringen */}
                      }
                      toast(context, tr('{0} Folgen in der Warteschlange', [eps.length]));
                    }),
                  ),
                  const SizedBox(height: 12),
                  // Staffelwechsel: Folgen kommen aus der Richtung der gewählten Staffel
                  FxSwitch(
                    id: _season,
                    order: _season,
                    child: Column(children: [
                      for (final (i, e) in eps.indexed)
                        Rise(
                          i,
                          still: i > 8,
                          distance: 16,
                          child: _EpisodeRow(
                            e: e,
                            fallback: m.logo,
                            onTap: () => _playEpisode(e),
                            onLongPress: _externals.isEmpty ? null : () => _external(episodeList(m, [e]).first),
                            trailing: DownloadButton(
                                source: widget.source, item: m, url: e.url, title: '${m.name} S${e.season}E${e.number}', compact: true),
                          ),
                        ),
                    ]),
                  ),
                ],
              ],
              if (_similar.isNotEmpty) ...[
                const SizedBox(height: 26),
                SectionTitle(tr('Mehr aus „{0}“', [splitGroup(m.group).name])),
                MediaRow(
                  count: _similar.length,
                  kind: m.kind,
                  builder: (_, i) => MediaTile(
                      source: widget.source, item: _similar[i], onTap: () => openItem(context, widget.source, _similar[i])),
                ),
              ],
            ],
          ),
         ),
        ),
      ]),
    );
  }
}

String _fmt(Duration d) {
  final h = d.inHours, mm = d.inMinutes % 60, ss = d.inSeconds % 60;
  return h > 0 ? '$h:${'$mm'.padLeft(2, '0')}:${'$ss'.padLeft(2, '0')}' : '$mm:${'$ss'.padLeft(2, '0')}';
}

/// Fortschritt, der sich füllt.
class _Progress extends StatelessWidget {
  final double value;
  const _Progress(this.value);

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: value),
          duration: fxMs(900),
          curve: Motion.enter,
          builder: (_, v, _) => LinearProgressIndicator(value: v, minHeight: 4, color: store.accent, backgroundColor: ink(.18)),
        ),
      );
}

class _EpisodeRow extends StatelessWidget {
  final Episode e;
  final String? fallback;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget? trailing;
  const _EpisodeRow({required this.e, required this.fallback, required this.onTap, this.onLongPress, this.trailing});

  @override
  Widget build(BuildContext context) {
    final p = store.progressOf(e.url);
    final wide = isWide(context);
    // Download-Knopf neben der Zeile, nicht darin: so erreicht ihn die Fernbedienung mit Pfeil rechts
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(children: [
        Expanded(
          child: Tap(
            onTap: onTap,
            onLongPress: onLongPress,
            fill: true,
            scale: 1.01,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(children: [
                SizedBox(
                  width: wide ? 200 : 132,
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Stack(fit: StackFit.expand, children: [
                        Artwork(e.image ?? fallback, '${e.number}', width: 200),
                        if (p > 0)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: LinearProgressIndicator(value: p, minHeight: 3, color: store.accent, backgroundColor: Colors.black54),
                          ),
                      ]),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${e.number}. ${e.title}',
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                    if (e.plot != null) ...[
                      const SizedBox(height: 4),
                      Text(e.plot!, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: textDim, fontSize: 13)),
                    ],
                  ]),
                ),
              ]),
            ),
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 6), trailing!],
      ]),
    );
  }
}
