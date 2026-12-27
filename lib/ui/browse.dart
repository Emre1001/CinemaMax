import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../i18n.dart';
import '../errors.dart';
import '../downloads.dart';
import '../epg.dart';
import '../models.dart';
import '../repo.dart';
import '../store.dart';
import 'common.dart';
import 'detail.dart';
import 'home.dart';
import 'guide.dart';
import 'downloads_view.dart';
import 'player.dart';
import 'preview.dart';
import 'settings.dart';
import 'start.dart';
import 'motion.dart';

enum Tab { mine, live, guide, movie, series, search, downloads, settings, more }

const _tabInfo = {
  Tab.live: ('Live TV', Icons.live_tv_rounded),
  Tab.movie: ('Filme', Icons.movie_rounded),
  Tab.series: ('Serien', Icons.video_library_rounded),
  Tab.mine: ('Start', Icons.home_rounded),
  Tab.guide: ('TV-Guide', Icons.view_agenda_rounded),
  Tab.search: ('Suche', Icons.search_rounded),
  Tab.more: ('Mehr', Icons.menu_rounded),
  Tab.downloads: ('Downloads', Icons.download_rounded),
  Tab.settings: ('Einstellungen', Icons.tune_rounded),
};

Kind? _kindOf(Tab t) => switch (t) { Tab.live => Kind.live, Tab.movie => Kind.movie, Tab.series => Kind.series, _ => null };

/// Öffnet Film/Serie im Detail oder spielt Live-Sender direkt (mit Senderliste zum Zappen).
void openItem(BuildContext c, Source s, MediaItem m, {List<MediaItem>? siblings}) {
  if (m.kind != Kind.live) {
    final tag = PosterTag.next;
    Navigator.push(c, MaterialPageRoute(builder: (_) => DetailScreen(source: s, item: m, heroTag: tag)));
    return;
  }
  // Nach ID suchen: Favoriten/Verlauf liefern bei jedem Aufruf neue Objekte
  var list = siblings ?? [m];
  var i = list.indexWhere((x) => x.id == m.id);
  if (i < 0) (list, i) = ([m], 0);
  final items = [for (final x in list) PlayItem(x.url!, x.name, x)];
  // Fernseher: läuft der Sender schon in der Vorschau, spielt deren Player im Vollbild weiter
  LivePreview.take(m).then((h) {
    if (c.mounted) return PlayerScreen.open(c, s, items, i, handoff: h?.engine, from: h?.from);
    h?.engine?.dispose();
  });
}

void toggleFav(BuildContext c, Source s, MediaItem m) {
  store.toggleFav(s, m);
  toast(c, store.isFav(s, m) ? tr('„{0}“ zu Favoriten hinzugefügt', [m.name]) : tr('Aus Favoriten entfernt'));
}

class BrowseScreen extends StatefulWidget {
  final Source source;
  const BrowseScreen({super.key, required this.source});

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  Library? _lib;
  Object? _error;
  Tab _tab = Tab.live;
  // Kein FocusScope: der würde die Pfeil-Navigation zum Inhalt blockieren
  final _navFocus = FocusNode(debugLabel: 'nav', skipTraversal: true, canRequestFocus: false);
  final _navNodes = {for (final t in Tab.values) t: FocusNode(debugLabel: 'nav-${t.name}')};
  bool _navOpen = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _navFocus.dispose();
    for (final n in _navNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  Future<void> _load({bool force = false}) async {
    setState(() {
      _lib = null;
      _error = null;
    });
    try {
      final lib = (await Repo.load(widget.source, force: force)).withEpg(store.get('epgUrl_${widget.source.id}', ''));
      if (!mounted) return;
      // Programmführer im Hintergrund laden
      if (store.get('epg', true)) epg.ensure(widget.source, lib);
      // Unbekannter Wert (alte Sicherung): Start, statt „Server nicht erreichbar“ zu melden
      final start = Tab.values.asNameMap()[store.get('startTab', 'mine')] ?? Tab.mine;
      setState(() {
        _lib = lib;
        _tab = _tabs.contains(start) || (start == Tab.guide && _hasGuide) ? start : (_contentTabs.firstOrNull ?? Tab.search);
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  List<Tab> get _contentTabs => [
        for (final t in [Tab.live, Tab.movie, Tab.series])
          if (_lib!.groups[_kindOf(t)!]!.isNotEmpty) t,
      ];

  bool get _hasGuide => _lib!.epgUrl != null && _lib!.of(Kind.live).isNotEmpty;

  // Handy: höchstens 5 Einträge unten (TV-Guide über den Knopf im Live-Bereich)
  // Suche steckt oben in der Leiste, „Mehr“ enthält alles Weitere wie die PC-Seitenleiste
  List<Tab> get _tabs => [Tab.mine, ..._contentTabs, Tab.more];

  void _openSearch() => setState(() => _tab = Tab.search);

  /// Bereich mit Übergang in Laufrichtung: in der Seitenleiste senkrecht, auf dem Handy seitlich.
  Widget _body({Widget? header}) => FxSwitch(
        id: _tab,
        order: const [Tab.search, Tab.mine, Tab.live, Tab.guide, Tab.movie, Tab.series, Tab.downloads, Tab.settings, Tab.more]
            .indexOf(_tab),
        axis: isWide(context) ? Axis.vertical : Axis.horizontal,
        child: _content(_tab, header),
      );

  Widget _content(Tab t, Widget? header) => switch (t) {
        Tab.mine => MineView(source: widget.source, lib: _lib!, header: header),
        Tab.guide => GuideView(source: widget.source, lib: _lib!),
        Tab.search => SearchView(source: widget.source, lib: _lib!),
        Tab.settings => const SettingsBody(focusOnOpen: true),
        Tab.downloads => const DownloadsView(),
        Tab.more => MoreView(
            source: widget.source,
            hasGuide: _hasGuide,
            onTab: (t) => setState(() => _tab = t),
          ),
        _ => ContentView(
            key: ValueKey(t),
            source: widget.source,
            lib: _lib!,
            kind: _kindOf(t)!,
            onSearch: _openSearch,
            onGuide: t == Tab.live && _hasGuide ? () => setState(() => _tab = Tab.guide) : null),
      };

  List<Widget> _actions({bool phone = false}) => [
        if (_tab != Tab.search)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: phone
                ? Tap(
                    radius: 100,
                    onTap: _openSearch,
                    child: const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.search_rounded)),
                  )
                : Pill(tr('Suchen'), icon: Icons.search_rounded, onTap: _openSearch),
          ),
        if (_tab == Tab.live) _viewToggle(phone),
        if (widget.source.id.startsWith('iptv-'))
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Pill(tr(iptvCountries[store.get('iptvCountry', 'de')] ?? 'Land'), icon: Icons.public, onTap: () async {
              final cc = await pick(context, tr('Land'), {for (final e in iptvCountries.entries) e.key: tr(e.value)}, current: store.get('iptvCountry', 'de'));
              if (cc != null && mounted) {
                store.set('iptvCountry', cc);
                openSource(context, iptvSource(), replace: true);
              }
            }),
          ),
        Tap(
          radius: 100,
          onTap: () => _load(force: true),
          child: const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.refresh_rounded)),
        ),
      ];

  /// Senderliste: zwischen Kacheln und Liste umschalten (dieselbe Einstellung wie unter Darstellung).
  Widget _viewToggle(bool phone) {
    final list = store.get('liveAsList', false);
    final icon = list ? Icons.grid_view_rounded : Icons.view_list_rounded;
    void toggle() {
      store.set('liveAsList', !list);
      setState(() {});
    }

    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: phone
          ? Tap(radius: 100, onTap: toggle, child: Padding(padding: const EdgeInsets.all(10), child: Icon(icon)))
          : Pill(tr(list ? 'Kacheln' : 'Liste'), icon: icon, onTap: toggle),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_lib == null) {
      return Scaffold(
        body: _error == null
            ? SafeArea(child: LoadingHome(tr('Lade {0} …', [widget.source.name])))
            : Center(
          child: Rise(0, child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.cloud_off_rounded, size: 48, color: textDim),
                  const SizedBox(height: 16),
                  Text(tr('Server nicht erreichbar'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(explain(_error!), textAlign: TextAlign.center, style: TextStyle(color: textDim)),
                  ),
                  const SizedBox(height: 22),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Pill(tr('Erneut versuchen'), icon: Icons.refresh, primary: true, autofocus: true, onTap: () => _load(force: true)),
                    const SizedBox(width: 10),
                    Pill(tr('Zurück'), onTap: () => Navigator.pop(context)),
                  ]),
                ])),
        ),
      );
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _openSearch,
        const SingleActivator(LogicalKeyboardKey.browserSearch): _openSearch,
        const SingleActivator(LogicalKeyboardKey.find): _openSearch,
      },
      child: _layout(context),
    );
  }

  Widget _layout(BuildContext context) {
    if (!isWide(context)) {
      final tabs = _tabs;
      return Scaffold(
        appBar: AppBar(
          surfaceTintColor: Colors.transparent,
          titleSpacing: 16,
          title: FxMorph(
              id: _tab,
              child: Text(tr(_tabInfo[_tab]!.$1), style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: -.5))),
          actions: [
            ..._actions(phone: true),
            Tap(
              radius: 100,
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen())),
              child: const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.tune_rounded)),
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(top: false, child: _body()),
        bottomNavigationBar: NavigationBar(
          backgroundColor: surface,
          surfaceTintColor: Colors.transparent,
          indicatorColor: store.accent.withValues(alpha: .22),
          height: 66,
          animationDuration: fxMs(420),
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          selectedIndex: tabs.contains(_tab) ? tabs.indexOf(_tab) : tabs.length - 1,
          onDestinationSelected: (i) => setState(() => _tab = tabs[i]),
          destinations: [
            for (final t in tabs) NavigationDestination(icon: Icon(_tabInfo[t]!.$2), label: tr(_tabInfo[t]!.$1)),
          ],
        ),
      );
    }

    // TV / Desktop / Tablet: Seitenleiste, klappt bei Fokus auf
    final tv = formFactor(context) == Ff.tv;
    final navItems = [
      Tab.search,
      Tab.mine,
      for (final t in _contentTabs) ...[t, if (t == Tab.live && _hasGuide) Tab.guide],
      Tab.downloads,
      Tab.settings,
    ];
    Widget item(Tab t) => _NavItem(
          focusNode: _navNodes[t],
          tab: t,
          selected: t == _tab,
          expanded: _navOpen || !tv,
          // Startseite auf dem Fernseher: Fokus gleich auf „Abspielen“, die Leiste verdeckt sonst die Bühne
          autofocus: t == _tab && !(tv && t == Tab.mine && MineView.featured(widget.source, _lib!).isNotEmpty),
          onSelect: () => setState(() => _tab = t),
        );
    // Seitenleiste liegt über dem Inhalt und klappt darüber auf: der Inhalt behält seine Breite. Vorher
    // wurde er bei jedem Betreten/Verlassen der Leiste neu angeordnet (ruckelt auf TV-Boxen) und die
    // Einstellungen sprangen zwischen Handy- und TV-Ansicht, wobei die Fernbedienung den Fokus verlor.
    final open = _navOpen || !tv;
    final rail = tv ? 84.0 : 228.0;
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(36, 20, 24, 0),
      child: Row(children: [
        if (_tab != Tab.mine) ...[
          FxMorph(
              id: _tab,
              child: Text(tr(_tabInfo[_tab]!.$1),
                  style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -1))),
          const SizedBox(width: 14),
        ],
        // Lange Namen („IPTV · Großbritannien“) kürzen statt die Zeile zu sprengen
        Expanded(
          child: Text(widget.source.name,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: ink(.68), fontSize: 14)),
        ),
        if (_tab != Tab.settings) ..._actions(),
        if (store.get('clock', true)) const Padding(padding: EdgeInsets.only(left: 12), child: Clock()),
      ]),
    );
    return PopScope(
      canPop: _navFocus.hasFocus || !tv,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _navNodes[_tab]!.requestFocus();
      },
      child: Scaffold(
        // Tablet / Handy quer: Leiste und Inhalt frei von Statusleiste und Kamera-Ausschnitt
        body: SafeArea(child: Stack(children: [
          Positioned.fill(
            left: rail,
            // Startseite: die Bühne geht bis zum oberen Rand, die Kopfzeile liegt darauf
            child: Column(children: [
              if (_tab != Tab.mine) header,
              Expanded(child: FxGroup(child: _body(header: header))),
            ]),
          ),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            child: Focus(
              focusNode: _navFocus,
              onFocusChange: (v) {
                setState(() => _navOpen = v);
                // Fernbedienung: mit „Links“ in die Leiste landet man sonst auf dem nächstgelegenen Eintrag
                // (z. B. Downloads) und wechselt ungewollt den Bereich: immer beim aktiven Bereich ankommen
                if (v && tv && !_navNodes[_tab]!.hasPrimaryFocus) _navNodes[_tab]!.requestFocus();
              },
              child: AnimatedContainer(
                duration: fxMs(340),
                curve: Motion.enter,
                width: open ? 228 : 84,
                decoration: BoxDecoration(
                  // Zugeklappt ruhig im Hintergrund, aufgeklappt eine eigene Ebene
                  color: tv && !_navOpen ? bg : surface,
                  boxShadow: tv && _navOpen
                      ? [BoxShadow(color: Colors.black.withValues(alpha: isLight ? .15 : .5), blurRadius: 30)]
                      : null,
                ),
                padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    height: 40,
                    child: ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.centerLeft,
                        maxWidth: 260,
                        child: Padding(
                            padding: const EdgeInsets.only(left: 12),
                            child: FittedBox(fit: BoxFit.scaleDown, child: Wordmark(compact: !open))),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  // Fernseher haben meist nur 540 logische Pixel Höhe: Bereiche scrollen statt abschneiden
                  Expanded(
                    child: SingleChildScrollView(
                      child: Stack(children: [
                        // Markierung gleitet zum gewählten Bereich
                        if (navItems.indexOf(_tab) case final k when k >= 0 && _tab != Tab.settings)
                          AnimatedPositioned(
                            duration: fxMs(480),
                            curve: Motion.spring,
                            top: k * _NavItem.extent,
                            left: 0,
                            right: 0,
                            height: _NavItem.height,
                            child: const _NavMark(),
                          ),
                        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          for (final t in navItems)
                            if (t != Tab.settings) item(t),
                        ]),
                      ]),
                    ),
                  ),
                  Stack(children: [
                    if (_tab == Tab.settings) const Positioned(left: 0, right: 0, top: 0, height: _NavItem.height, child: _NavMark()),
                    item(Tab.settings),
                  ]),
                  _NavItem(
                    icon: Icons.swap_horiz_rounded,
                    label: tr('Server wechseln'),
                    expanded: open,
                    onSelect: () => Navigator.pop(context),
                  ),
                ]),
              ),
            ),
          ),
        ])),
      ),
    );
  }
}

/// Fläche hinter dem gewählten Bereich, mit Akzentstrich.
class _NavMark extends StatelessWidget {
  const _NavMark();

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(color: ink(.08), borderRadius: BorderRadius.circular(12)),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Container(
              width: 3, height: 20, decoration: BoxDecoration(color: store.accent, borderRadius: BorderRadius.circular(2))),
        ),
      );
}

class _NavItem extends StatelessWidget {
  static const height = 46.0, extent = height + 4;
  final FocusNode? focusNode;
  final Tab? tab;
  final IconData? icon;
  final String? label;
  final bool selected, expanded, autofocus;
  final VoidCallback onSelect;

  const _NavItem({
    this.focusNode,
    this.tab,
    this.icon,
    this.label,
    this.selected = false,
    required this.expanded,
    this.autofocus = false,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Tap(
        fill: true,
        scale: 1,
        focusNode: focusNode,
        autofocus: autofocus,
        onTap: onSelect,
        // TV: Tab wechselt schon beim Fokussieren (wie Apple TV). Erst nach dem Bild prüfen, ob der Fokus
        // noch hier ist: beim Betreten der Leiste lenkt sie ihn zum aktiven Bereich um
        onFocus: (v) {
          if (!v || tab == null || tab == Tab.settings || formFactor(context) != Ff.tv) return;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (focusNode?.hasPrimaryFocus ?? false) onSelect();
          });
        },
        radius: 12,
        child: SizedBox(
          height: height,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              maxWidth: 200,
              child: Row(children: [
                const SizedBox(width: 14),
                AnimatedScale(
                  scale: selected ? 1.12 : 1,
                  duration: fxMs(420),
                  curve: Motion.spring,
                  child: Icon(icon ?? _tabInfo[tab]!.$2, size: 22, color: selected ? accent : ink(.7)),
                ),
                const SizedBox(width: 16),
                Flexible(
                  child: AnimatedOpacity(
                    opacity: expanded ? 1 : 0,
                    duration: store.anim,
                    child: Text(label ?? tr(_tabInfo[tab]!.$1),
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected ? fg : ink(.7))),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class Clock extends StatefulWidget {
  const Clock({super.key});

  @override
  State<Clock> createState() => _ClockState();
}

/// Uhr: aktualisiert sich genau zum Minutenwechsel (vorher alle 15 s und bei jedem Neuaufbau ein neuer Takt).
class _ClockState extends State<Clock> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  void _schedule() {
    final now = DateTime.now();
    _t = Timer(Duration(seconds: 60 - now.second, milliseconds: -now.millisecond + 50), () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(
        TimeOfDay.now().format(context),
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]),
      );
}

// ---------------- Inhalt eines Typs: Kategorien + Raster ----------------

List<MediaItem> sorted(List<MediaItem> l) {
  switch (store.get('sort', 'default')) {
    case 'az': return [...l]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    case 'za': return [...l]..sort((a, b) => b.name.toLowerCase().compareTo(a.name.toLowerCase()));
    case 'new': return [...l]..sort((a, b) => b.added.compareTo(a.added));
    case 'rating':
      return [...l]..sort((a, b) => (double.tryParse(b.rating ?? '') ?? 0).compareTo(double.tryParse(a.rating ?? '') ?? 0));
  }
  return l;
}

// Anbieter-Präfixe wie "DE | Sport", "|TR| Ulusal", "[EN] News", "4K: Filme"
final _prefixRe = RegExp(r'^\s*[\[(|]?\s*([A-Z0-9]{2,3}(?:-[A-Z]{2})?)\s*[\])|:\-–•]+\s*(\S.*)$');

/// Teilt einen Kategorienamen in Länder-/Anbieterpräfix und lesbaren Namen.
({String? prefix, String name}) splitGroup(String g) {
  final m = _prefixRe.firstMatch(g);
  return m == null ? (prefix: null, name: g.trim()) : (prefix: m.group(1), name: m.group(2)!.trim());
}

class ContentView extends StatefulWidget {
  final Source source;
  final Library lib;
  final Kind kind;
  final VoidCallback onSearch;
  final VoidCallback? onGuide;
  const ContentView(
      {super.key, required this.source, required this.lib, required this.kind, required this.onSearch, this.onGuide});

  @override
  State<ContentView> createState() => _ContentViewState();
}

class _ContentViewState extends State<ContentView> {
  static const _all = '\u0000all', _fav = '\u0000fav', _recent = '\u0000new';
  final _byGroup = <String, List<MediaItem>>{};
  late final List<String> _groups;
  late final Map<String, int> _prefixes; // Präfix -> Anzahl Kategorien
  String? _prefix; // aktiver Präfixfilter, null = alle
  String _sel = _all;
  // Stalker: pro Kategorie nachgeladene Einträge
  final _lazyItems = <String, List<MediaItem>>{};
  Timer? _lazyTimer;
  List<MediaItem>? _itemsCache;

  bool get _lazy => widget.lib.lazy != null && widget.kind != Kind.live;
  String get _key => '${widget.source.id}_${widget.kind.index}';

  void _fetch(String g) {
    if (!_lazy || g == _fav || _lazyItems.containsKey(g)) return;
    widget.lib.lazy!(widget.kind, g).then((l) {
      if (mounted) setState(() => _lazyItems[g] = l);
    }).catchError((Object e) {
      if (!mounted) return;
      setState(() => _lazyItems[g] = const []);
      toast(context, tr('Kategorie konnte nicht geladen werden: {0}', [explain(e)]));
    });
  }

  @override
  void dispose() {
    _lazyTimer?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    for (final m in widget.lib.of(widget.kind)) {
      (_byGroup[m.group] ??= []).add(m);
    }
    _groups = widget.lib.groups[widget.kind]!
        .where((g) => (!store.hideAdult || !isAdult(g)) && !store.isHidden(widget.source, widget.kind, g))
        .toList();
    if (store.get('sortGroups', false)) {
      _groups.sort((a, b) => splitGroup(a).name.toLowerCase().compareTo(splitGroup(b).name.toLowerCase()));
    }
    final counts = <String, int>{};
    for (final g in _groups) {
      final p = _prefixOf(g);
      if (p != null) counts[p] = (counts[p] ?? 0) + 1;
    }
    // Filter nur anbieten, wenn es wirklich mehrere Präfixe gibt
    _prefixes = counts.length >= 2 ? (Map.fromEntries(counts.entries.toList()..sort((a, b) => b.value - a.value))) : {};
    final p = store.get('prefix_$_key', '');
    _prefix = _prefixes.containsKey(p) ? p : null;
    _sel = store.get('lastGroup_$_key', _all);
    if (_sel != _all && _sel != _fav && _sel != _recent && !_visibleGroups.contains(_sel)) _sel = _all;
    if (_lazy && _sel == _recent) _sel = _all;
    _fetch(_sel);
  }

  // Präfix je Kategorie einmal bestimmen statt für jeden Eintrag (Regex bei 100 000 Filmen spürbar)
  final _prefixCache = <String, String?>{};
  String? _prefixOf(String g) => _prefixCache.putIfAbsent(g, () => splitGroup(g).prefix);

  List<String> get _visibleGroups => _prefix == null ? _groups : _groups.where((g) => _prefixOf(g) == _prefix).toList();

  int _count(String g) => switch (g) {
        _fav => store.favsOf(widget.source, widget.kind).length,
        _all || _recent => -1,
        _ => _byGroup[g]?.length ?? _lazyItems[g]?.length ?? -1,
      };

  List<MediaItem> _computeItems() {
    if (_sel == _fav) return store.favsOf(widget.source, widget.kind);
    bool ok(MediaItem m) =>
        (!store.hideAdult || !isAdult(m.group)) && (_prefix == null || _prefixOf(m.group) == _prefix);
    if (_lazy) return sorted((_lazyItems[_sel] ?? const []).where(ok).toList());
    if (_sel == _recent) {
      return ([...widget.lib.of(widget.kind).where(ok)]..sort((a, b) => b.added.compareTo(a.added))).take(200).toList();
    }
    if (_sel == _all) return sorted(widget.lib.of(widget.kind).where(ok).toList());
    return sorted(_byGroup[_sel] ?? const []);
  }

  void _select(String g) {
    if (g == _sel) return;
    setState(() {
      _sel = g;
      _itemsCache = null;
    });
    store.set('lastGroup_$_key', g, notify: false);
    // Verzögert laden: beim Durchscrollen der Kategorien am TV nicht jede abrufen
    _lazyTimer?.cancel();
    _lazyTimer = Timer(const Duration(milliseconds: 350), () => _fetch(g));
  }

  Future<void> _hideGroup(String g) async {
    final ok = await pick(context, _label(g), {true: tr('Kategorie ausblenden'), false: tr('Abbrechen')});
    if (ok != true || !mounted) return;
    store.hideGroup(widget.source, widget.kind, g);
    setState(() {
      _groups.remove(g);
      if (_sel == g) _sel = _all;
      _itemsCache = null;
    });
    toast(context, tr('Ausgeblendet. Zurückholen unter Einstellungen › Daten.'));
  }

  void _setPrefix(String? p) {
    setState(() {
      _prefix = p;
      _itemsCache = null;
      if (_sel != _all && _sel != _fav && _sel != _recent && !_visibleGroups.contains(_sel)) _sel = _all;
    });
    store.set('prefix_$_key', p ?? '', notify: false);
  }

  String _label(String g) => switch (g) {
        _all => _prefix == null ? tr('Alle') : tr('Alle {0}', [_prefix]),
        _fav => tr('Favoriten'),
        _recent => tr('Neu hinzugefügt'),
        _ => _prefix != null ? splitGroup(g).name : g,
      };

  IconData? _icon(String g) => switch (g) {
        _all => Icons.apps_rounded,
        _fav => Icons.bookmark_rounded,
        _recent => Icons.schedule_rounded,
        _ => null,
      };

  /// Handy: Kategorie-Auswahl als Vollbild-Liste mit Suchfeld.
  Future<void> _openPicker(List<String> cats) async {
    final g = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: surface,
      showDragHandle: true,
      builder: (c) => _CategoryPicker(cats: cats, selected: _sel, label: _label, icon: _icon, count: _count),
    );
    if (g != null) _select(g);
  }

  /// Länder-/Sprachfilter. Wenige Präfixe: Pillen zum Durchblättern. Viele (große Anbieter haben 30+ Länder):
  /// ein Knopf mit Auswahlliste. Die Pillenleiste war dann mit der Fernbedienung kaum bedienbar und
  /// zeichnete über den Rand in das Raster.
  Widget _prefixBar() {
    if (_prefixes.length > 6) {
      return Tap(
        radius: 12,
        scale: 1.02,
        onTap: () async {
          const all = '\u0000';
          final p = await pick<String>(context, tr('Land / Sprache'), {
            all: tr('Alle · {0}', [_groups.length]),
            for (final e in _prefixes.entries) e.key: '${e.key} · ${e.value}',
          }, current: _prefix ?? all);
          if (p != null && mounted) _setPrefix(p == all ? null : p);
        },
        child: Container(
          color: surface2,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(children: [
            Icon(Icons.public, size: 18, color: store.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(_prefix == null ? tr('Alle Länder · {0}', [_prefixes.length]) : _prefix!,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            const Icon(Icons.expand_more_rounded, size: 20),
          ]),
        ),
      );
    }
    return SizedBox(
      height: 44,
      child: FxGroup(
        child: ListView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.hardEdge,
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
          children: [
            Pill(tr('Alle'), selected: _prefix == null, onTap: () => _setPrefix(null)),
            for (final p in _prefixes.keys)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Pill(p, selected: _prefix == p, onTap: () => _setPrefix(p)),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    final cats = [_all, _fav, if (widget.kind != Kind.live && !_lazy) _recent, ..._visibleGroups];
    final loading = _lazy && _sel != _fav && !_lazyItems.containsKey(_sel);
    final grid = loading
        ? const Center(child: CircularProgressIndicator())
        : ListenableBuilder(
            listenable: store,
            builder: (_, _) => FxSwitch(
              id: '$_sel$_prefix',
              order: cats.indexOf(_sel),
              axis: wide ? Axis.vertical : Axis.horizontal,
              distance: 20,
              child: MediaGrid(
              key: PageStorageKey('${widget.kind}$_sel$_prefix'),
              source: widget.source,
              // Favoriten können sich ändern, der Rest wird nur bei Auswahlwechsel neu sortiert
              items: _sel == _fav ? _computeItems() : (_itemsCache ??= _computeItems()),
              empty: _sel == _fav ? tr('Noch keine Favoriten.\nOK lange drücken zum Hinzufügen.') : tr('Keine Einträge'),
            )),
          );

    if (!wide) {
      return Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
          child: Row(children: [
            Expanded(
              child: Tap(
                radius: 12,
                scale: 1.02,
                onTap: () => _openPicker(cats),
                child: Container(
                  color: surface2,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(children: [
                    Icon(_icon(_sel) ?? Icons.folder_rounded, size: 20, color: store.accent),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(tr('Kategorie · {0}', [cats.length - 2 - (cats.contains(_recent) ? 1 : 0)]),
                            style: TextStyle(color: textDim, fontSize: 11.5)),
                        Text(_label(_sel),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                      ]),
                    ),
                    const Icon(Icons.expand_more_rounded),
                  ]),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Tap(
              radius: 12,
              onTap: widget.onSearch,
              child: Container(
                color: surface2,
                padding: const EdgeInsets.all(13),
                child: const Icon(Icons.search_rounded),
              ),
            ),
            if (widget.onGuide != null) ...[
              const SizedBox(width: 8),
              Tap(
                radius: 12,
                onTap: widget.onGuide,
                child: Container(color: surface2, padding: const EdgeInsets.all(13), child: const Icon(Icons.view_agenda_rounded)),
              ),
            ],
          ]),
        ),
        if (_prefixes.isNotEmpty)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _prefixBar()),
        Expanded(child: grid),
      ]);
    }

    return Row(children: [
      SizedBox(
        width: 270,
        child: FxGroup(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (_prefixes.isNotEmpty)
              Padding(padding: const EdgeInsets.fromLTRB(20, 12, 8, 0), child: _prefixBar()),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(20, 12, 8, 24),
                itemCount: cats.length,
                itemBuilder: (_, i) => _CategoryRow(
                  label: _label(cats[i]),
                  icon: _icon(cats[i]),
                  count: _count(cats[i]),
                  selected: cats[i] == _sel,
                  divider: i == (cats.contains(_recent) ? 3 : 2),
                  onTap: () => _select(cats[i]),
                  onLongPress: _icon(cats[i]) == null ? () => _hideGroup(cats[i]) : null,
                ),
              ),
            ),
          ]),
        ),
      ),
      Expanded(
        child: Column(children: [
          if (widget.kind == Kind.live && LivePreview.enabled(context)) LivePreview(source: widget.source),
          Expanded(child: FxGroup(child: grid)),
        ]),
      ),
    ]);
  }
}

class _CategoryRow extends StatelessWidget {
  final String label;
  final IconData? icon;
  final int count;
  final bool selected, divider;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const _CategoryRow({
    this.onLongPress,
    required this.label,
    required this.icon,
    required this.count,
    required this.selected,
    required this.onTap,
    this.divider = false,
  });

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (divider)
          Padding(
            padding: EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Text(tr('KATEGORIEN'), style: TextStyle(color: textDim, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Tap(
            fill: true,
            scale: 1,
            radius: 10,
            onTap: onTap,
            onLongPress: onLongPress,
            child: AnimatedContainer(
              duration: fxMs(260),
              curve: Motion.enter,
              // Gewählt rückt ein Stück ein
              padding: EdgeInsets.fromLTRB(selected ? 16 : 12, 10, 12, 10),
              color: selected ? store.accent.withValues(alpha: .16) : Colors.transparent,
              child: Row(children: [
                if (icon != null) ...[
                  Icon(icon, size: 18, color: selected ? store.accent : ink(.6)),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected ? fg : ink(.7),
                      )),
                ),
                if (count >= 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(color: ink(.1), borderRadius: BorderRadius.circular(20)),
                    child: Text('$count', style: TextStyle(color: ink(.6), fontSize: 11.5)),
                  ),
              ]),
            ),
          ),
        ),
      ]);
}

class _CategoryPicker extends StatefulWidget {
  final List<String> cats;
  final String selected;
  final String Function(String) label;
  final IconData? Function(String) icon;
  final int Function(String) count;
  const _CategoryPicker(
      {required this.cats, required this.selected, required this.label, required this.icon, required this.count});

  @override
  State<_CategoryPicker> createState() => _CategoryPickerState();
}

class _CategoryPickerState extends State<_CategoryPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = normalize(_q);
    final list = widget.cats.where((g) => q.isEmpty || normalize(widget.label(g)).contains(q)).toList();
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .85,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            onChanged: (v) => setState(() => _q = v),
            decoration: InputDecoration(hintText: tr('Kategorie suchen'), prefixIcon: Icon(Icons.search_rounded)),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.fromLTRB(12, 0, 12, 24),
            itemCount: list.length,
            itemBuilder: (c, i) => _CategoryRow(
              label: widget.label(list[i]),
              icon: widget.icon(list[i]),
              count: widget.count(list[i]),
              selected: list[i] == widget.selected,
              onTap: () => Navigator.pop(c, list[i]),
            ),
          ),
        ),
      ]),
    );
  }
}

List<String> _normalizeAll(List<String> names) => [for (final n in names) normalize(n)];

/// Für Suche: Kleinbuchstaben, Umlaute vereinfacht, Satzzeichen weg ("Spider-Man" = "spider man").
String normalize(String s) => s
    .toLowerCase()
    .replaceAll('ä', 'a')
    .replaceAll('ö', 'o')
    .replaceAll('ü', 'u')
    .replaceAll('ß', 'ss')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

/// Raster aus Postern (Filme/Serien) oder Senderkacheln (Live).
class MediaGrid extends StatefulWidget {
  final Source source;
  final List<MediaItem> items;
  final String? empty;
  const MediaGrid({super.key, required this.source, required this.items, this.empty});

  @override
  State<MediaGrid> createState() => _MediaGridState();
}

class _MediaGridState extends State<MediaGrid> {
  final _born = Born();

  @override
  Widget build(BuildContext context) {
    final MediaGrid(:source, :items, :empty) = widget;
    if (items.isEmpty) {
      return Center(
        child: Rise(0,
            child: Text(empty ?? tr('Keine Einträge'),
                textAlign: TextAlign.center, style: TextStyle(color: textDim, fontSize: 15))),
      );
    }
    final live = items.first.kind == Kind.live;
    final s = store.tileScale * (formFactor(context) == Ff.phone ? .8 : 1);
    final listMode = live && store.get('liveAsList', false);
    const pad = EdgeInsets.fromLTRB(20, 16, 24, 32);
    const gap = 16.0;
    return LayoutBuilder(builder: (context, box) {
      // Kachelhöhe aus Breite plus Text: bei großer Schrift läuft nichts über
      final maxW = (live ? 210 : 168) * s;
      final room = math.max(1.0, box.maxWidth - pad.horizontal);
      // Liste: immer eine Spalte, ein Sender pro Zeile
      final cols = listMode ? 1 : math.max(1, (room / (maxW + gap)).ceil());
      final w = (room - gap * (cols - 1)) / cols;
      final scaler = MediaQuery.textScalerOf(context);
      return GridView.builder(
        padding: pad,
        clipBehavior: Clip.hardEdge,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          mainAxisExtent: listMode ? 26 + scaler.scale(42) : (live ? w * .62 + 24 + scaler.scale(36) : w * 1.5 + posterText(context)),
          crossAxisSpacing: gap,
          mainAxisSpacing: listMode ? 8 : 18,
        ),
        itemCount: items.length,
        itemBuilder: (c, i) => Rise(
          // Schräg von oben links: Spalte und Reihe zählen beide
          i ~/ cols * 2 + i % cols,
          still: _born.still(i, cols * 4),
          distance: 24,
          child: MediaTile(
            source: source,
            item: items[i],
            listMode: listMode,
            onTap: () => openItem(c, source, items[i], siblings: live ? items : null),
          ),
        ),
      );
    });
  }
}

class MediaTile extends StatefulWidget {
  final Source source;
  final MediaItem item;
  final VoidCallback onTap;
  final bool listMode;
  final double? progress;
  final String? caption;

  const MediaTile({
    super.key,
    required this.source,
    required this.item,
    required this.onTap,
    this.listMode = false,
    this.progress,
    this.caption,
  });

  @override
  State<MediaTile> createState() => _MediaTileState();
}

class _MediaTileState extends State<MediaTile> {
  final _tag = Object(); // Poster fliegt in die Detailseite
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final MediaTile(:source, :item, :listMode, :caption) = widget;
    final fav = store.isFav(source, item);
    final p = widget.progress ?? (item.kind == Kind.movie ? store.progressOf(item.url) : 0.0);
    final badge = Positioned(
      top: 7,
      right: 7,
      child: AnimatedScale(
        scale: fav ? 1 : 0,
        duration: fxMs(420),
        curve: fav ? Motion.spring : Curves.easeIn,
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(color: Colors.black.withValues(alpha: .62), shape: BoxShape.circle),
          child: Icon(Icons.bookmark_rounded, size: 15, color: store.accent),
        ),
      ),
    );

    if (item.kind == Kind.live) {
      return Tap(
        onTap: widget.onTap,
        onLongPress: () => toggleFav(context, source, item),
        onFocus: (v) {
          if (v) LivePreview.focus(item);
        },
        radius: 14,
        scale: listMode ? 1.02 : 1.06,
        child: Container(
          color: surface,
          child: listMode
              ? Row(children: [
                  SizedBox(width: 90, child: Padding(padding: const EdgeInsets.all(8), child: Artwork(item.logo, item.name, fit: BoxFit.contain, width: 90))),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                      // Aktuelle Sendung wie in der Kachel
                      ListenableBuilder(
                        listenable: epg,
                        builder: (_, _) {
                          final now = epg.now(source, item.epgId);
                          return now == null
                              ? const SizedBox.shrink()
                              : Row(children: [
                                  SizedBox(
                                    width: 46,
                                    child: LinearProgressIndicator(
                                        value: now.progress, minHeight: 2.5, color: store.accent, backgroundColor: ink(.12)),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(now.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: 11.5, color: textDim)),
                                  ),
                                ]);
                        },
                      ),
                    ]),
                  ),
                  if (fav) Padding(padding: const EdgeInsets.only(right: 12), child: Icon(Icons.bookmark_rounded, size: 18, color: store.accent)),
                ])
              : Stack(children: [
                  Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                        child: Artwork(item.logo, item.name, fit: BoxFit.contain, width: 170),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 11),
                      child: Column(children: [
                        Text(caption ?? item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                        // Aktuelle Sendung aus dem Programmführer
                        ListenableBuilder(
                          listenable: epg,
                          builder: (_, _) {
                            final now = epg.now(source, item.epgId);
                            return now == null
                                ? const SizedBox.shrink()
                                : Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Column(children: [
                                      Text(now.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.center,
                                          style: TextStyle(fontSize: 11.5, color: textDim)),
                                      const SizedBox(height: 5),
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(2),
                                        child: LinearProgressIndicator(
                                            value: now.progress, minHeight: 2.5, color: store.accent, backgroundColor: ink(.12)),
                                      ),
                                    ]),
                                  );
                          },
                        ),
                      ]),
                    ),
                  ]),
                  badge,
                ]),
        ),
      );
    }

    final meta = [
      if (item.year != null && item.year!.length >= 4) item.year!.substring(0, 4),
      if (item.rating != null && item.rating != '0' && double.tryParse(item.rating!) != null)
        '★ ${double.parse(item.rating!).toStringAsFixed(1)}',
    ].join('  ·  ');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      AspectRatio(
        aspectRatio: 2 / 3,
        child: Tap(
          onTap: () {
            PosterTag.next = _tag;
            widget.onTap();
            PosterTag.next = null;
          },
          onLongPress: () => toggleFav(context, source, item),
          onFocus: (v) => setState(() => _focus = v),
          radius: 12,
          scale: 1.07,
          child: Stack(fit: StackFit.expand, children: [
            Hero(tag: _tag, child: Artwork(item.logo, item.name, width: 240)),
            badge,
            if (p > 0)
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(value: p, minHeight: 4, color: store.accent, backgroundColor: Colors.black54),
                ),
              ),
          ]),
        ),
      ),
      const SizedBox(height: 10),
      // Titel tritt zurück, bis die Kachel gewählt ist: das Bild führt
      AnimatedDefaultTextStyle(
        duration: fxMs(220),
        style: DefaultTextStyle.of(context)
            .style
            .copyWith(fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.25, color: ink(_focus ? 1 : .82)),
        child: Text(caption ?? item.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
      if (meta.isNotEmpty) Text(meta, maxLines: 1, style: TextStyle(fontSize: 12, color: textDim)),
    ]);
  }
}

/// Gibt der Detailseite mit, aus welcher Kachel sie geöffnet wurde (dasselbe Poster kann in mehreren Reihen stehen).
abstract final class PosterTag {
  static Object? next;
}

// ---------------- Suche ----------------

class SearchView extends StatefulWidget {
  final Source source;
  final Library lib;
  const SearchView({super.key, required this.source, required this.lib});

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  final _ctrl = TextEditingController();
  final _field = FocusNode();
  Timer? _debounce;
  Kind? _only; // Filter: nur Live/Filme/Serien
  Map<Kind, List<MediaItem>> _results = {};
  bool _remoteBusy = false;
  int _runId = 0;
  // Namen einmal normalisieren statt bei jedem Tastendruck. Große Listen im Hintergrund: bei 100 000 Filmen
  // fror sonst der erste Tastendruck die Oberfläche für Sekunden ein (TV-Boxen)
  late final Future<Map<Kind, List<(String, MediaItem)>>> _index = () async {
    final items = {
      for (final k in Kind.values)
        k: [
          for (final m in widget.lib.of(k))
            if (!store.hideAdult || !isAdult(m.group)) m,
        ],
    };
    final names = [for (final l in items.values) for (final m in l) m.name];
    final norm = names.length < 3000 ? _normalizeAll(names) : await compute(_normalizeAll, names);
    var i = 0;
    return {
      for (final e in items.entries) e.key: [for (final m in e.value) (norm[i++], m)],
    };
  }();

  @override
  void initState() {
    super.initState();
    _index.ignore(); // schon beim Öffnen der Suche anstoßen
    // TV: Fokus erst aufs Feld legen; Tastatur öffnet sich mit OK
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && formFactor(context) != Ff.tv) _field.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    _field.dispose();
    super.dispose();
  }

  List<String> get _recent => store.get('recentSearches', '').split('\n').where((x) => x.isNotEmpty).toList();

  void _remember(String q) {
    q = q.trim();
    if (q.length < 2) return;
    store.set('recentSearches', ([q, ..._recent.where((x) => x != q)].take(10)).join('\n'));
  }

  void _search(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () => _run(q));
  }

  Future<void> _run(String q) async {
    final id = ++_runId;
    final n = normalize(q);
    if (n.isEmpty) {
      return setState(() {
        _results = {};
        _remoteBusy = false;
      });
    }
    final index = await _index;
    // Inzwischen weitergetippt: die neuere Suche gilt
    if (!mounted || id != _runId) return;
    final words = n.split(' ');
    final res = <Kind, List<MediaItem>>{};
    for (final k in Kind.values) {
      final starts = <MediaItem>[], contains = <MediaItem>[];
      for (final (name, m) in index[k]!) {
        if (!words.every(name.contains)) continue;
        (name.startsWith(n) ? starts : contains).add(m);
        if (starts.length + contains.length >= 300) break;
      }
      res[k] = [...starts, ...contains]; // Treffer am Wortanfang zuerst
    }
    setState(() => _results = res);
    // Stalker: Filme/Serien sind nicht vorgeladen, daher beim Portal suchen
    final remote = widget.lib.search;
    if (remote != null && n.length >= 2) {
      setState(() => _remoteBusy = true);
      Future.wait([remote(Kind.movie, q), remote(Kind.series, q)]).then((r) {
        if (!mounted || _ctrl.text != q) return;
        setState(() {
          _results = {..._results, Kind.movie: r[0], Kind.series: r[1]};
          _remoteBusy = false;
        });
      }).catchError((_) {
        if (mounted) setState(() => _remoteBusy = false);
      });
    }
  }

  void _apply(String q) {
    _ctrl.text = q;
    _run(q);
  }

  static Map<Kind, String> get _names => {Kind.live: tr('Live'), Kind.movie: tr('Filme'), Kind.series: tr('Serien')};

  @override
  Widget build(BuildContext context) {
    final sections = _results.entries.where((e) => e.value.isNotEmpty && (_only == null || e.key == _only)).toList();
    final total = _results.values.fold(0, (a, l) => a + l.length);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 24, 8),
        child: InputBox(
          controller: _ctrl,
          focusNode: _field,
          onChanged: _search,
          onSubmitted: (q) {
            _remember(q);
            _run(q);
          },
          style: const TextStyle(fontSize: 18),
          decoration: InputDecoration(
            hintText: tr('Sender, Filme, Serien …'),
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _remoteBusy
                ? const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                : (_ctrl.text.isEmpty
                    ? null
                    : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => _apply(''))),
          ),
        ),
      ),
      if (_results.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            Pill(tr('Alle · {0}', [total]), selected: _only == null, onTap: () => setState(() => _only = null)),
            for (final k in Kind.values)
              if (_results[k]?.isNotEmpty == true)
                Pill('${_names[k]} · ${_results[k]!.length}', selected: _only == k, onTap: () => setState(() => _only = k)),
          ]),
        ),
      Expanded(
        child: _ctrl.text.isEmpty
            ? ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 30), children: [
                if (_recent.isNotEmpty) ...[
                  SectionTitle(tr('Zuletzt gesucht')),
                  // "Leeren" zuletzt, damit die Fernbedienung zuerst auf den Suchbegriffen landet
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final q in _recent) Pill(q, icon: Icons.history_rounded, onTap: () => _apply(q)),
                    Pill(tr('Leeren'), icon: Icons.close_rounded, onTap: () => store.set('recentSearches', '')),
                  ]),
                ] else
                  Padding(
                    padding: EdgeInsets.only(top: 60),
                    child: Text(tr('Suche nach Sendern, Filmen und Serien.'),
                        textAlign: TextAlign.center, style: TextStyle(color: textDim)),
                  ),
              ])
            : sections.isEmpty
                ? Center(child: Text(_remoteBusy ? tr('Suche …') : tr('Nichts gefunden'), style: TextStyle(color: textDim)))
                : _only != null
                    ? MediaGrid(source: widget.source, items: _results[_only]!)
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(20, 0, 0, 30),
                        children: [
                          for (final e in sections) ...[
                            SectionTitle('${_names[e.key]} (${e.value.length})'),
                            MediaRow(
                              key: ValueKey(e.key),
                              count: e.value.length,
                              kind: e.key,
                              builder: (c, i) => MediaTile(
                                source: widget.source,
                                item: e.value[i],
                                onTap: () {
                                  _remember(_ctrl.text);
                                  openItem(c, widget.source, e.value[i], siblings: e.key == Kind.live ? e.value : null);
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
      ),
    ]);
  }
}


/// Handy: alles, was auf TV/PC in der Seitenleiste steht, plus Sprache direkt wählbar.
class MoreView extends StatelessWidget {
  final Source source;
  final bool hasGuide;
  final ValueChanged<Tab> onTab;
  const MoreView({super.key, required this.source, required this.hasGuide, required this.onTab});

  Widget _item(BuildContext c, IconData icon, String title, String? sub, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Tap(
          fill: true,
          scale: 1,
          radius: 14,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(16),
            color: surface,
            child: Row(children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(color: store.accent.withValues(alpha: .16), borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: store.accent),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                  if (sub != null) Text(sub, style: TextStyle(color: textDim, fontSize: 13)),
                ]),
              ),
              Icon(Icons.chevron_right_rounded, color: textDim),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _item(context, Icons.search_rounded, tr('Suche'), tr('Sender, Filme, Serien …'), () => onTab(Tab.search)),
          if (hasGuide) _item(context, Icons.view_agenda_rounded, tr('TV-Guide'), tr('Was läuft, Rückschau'), () => onTab(Tab.guide)),
          _item(context, Icons.download_rounded, tr('Downloads'), tr('{0} Dateien · {1}', [downloads.items.length, fmtBytes(downloads.usedBytes)]),
              () => onTab(Tab.downloads)),
          _item(context, Icons.translate_rounded, tr('Sprache'), languages[store.get('lang', 'system')], () async {
            final l = await pick(context, tr('Sprache'), Map<String, String>.from(languages), current: store.get('lang', 'system'));
            if (l != null) setLang(l);
          }),
          _item(context, Icons.palette_outlined, tr('Akzentfarbe'), hexColor(store.accent),
              () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()))),
          _item(context, Icons.tune_rounded, tr('Einstellungen'), tr('Wiedergabe, Kindersicherung, Daten …'),
              () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()))),
          _item(context, Icons.swap_horiz_rounded, tr('Server wechseln'), source.name, () => Navigator.pop(context)),
        ],
      );
}
