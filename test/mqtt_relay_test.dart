import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cinemamax/mqtt_relay.dart';
import 'package:cinemamax/tv_link.dart';
import 'package:flutter_test/flutter_test.dart';

/// Lokaler Mosquitto mit WebSocket-Listener; null, wenn nicht installiert.
Future<(Process, int)?> _broker() async {
  final mosquitto = ['/usr/sbin/mosquitto', '/usr/bin/mosquitto', '/opt/homebrew/sbin/mosquitto']
      .where((p) => File(p).existsSync())
      .firstOrNull;
  if (mosquitto == null) return null;
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = s.port;
  await s.close();
  final dir = Directory.systemTemp.createTempSync('mq');
  final conf = File('${dir.path}/m.conf')..writeAsStringSync('listener $port 127.0.0.1\nprotocol websockets\nallow_anonymous true\n');
  final p = await Process.start(mosquitto, ['-c', conf.path]);
  for (var i = 0; i < 50; i++) {
    try {
      (await Socket.connect('127.0.0.1', port)).destroy();
      return (p, port);
    } catch (_) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
  }
  p.kill();
  return null;
}

void main() {
  test('MQTT-Pakete: Länge über 127 Byte, Paket in Stücken, Thema und Inhalt', () {
    final payload = utf8.encode('ü' * 200);
    final pub = publishPacket('cinemamax/cmx-1', payload, id: 7);
    expect(pub[0], 0x32);
    expect(pub[1] & 128, 128); // Länge braucht zwei Bytes
    expect(parsePacket(pub.sublist(0, pub.length - 1)), isNull);
    final p = parsePacket([...pub, 0xD0, 0])!;
    expect(p.size, pub.length);
    final r = parsePublish(p)!;
    expect(r.topic, 'cinemamax/cmx-1');
    expect(utf8.decode(r.payload), 'ü' * 200);
    expect(parsePublish(parsePacket(publishPacket('t', [1, 2, 3]))!)!.payload, [1, 2, 3]);
    expect(connectPacket('cmx1').sublist(0, 2), [0x10, 16]);
  });

  group('Über echten Broker (lokaler Mosquitto)', () {
    Process? broker;
    var url = '';
    setUpAll(() async {
      final b = await _broker();
      if (b == null) return;
      broker = b.$1;
      url = 'ws://127.0.0.1:${b.$2}/mqtt';
      TvLink.useNtfy = false;
    });
    tearDownAll(() => broker?.kill());

    test('App an App: kommt an, doppelt gesendet nur einmal gemeldet', () async {
      if (broker == null) return markTestSkipped('mosquitto fehlt');
      // Zwei „Broker“ (gleicher Server, andere Adresse): dieselbe Nachricht kommt zweimal
      TvLink.brokers = [url, url.replaceFirst('127.0.0.1', 'localhost')];
      final tv = TvLink.random();
      final got = <Map<String, Object?>>[];
      final sub = tv.listen().listen(got.add);
      await Future.delayed(const Duration(milliseconds: 600)); // Abo steht
      await TvLink(tv.code).send({'k': 'server', 'url': 'http://h.tv'});
      await Future.delayed(const Duration(milliseconds: 600));
      await sub.cancel();
      expect(got, [
        {'k': 'server', 'url': 'http://h.tv'},
      ]);
    });

    test('Webseite (tvlink.js) an Fernseher und Rückmeldung zurück', () async {
      if (broker == null) return markTestSkipped('mosquitto fehlt');
      final node = ['/opt/node22/bin/node', '/usr/bin/node', '/usr/local/bin/node'].where((p) => File(p).existsSync()).firstOrNull;
      if (node == null) return markTestSkipped('node fehlt');
      TvLink.brokers = [url];
      final tv = TvLink.random();
      final received = Completer<Map<String, Object?>>();
      final sub = tv.listen().listen((m) async {
        if (m['k'] != 'server' || received.isCompleted) return;
        received.complete(m);
        await tv.send({'k': 'status', 'state': 'received'});
        await tv.send({'k': 'status', 'state': 'ok'});
      });
      await Future.delayed(const Duration(milliseconds: 600));
      final web = await Process.run(node, ['tool/tvlink_web.mjs', tv.code, url]);
      await sub.cancel();
      expect(await received.future.timeout(const Duration(seconds: 1)),
          {'k': 'server', 'type': 'xtream', 'url': 'http://h.tv:8080', 'name': 'Web', 'user': 'ü', 'pass': 'p#w', 'mac': ''});
      expect('${web.stdout}', contains('status ok'), reason: '${web.stdout}${web.stderr}');
      expect(web.exitCode, 0);
    });

    test('Broker nicht erreichbar: klarer Fehler statt Hängen', () async {
      if (broker == null) return markTestSkipped('mosquitto fehlt');
      TvLink.brokers = ['ws://127.0.0.1:1/mqtt'];
      await expectLater(TvLink.random().send({'k': 'x'}), throwsA(anything));
    });
  });
}
