import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'downloads.dart';
import 'errors.dart';
import 'links.dart';
import 'perf.dart';
import 'playback.dart';
import 'repo.dart';
import 'store.dart';
import 'ui/common.dart';
import 'ui/fx.dart';
import 'ui/setup.dart';
import 'ui/splash.dart';
import 'ui/start.dart' show iptvSource;
import 'i18n.dart';
import 'update.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Fehler melden statt abstürzen: kurze deutsche Meldung, Details nur im Protokoll
  FlutterError.onError = (d) {
    FlutterError.presentError(d);
    reportError(d.exception, d.stack);
  };
  PlatformDispatcher.instance.onError = (e, st) {
    reportError(e, st);
    return true;
  };
  ErrorWidget.builder = friendlyErrorWidget;
  // Ohne libmpv (Linux: Paket fehlt) trotzdem starten und erklären, statt still nichts anzuzeigen
  Object? mpvMissing;
  try {
    MediaKit.ensureInitialized();
  } catch (e) {
    mpvMissing = e;
  }
  // Alte Android-Versionen kennen ISRG Root X1 (Let's Encrypt) nicht: für Playlists/EPG nachrüsten
  final certs = Platform.isAndroid
      ? rootBundle.load('assets/certs/isrgrootx1.pem').then((pem) {
          SecurityContext.defaultContext.setTrustedCertificatesBytes(pem.buffer.asUint8List());
        }).catchError((_) {/* schon bekannt */})
      : Future<void>.value();
  await Future.wait([certs, store.init()]);
  isLight = resolveLight();
  // Liste der zuletzt genutzten Quelle schon jetzt aus dem Cache lesen (im Hintergrund):
  // beim Öffnen ist sie sofort da statt nach einer Ladeanzeige
  final last = store.sources.where((s) => s.id == store.get('lastSource', '')).firstOrNull;
  if (last != null) {
    Repo.preload(last);
  } else if (store.get('lastMode', '') == 'iptv') {
    Repo.preload(iptvSource());
  }
  // Unabhängige Schritte gleichzeitig statt nacheinander: schnellerer Start
  unawaited(deleteUpdateFiles());
  await Future.wait<void>([
    Perf.init(),
    downloads.init(),
    Links.init(args),
    if (Platform.isAndroid)
      const MethodChannel('cinemamax/device')
          .invokeMethod<bool>('isTv')
          .then((v) => isAndroidTv = v ?? false)
          .catchError((_) => false),
    if (Platform.isAndroid) Engine.detectScreen(),
  ]);
  runApp(const App());
  if (mpvMissing != null) {
    WidgetsBinding.instance.addPostFrameCallback((_) => reportError(
        StateError(tr('Videowiedergabe nicht möglich: libmpv fehlt. Installieren mit: sudo apt install libmpv2')),
        StackTrace.current));
  }
}

class App extends StatefulWidget {
  const App({super.key});

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> with WidgetsBindingObserver {
  ThemeData? _theme;
  Color? _accent;
  bool? _themeLight;
  String _lang = lang;
  static bool _introShown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    store.addListener(_onStore);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    store.removeListener(_onStore);
    super.dispose();
  }

  // Gerät wechselt zwischen hell und dunkel (Einstellung „Wie das Gerät“)
  @override
  void didChangePlatformBrightness() => _onStore();

  /// Nur bei Akzentfarbe, Sprache oder Hell/Dunkel neu bauen, nicht bei jeder Store-Änderung.
  void _onStore() {
    final light = resolveLight();
    if (store.accent == _accent && lang == _lang && light == isLight) return;
    final all = lang != _lang || light != isLight;
    _lang = lang;
    isLight = light;
    setState(() {});
    // Texte und Farben stecken in jedem Widget: alles neu aufbauen, Navigation und Zustand bleiben erhalten
    if (all) {
      void mark(Element e) {
        e.markNeedsBuild();
        e.visitChildren(mark);
      }

      (context as Element).visitChildren(mark);
    }
  }

  ThemeData get theme {
    if (_accent == store.accent && _themeLight == isLight && _theme != null) return _theme!;
    _accent = store.accent;
    _themeLight = isLight;
    final scheme = ColorScheme.fromSeed(
      seedColor: _accent!,
      brightness: isLight ? Brightness.light : Brightness.dark,
    ).copyWith(primary: _accent, onPrimary: store.onAccent, surface: bg, onSurface: fg);
    // Fernbedienung: gewählter Knopf in Dialogen klar sichtbar (Hervorhebung ist sonst abgeschaltet)
    final ring = ButtonStyle(
      side: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.focused) ? BorderSide(color: fg, width: 2.5) : null),
    );
    return _theme = ThemeData(
      useMaterial3: true,
      focusColor: ink(.24),
      textButtonTheme: TextButtonThemeData(style: ring),
      filledButtonTheme: FilledButtonThemeData(style: ring),
      outlinedButtonTheme: OutlinedButtonThemeData(style: ring),
      iconButtonTheme: IconButtonThemeData(style: ring),
      colorScheme: scheme,
      // Seiten durchsichtig: darunter liegt der gemeinsame Hintergrund (MaterialApp.builder)
      scaffoldBackgroundColor: Colors.transparent,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: surface2,
        contentTextStyle: TextStyle(color: fg),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface2,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: _accent!, width: 2),
        ),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: FxPageTransitions(),
          TargetPlatform.linux: FxPageTransitions(),
          TargetPlatform.windows: FxPageTransitions(),
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = MaterialApp(
      title: 'CinemaMax',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: messengerKey,
      theme: theme,
      // Schlichter Hintergrund unter allen Seiten (Seiten selbst sind durchsichtig)
      // Statusleiste: dunkle Symbole auf hellem Hintergrund
      builder: (_, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: isLight ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light,
        child: FxReveal(child: ColoredBox(color: bg, child: child)),
      ),
      scrollBehavior: const MaterialScrollBehavior().copyWith(
        dragDevices: {PointerDeviceKind.touch, PointerDeviceKind.mouse, PointerDeviceKind.trackpad},
      ),
      // Startanimation nur beim ersten Aufbau
      // Startanimation (2,6 s) nur, wenn eingeschaltet: standardmäßig öffnet die App sofort
      home: store.get('intro', false) && !store.reduceMotion && !_introShown
          ? const SplashScreen()
          : firstScreen(),
    );
    _introShown = true;
    return app;
  }
}
