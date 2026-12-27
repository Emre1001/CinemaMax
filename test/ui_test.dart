import 'dart:convert';
import 'dart:io';

import 'package:cinemamax/epg.dart';
import 'package:cinemamax/models.dart';
import 'package:cinemamax/main.dart';
import 'package:cinemamax/playback.dart';
import 'package:cinemamax/repo.dart';
import 'package:cinemamax/store.dart';
import 'package:cinemamax/ui/browse.dart';
import 'package:cinemamax/ui/common.dart';
import 'package:cinemamax/ui/detail.dart';
import 'package:cinemamax/ui/fx.dart';
import 'package:cinemamax/ui/home.dart';
import 'package:cinemamax/ui/player.dart';
import 'package:cinemamax/ui/start.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Player ohne echte Wiedergabe: 10 von 100 Minuten, läuft.
class FakeEngine extends Engine {
  FakeEngine() {
    state.value = const PlaybackState(
        position: Duration(minutes: 10), duration: Duration(minutes: 100), playing: true, buffering: false, ready: true, size: Size(1920, 1080));
  }
  void _playing(bool v) => state.value =
      PlaybackState(position: state.value.position, duration: state.value.duration, playing: v, buffering: false, ready: true, size: state.value.size);

  @override
  Future<void> play() async => _playing(true);
  @override
  Future<void> pause() async => _playing(false);
  @override
  double get rate => 1;
  @override
  Future<List<Track>> audioTracks() async => [];
  @override
  Future<List<Track>> subtitleTracks() async => [];
  @override
  Widget view(BoxFit fit) => const ColoredBox(color: Color(0xFF223344), child: SizedBox.expand());
  @override
  dynamic noSuchMethod(Invocation i) => i.isMethod ? Future<void>.value() : null;
}

void main() {
  late Directory dir;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    dir = Directory.systemTemp.createTempSync('cmui');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    SharedPreferences.setMockInitialValues({'perf': 'full', 'lang': 'de', 'epg': false, 'showLogos': false});
    await store.init();
  });

  http.Client server({bool Function(String action)? broken}) => MockClient((r) async {
        final a = r.url.queryParameters['action'] ?? '';
        if (broken?.call(a) ?? false) return http.Response('', 500);
        return http.Response(
            jsonEncode(switch (a) {
              '' => {'user_info': {'auth': 1, 'status': 'Active'}},
              'get_live_streams' => [{'stream_id': 1, 'name': 'Sender', 'category_id': '1'}],
              'get_vod_streams' => [
                  for (var i = 0; i < 9; i++)
                    {'stream_id': 10 + i, 'name': 'Film $i', 'category_id': '1', 'stream_icon': 'http://h.tv/$i.png', 'added': '${100 - i}'}
                ],
              'get_series' => [{'series_id': 50, 'name': 'Reihe', 'category_id': '1', 'cover': 'http://h.tv/s.png'}],
              'get_vod_info' || 'get_series_info' => {'info': {'plot': 'Handlung'}},
              _ => [{'category_id': '1', 'category_name': 'Drama'}],
            }),
            200);
      });

  Source xt(String id) => Source(id: id, name: 'X', type: SourceType.xtream, url: 'http://h.tv', user: 'u', pass: 'p');

  test('Rückschau nimmt die Uhrzeit des Servers', () {
    expect(Repo.serverOffset({'time_now': '2026-01-01 14:00:03', 'timestamp_now': 1767268800}), const Duration(hours: 2));
    expect(Repo.serverOffset({'time_now': 'x'}), isNull);
    expect(Repo.serverOffset(null), isNull);
    final u = Repo.catchupUrl(xt('c'), const MediaItem(id: '7', name: 'S', kind: Kind.live, group: 'g', url: 'http://h.tv/live/u/p/7.ts'),
        DateTime.utc(2026, 1, 1, 12), DateTime.utc(2026, 1, 1, 13), offset: const Duration(hours: 2));
    expect(u, contains('2026-01-01:14-00'));
  });

  test('Fällt eine Liste beim Aktualisieren aus, bleiben ihre alten Einträge', () async {
    final s = xt('teil');
    await http.runWithClient(() => Repo.load(s, force: true), server);
    final again = await http.runWithClient(
        () => Repo.load(s, force: true), () => server(broken: (a) => a == 'get_vod_streams'));
    expect(again.of(Kind.movie).length, 9);
    expect(again.of(Kind.live).length, 1);
  });

  test('Laufende Sendung auch in langen Listen und bei Lücken', () {
    final n = DateTime.now();
    final l = [for (var i = -300; i < 300; i++) Prog(n.add(Duration(minutes: i * 30 - 5)), n.add(Duration(minutes: i * 30 + 25)), '$i', null)];
    expect(EpgStore.nowIn(l)?.title, '0');
    expect(EpgStore.nowIn([...l]..removeAt(300)), isNull);
    expect(EpgStore.nowIn(const []), isNull);
  });

  testWidgets('Senderliste als Liste: eine Zeile je Sender, auch auf dem Fernseher', (t) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      t.view.reset();
      store.set('liveAsList', false);
    });
    final s = Source(id: 'l', name: 'L', type: SourceType.m3u, url: 'http://h.tv/x.m3u');
    final items = [for (var i = 0; i < 4; i++) MediaItem(id: '$i', name: 'Sender $i', kind: Kind.live, group: 'g', url: 'http://h.tv/$i')];
    Widget app() => MaterialApp(home: Scaffold(body: MediaGrid(source: s, items: items)));
    await t.pumpWidget(app());
    await t.pump(const Duration(seconds: 1));
    expect(t.getTopLeft(find.text('Sender 1')).dy, t.getTopLeft(find.text('Sender 0')).dy);
    store.set('liveAsList', true);
    await t.pumpWidget(app());
    await t.pump(const Duration(seconds: 1));
    expect(t.getTopLeft(find.text('Sender 1')).dy, greaterThan(t.getTopLeft(find.text('Sender 0')).dy));
    expect(t.takeException(), isNull);
  });

  testWidgets('Rise behält Fokus und Zustand, wenn die Bewegung endet', (t) async {
    final f = FocusNode();
    addTearDown(f.dispose);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Rise(0, child: TextField(focusNode: f)))));
    f.requestFocus();
    await t.pump(const Duration(milliseconds: 100));
    final state = t.state(find.byType(TextField));
    await t.pumpAndSettle();
    expect(f.hasFocus, isTrue);
    expect(t.state(find.byType(TextField)), same(state));
  });

  testWidgets('FxSwitch zeigt nur den neuen Inhalt und steht am Ende still', (t) async {
    Widget app(int i) => MaterialApp(home: FxSwitch(id: i, order: i, child: Text('Seite $i')));
    await t.pumpWidget(app(0));
    final rest = t.getTopLeft(find.text('Seite 0'));
    await t.pumpWidget(app(1));
    expect(find.text('Seite 0'), findsNothing);
    await t.pump(const Duration(milliseconds: 30));
    expect(t.getTopLeft(find.text('Seite 1')).dx, greaterThan(rest.dx));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('Seite 1')), rest);
  });

  for (final (name, size, layout) in [
    ('Handy', const Size(320, 640), 'phone'),
    ('Fernseher', const Size(960, 540), 'tv'),
    ('Desktop', const Size(1440, 900), 'desktop'),
  ]) {
    for (final (lang, scale) in [('de', 1.0), ('tr', 1.4)]) {
      testWidgets('$name, $lang, Schrift $scale: Start, Bühne und Details ohne Überlauf', (t) async {
        store.set('layout', layout);
        store.set('lang', lang);
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(() {
          t.view.reset();
          t.platformDispatcher.clearTextScaleFactorTestValue();
          store.set('layout', 'auto');
          store.set('lang', 'de');
        });
        final s = xt('ui-$layout');
        final lib = (await t.runAsync(() => http.runWithClient(() => Repo.load(s, force: true), server)))!;
        Future<void> show(Widget w) async {
          await t.pumpWidget(MaterialApp(key: UniqueKey(), home: w));
          for (var i = 0; i < 8; i++) {
            await t.pump(const Duration(milliseconds: 150));
          }
          expect(t.takeException(), isNull, reason: '${w.runtimeType}');
        }

        await http.runWithClient(() async {
          await show(const StartScreen());
          await show(BrowseScreen(source: s));
          expect(find.byType(FeatureHero), findsOneWidget);
          if (layout == 'tv') {
            // Fokus auf „Abspielen“, nicht in der Leiste
            final c = FocusManager.instance.primaryFocus!.context!;
            expect(c.findAncestorWidgetOfExactType<FeatureHero>(), isNotNull);
          }
          await show(DetailScreen(source: s, item: lib.of(Kind.movie).first));
          await t.drag(find.byType(ListView).first, const Offset(0, -900));
          await t.pump(const Duration(milliseconds: 600));
          expect(find.byType(MediaRow), findsOneWidget);
          expect(t.takeException(), isNull);
          await show(DetailScreen(source: s, item: lib.of(Kind.series).first));
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 30));
        }, server);
      });
    }
  }

  testWidgets('Bühne wechselt von allein, aber nicht unter dem Fokus', (t) async {
    store.set('layout', 'desktop');
    addTearDown(() => store.set('layout', 'auto'));
    final s = Source(id: 'm', name: 'M', type: SourceType.m3u, url: 'http://h.tv/x.m3u');
    final items = [for (var i = 0; i < 3; i++) MediaItem(id: '$i', name: 'Titel $i', kind: Kind.movie, group: 'g', url: 'http://h.tv/$i')];
    await t.pumpWidget(MaterialApp(home: Scaffold(body: ListView(children: [FeatureHero(source: s, items: items)]))));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Titel 0'), findsOneWidget);
    await t.pump(const Duration(seconds: 9));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Titel 1'), findsOneWidget);
    Focus.of(t.element(find.descendant(of: find.byType(Pill), matching: find.byIcon(Icons.play_arrow_rounded)))).requestFocus();
    await t.pump();
    await t.pump(const Duration(seconds: 20));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Titel 1'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final layout in ['phone', 'tv', 'desktop']) {
    testWidgets('Player-Leisten ($layout): sichtbar, pausieren, blenden aus und kommen wieder', (t) async {
      store.set('layout', layout);
      t.view.physicalSize = layout == 'phone' ? const Size(720, 360) : const Size(960, 540);
      t.view.devicePixelRatio = 1;
      addTearDown(() {
        t.view.reset();
        store.set('layout', 'auto');
      });
      final e = FakeEngine();
      const m = MediaItem(id: '1', name: 'Mein Film', kind: Kind.movie, group: 'g', url: 'http://h.tv/1.mkv');
      final s = Source(id: 'p', name: 'P', type: SourceType.m3u, url: 'http://h.tv/x.m3u');
      await t.pumpWidget(MaterialApp(home: PlayerScreen(source: s, list: [PlayItem(m.url!, m.name, m)], index: 0, handoff: e)));
      await t.pump(const Duration(milliseconds: 600));
      double opacity() => t
          .widgetList<AnimatedOpacity>(find.ancestor(of: find.text('Mein Film'), matching: find.byType(AnimatedOpacity)))
          .fold(1.0, (a, w) => a * w.opacity);
      expect(opacity(), 1);
      expect(t.takeException(), isNull);
      await t.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await t.pump(const Duration(milliseconds: 400));
      expect(e.state.value.playing, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await t.pump(const Duration(seconds: 7));
      await t.pump(const Duration(milliseconds: 400));
      expect(opacity(), 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 30));
    });
  }

  testWidgets('Hell/Dunkel wächst als Kreis und räumt danach auf', (t) async {
    store.set('theme', 'dark');
    store.set('setupDone', true);
    await t.pumpWidget(const App());
    await t.pump(const Duration(seconds: 1));
    int covers() => find.descendant(of: find.byType(FxReveal), matching: find.byType(ClipPath)).evaluate().length;
    final before = covers();
    await t.runAsync(() async {
      setTheme('light');
      for (var i = 0; i < 20 && store.get('theme', '') != 'light'; i++) {
        await t.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(store.get('theme', ''), 'light');
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(covers(), before);
    expect(isLight, isTrue);
    expect(t.takeException(), isNull);
    store.set('theme', 'dark');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 30));
  });
}
