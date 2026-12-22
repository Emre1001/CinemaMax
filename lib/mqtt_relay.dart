import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Kleinster MQTT-3.1.1-Client über WebSocket, nur was „An Fernseher senden“ braucht: verbinden,
/// ein Thema abonnieren, Text veröffentlichen. Gleiches Verfahren in docs/tv/tvlink.js (Webseite).
///
/// Warum MQTT: ntfy.sh nimmt seit Ende 2026 keine Nachrichten mehr aus Webseiten an (HTTP 403
/// „blocked“ bei jedem Origin-Header). Öffentliche MQTT-Broker erlauben das Senden aus dem Browser.
/// Die Nachrichten sind Ende-zu-Ende verschlüsselt (siehe TvLink), der Broker sieht nur Chiffretext.
class MqttRelay {
  static const _timeout = Duration(seconds: 12);

  /// Text mit QoS 1 veröffentlichen: kehrt erst zurück, wenn der Broker ihn bestätigt hat.
  static Future<void> publish(String url, String topic, String text) async {
    final c = await _Conn.open(url);
    try {
      await c.publish(topic, utf8.encode(text)).timeout(_timeout);
    } finally {
      c.close();
    }
  }

  /// Texte auf [topic] ab jetzt; verbindet bei Abbrüchen neu. Abbestellen beendet die Verbindung.
  static Stream<String> subscribe(String url, String topic) {
    late StreamController<String> out;
    _Conn? conn;
    var stopped = false;

    Future<void> run() async {
      while (!stopped) {
        try {
          final c = conn = await _Conn.open(url, onPublish: (t, payload) {
            if (t == topic && !stopped) out.add(utf8.decode(payload, allowMalformed: true));
          });
          if (stopped) break;
          await c.subscribe(topic).timeout(_timeout);
          await c.done;
        } catch (_) {/* Netz weg oder Broker nicht erreichbar: gleich neu versuchen */}
        conn?.close();
        if (!stopped) await Future.delayed(const Duration(seconds: 3));
      }
    }

    out = StreamController(
      onListen: run,
      onCancel: () {
        stopped = true;
        conn?.close();
      },
    );
    return out.stream;
  }
}

/// Eine Verbindung zum Broker.
class _Conn {
  final WebSocket _ws;
  final void Function(String topic, List<int> payload)? onPublish;
  final _connack = Completer<void>();
  final _acks = <int, Completer<void>>{};
  final _done = Completer<void>();
  final _buf = BytesBuilder(copy: false);
  Timer? _ping;
  int _id = 0;

  _Conn(this._ws, this.onPublish);

  Future<void> get done => _done.future;

  static Future<_Conn> open(String url, {void Function(String, List<int>)? onPublish}) async {
    final ws = await WebSocket.connect(url, protocols: const ['mqtt']).timeout(MqttRelay._timeout);
    final c = _Conn(ws, onPublish);
    ws.listen(c._onData, onDone: c._closed, onError: (_) => c._closed(), cancelOnError: true);
    ws.add(connectPacket(_clientId()));
    try {
      await c._connack.future.timeout(MqttRelay._timeout);
    } catch (_) {
      c.close();
      rethrow;
    }
    // Keep-alive 60 s: alle 30 s ein Ping, sonst trennt der Broker
    c._ping = Timer.periodic(const Duration(seconds: 30), (_) => c._send(const [0xC0, 0]));
    return c;
  }

  static String _clientId() {
    final r = Random.secure();
    return 'cmx${[for (var i = 0; i < 8; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join()}';
  }

  void _send(List<int> packet) {
    try {
      _ws.add(packet);
    } catch (_) {/* schon geschlossen */}
  }

  int _nextId() => _id = _id % 65535 + 1;

  Future<void> subscribe(String topic) {
    final id = _nextId();
    final ack = _acks[id] = Completer<void>();
    _send(subscribePacket(id, topic));
    return ack.future;
  }

  Future<void> publish(String topic, List<int> payload) {
    final id = _nextId();
    final ack = _acks[id] = Completer<void>();
    _send(publishPacket(topic, payload, id: id));
    return ack.future;
  }

  void _onData(dynamic data) {
    _buf.add(data is String ? utf8.encode(data) : data as List<int>);
    var bytes = _buf.takeBytes();
    while (true) {
      final p = parsePacket(bytes);
      if (p == null) break;
      _handle(p);
      bytes = bytes.sublist(p.size);
    }
    _buf.add(bytes);
  }

  void _handle(MqttPacket p) {
    switch (p.type) {
      case 2: // CONNACK
        if (_connack.isCompleted) return;
        p.body.length >= 2 && p.body[1] == 0
            ? _connack.complete()
            : _connack.completeError(StateError('MQTT: Verbindung abgelehnt (${p.body.length >= 2 ? p.body[1] : '?'})'));
      case 3: // PUBLISH
        final pub = parsePublish(p);
        if (pub != null) onPublish?.call(pub.topic, pub.payload);
      case 4 || 9: // PUBACK, SUBACK
        if (p.body.length >= 2) _acks.remove((p.body[0] << 8) | p.body[1])?.complete();
    }
  }

  void _closed() {
    _ping?.cancel();
    if (!_connack.isCompleted) _connack.completeError(StateError('MQTT: Verbindung getrennt'));
    for (final a in _acks.values) {
      if (!a.isCompleted) a.completeError(StateError('MQTT: Verbindung getrennt'));
    }
    _acks.clear();
    if (!_done.isCompleted) _done.complete();
  }

  void close() {
    _ping?.cancel();
    if (_ws.readyState == WebSocket.open) _send(const [0xE0, 0]); // DISCONNECT
    _ws.close().catchError((_) {});
    _closed();
  }
}

// ---------------- Pakete (MQTT 3.1.1) ----------------

typedef MqttPacket = ({int type, int flags, Uint8List body, int size});

List<int> _remaining(int n) {
  final out = <int>[];
  do {
    var b = n % 128;
    n ~/= 128;
    if (n > 0) b |= 128;
    out.add(b);
  } while (n > 0);
  return out;
}

List<int> _string(String s) {
  final b = utf8.encode(s);
  return [b.length >> 8, b.length & 255, ...b];
}

List<int> _packet(int header, List<int> body) => [header, ..._remaining(body.length), ...body];

/// CONNECT: Protokoll „MQTT“ Stufe 4, saubere Sitzung, Keep-alive 60 s.
List<int> connectPacket(String clientId) => _packet(0x10, [..._string('MQTT'), 4, 0x02, 0, 60, ..._string(clientId)]);

/// SUBSCRIBE mit QoS 0.
List<int> subscribePacket(int id, String topic) => _packet(0x82, [id >> 8, id & 255, ..._string(topic), 0]);

/// PUBLISH: mit [id] QoS 1 (Broker bestätigt mit PUBACK), sonst QoS 0.
List<int> publishPacket(String topic, List<int> payload, {int? id}) =>
    _packet(id == null ? 0x30 : 0x32, [..._string(topic), if (id != null) ...[id >> 8, id & 255], ...payload]);

/// Erstes vollständiges Paket in [b], null = noch nicht alles da.
MqttPacket? parsePacket(List<int> b) {
  if (b.length < 2) return null;
  var len = 0, mul = 1, i = 1;
  while (true) {
    if (i >= b.length || i > 4) return null;
    final x = b[i++];
    len += (x & 127) * mul;
    mul *= 128;
    if (x & 128 == 0) break;
  }
  if (b.length < i + len) return null;
  return (type: b[0] >> 4, flags: b[0] & 15, body: Uint8List.fromList(b.sublist(i, i + len)), size: i + len);
}

/// Thema und Inhalt eines PUBLISH-Pakets.
({String topic, List<int> payload})? parsePublish(MqttPacket p) {
  final b = p.body;
  if (b.length < 2) return null;
  final tl = (b[0] << 8) | b[1];
  var o = 2 + tl;
  if (b.length < o) return null;
  if ((p.flags >> 1) & 3 > 0) o += 2; // Paket-ID bei QoS 1/2
  if (b.length < o) return null;
  return (topic: utf8.decode(b.sublist(2, 2 + tl), allowMalformed: true), payload: b.sublist(o));
}
