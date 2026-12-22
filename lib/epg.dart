import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'playback.dart';
import 'repo.dart';

final epg = EpgStore();

class Prog {
  final DateTime start, stop;
  final String title;
  final String? desc;
  const Prog(this.start, this.stop, this.title, this.desc);

  bool get isNow {
    final n = DateTime.now();
    return !start.isAfter(n) && stop.isAfter(n);
  }

  bool get isPast => !stop.isAfter(DateTime.now());
  double get progress {
    final total = stop.difference(start).inSeconds;
    return total <= 0 ? 0 : (DateTime.now().difference(start).inSeconds / total).clamp(0, 1);
  }

  List toJson() => [start.millisecondsSinceEpoch, stop.millisecondsSinceEpoch, title, desc];
  factory Prog.fromJson(List j) => Prog(DateTime.fromMillisecondsSinceEpoch(j[0]),
      DateTime.fromMillisecondsSinceEpoch(j[1]), j[2] as String, j[3] as String?);
}

/// Programmführer je Quelle: XMLTV laden, auf die Sender der Playlist filtern, 12 h zwischenspeichern.
class EpgStore extends ChangeNotifier {
  final _data = <String, Map<String, List<Prog>>>{}; // Quelle -> Sender-ID (klein) -> Sendungen
  final _loading = <String, Future<void>>{};
  final errors = <String, String>{};

  bool has(Source s) => _data[s.id]?.isNotEmpty == true;
  bool loading(Source s) => _loading.containsKey(s.id);

  List<Prog> of(Source s, String? id) => id == null ? const [] : _data[s.id]?[id.toLowerCase()] ?? const [];

  Prog? now(Source s, String? id) => nowIn(of(s, id));

  Prog? next(Source s, String? id) {
    final l = of(s, id), i = _firstAfter(l, DateTime.now());
    return i < l.length ? l[i] : null;
  }

  /// Laufende Sendung einer nach Beginn sortierten Liste. Halbierende Suche: Rückschau-Sender haben über
  /// 500 Einträge, und jede sichtbare Kachel fragt bei jedem Neuaufbau.
  static Prog? nowIn(List<Prog> l) {
    final n = DateTime.now();
    // Sendungen können sich leicht überschneiden: die letzten begonnenen ansehen
    for (var i = _firstAfter(l, n) - 1, k = 0; i >= 0 && k < 4; i--, k++) {
      if (l[i].stop.isAfter(n)) return l[i];
    }
    return null;
  }

  /// Index der ersten Sendung, die nach [t] beginnt.
  static int _firstAfter(List<Prog> l, DateTime t) {
    var lo = 0, hi = l.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      l[mid].start.isAfter(t) ? hi = mid : lo = mid + 1;
    }
    return lo;
  }

  /// Andere EPG-Adresse eingetragen: alten Programmführer (Speicher und Datei) verwerfen.
  Future<void> forget(Source s) async {
    _data.remove(s.id);
    errors.remove(s.id);
    final f = File('${(await getApplicationSupportDirectory()).path}/epg_${s.id}.json');
    if (await f.exists()) await f.delete();
    notifyListeners();
  }

  Future<void> ensure(Source s, Library lib, {bool force = false}) {
    if (lib.epgUrl == null) return Future.value();
    if (!force && _data.containsKey(s.id)) return Future.value();
    return _loading[s.id] ??= _load(s, lib, force).whenComplete(() {
      _loading.remove(s.id);
      notifyListeners();
    });
  }

  /// Programmführer gilt 24 h (enthält 36 h im Voraus): XMLTV-Dateien sind oft 50–200 MB groß.
  static const _maxAge = Duration(hours: 24);

  Future<void> _load(Source s, Library lib, bool force) async {
    final dir = await getApplicationSupportDirectory();
    final cache = File('${dir.path}/epg_${s.id}.json');
    DateTime? cachedAt;
    if (await cache.exists()) {
      cachedAt = await cache.lastModified();
      if (!force) {
        try {
          // Sofort anzeigen, auch wenn er älter ist; aktualisiert wird danach im Hintergrund
          _data[s.id] = await compute(_readCache, cache.path);
          if (DateTime.now().difference(cachedAt) < _maxAge) return;
          notifyListeners();
        } catch (_) {/* neu laden */}
      }
    }
    // Rückschau-Sender behalten mehr Vergangenheit (für Catch-up)
    final keep = <String, int>{
      for (final m in lib.of(Kind.live))
        if (m.epgId != null) m.epgId!.toLowerCase(): m.archive > 0 ? m.archive * 24 : 3,
    };
    if (keep.isEmpty) return;
    final tmp = File('${dir.path}/epg_${s.id}.download');
    try {
      final client = Repo.iptvClient();
      try {
        // Kodi-Header am EPG-Link erlaubt; Server, die nie antworten, blockieren sonst den Programmführer
        final (url, headers) = Engine.splitHeaders(lib.epgUrl!, Repo.headers);
        // Unveränderte Datei nicht erneut herunterladen (304): spart dem Server bis zu 200 MB
        final req = http.Request('GET', Uri.parse(url))..headers.addAll(headers);
        if (cachedAt != null && _data[s.id]?.isNotEmpty == true) req.headers['If-Modified-Since'] = HttpDate.format(cachedAt);
        final res = await client.send(req).timeout(const Duration(seconds: 60));
        if (res.statusCode == 304) {
          await cache.setLastModified(DateTime.now());
          errors.remove(s.id);
          return;
        }
        if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
        await res.stream.pipe(tmp.openWrite()); // auf Platte streamen statt ins RAM
      } finally {
        client.close();
      }
      final parsed = await compute(_parseFile, (tmp.path, keep));
      _data[s.id] = parsed;
      await compute(_writeCache, (cache.path, parsed));
      errors.remove(s.id);
    } catch (e) {
      errors[s.id] = '$e';
      // Älteren Programmführer behalten, statt ihn bei einem Netzfehler wegzuwerfen
      _data.putIfAbsent(s.id, () => {});
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }
}

Future<Map<String, List<Prog>>> _readCache(String path) async => _decode(await File(path).readAsString());

/// Erst in eine Hilfsdatei, dann umbenennen: nie ein halb geschriebener Programmführer.
Future<void> _writeCache((String, Map<String, List<Prog>>) a) async {
  final tmp = File('${a.$1}.tmp');
  await tmp.writeAsString(_encode(a.$2), flush: true);
  await tmp.rename(a.$1);
}

String _encode(Map<String, List<Prog>> d) => jsonEncode({for (final e in d.entries) e.key: e.value});

Map<String, List<Prog>> _decode(String s) => {
      for (final e in (jsonDecode(s) as Map).entries) e.key as String: [for (final p in e.value) Prog.fromJson(p)],
    };

final _progRe = RegExp(r'<programme\b([^>]*)>([\s\S]*?)</programme>');
final _attrRe = RegExp(r'''(\w+)=(?:"([^"]*)"|'([^']*)')''');
final _titleRe = RegExp(r'<title[^>]*>([\s\S]*?)</title>');
final _descRe = RegExp(r'<desc[^>]*>([\s\S]*?)</desc>');

final _timeRe = RegExp(r'^(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)?\s*([+-]\d{4})?');

/// "20261016203000 +0200" -> DateTime (lokal).
DateTime? xmltvTime(String s) {
  final m = _timeRe.firstMatch(s.trim());
  if (m == null) return null;
  var t = DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!),
      int.parse(m[6] ?? '0'));
  final off = m[7];
  if (off != null) {
    final mins = int.parse(off.substring(1, 3)) * 60 + int.parse(off.substring(3));
    t = t.subtract(Duration(minutes: off.startsWith('-') ? -mins : mins));
  }
  return t.toLocal();
}

String _unescape(String s) => s
    .replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '')
    // Zeichen als Zahl: &#228; &#xE4;
    .replaceAllMapped(RegExp(r'&#(x?)([0-9a-fA-F]+);'), (m) {
      final c = int.tryParse(m[2]!, radix: m[1]!.isEmpty ? 10 : 16);
      return c == null || c > 0x10FFFF ? m[0]! : String.fromCharCode(c);
    })
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&#39;', "'")
    .replaceAll('&amp;', '&')
    .trim();

/// Liest XMLTV (auch .gz) blockweise. [keep]: Sender-ID -> wie viele Stunden Vergangenheit behalten.
Future<Map<String, List<Prog>>> _parseFile((String, Map<String, int>) a) async {
  final (path, keep) = a;
  final f = File(path);
  final head = await f.openRead(0, 2).first;
  Stream<List<int>> bytes = f.openRead();
  if (head.length == 2 && head[0] == 0x1f && head[1] == 0x8b) bytes = bytes.transform(gzip.decoder);
  final out = <String, List<Prog>>{};
  final now = DateTime.now();
  final maxFuture = now.add(const Duration(hours: 36));
  var buf = StringBuffer();
  await for (final chunk in bytes.transform(const Utf8Decoder(allowMalformed: true))) {
    buf.write(chunk);
    var s = buf.toString();
    final end = s.lastIndexOf('</programme>');
    if (end < 0) {
      if (s.length > 4 << 20) buf = StringBuffer(s.substring(s.length - 65536)); // kein Programm: Rest verwerfen
      continue;
    }
    parseProgrammes(s.substring(0, end + 12), keep, now, maxFuture, out);
    buf = StringBuffer(s.substring(end + 12));
  }
  for (final l in out.values) {
    l.sort((a, b) => a.start.compareTo(b.start));
  }
  return out;
}

@visibleForTesting
void parseProgrammes(String s, Map<String, int> keep, DateTime now, DateTime maxFuture, Map<String, List<Prog>> out) {
  for (final m in _progRe.allMatches(s)) {
    final attrs = {for (final a in _attrRe.allMatches(m[1]!)) a[1]!: a[2] ?? a[3]!};
    final ch = attrs['channel']?.toLowerCase();
    final hours = ch == null ? null : keep[ch];
    if (hours == null) continue;
    final start = xmltvTime(attrs['start'] ?? ''), stop = xmltvTime(attrs['stop'] ?? '');
    if (start == null || stop == null) continue;
    if (stop.isBefore(now.subtract(Duration(hours: hours))) || start.isAfter(maxFuture)) continue;
    final title = _titleRe.firstMatch(m[2]!)?[1];
    if (title == null) continue;
    final desc = _descRe.firstMatch(m[2]!)?[1];
    (out[ch!] ??= []).add(Prog(start, stop, _unescape(title), desc == null ? null : _unescape(desc)));
  }
}
