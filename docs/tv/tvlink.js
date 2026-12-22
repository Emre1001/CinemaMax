// CinemaMax „An Fernseher senden“: gleiches Verfahren wie lib/tv_link.dart.
// Schlüssel = HMAC-SHA256(Code, Zweck), Verschlüsselung = HMAC-SHA256 als Zähler-Schlüsselstrom,
// Echtheit = HMAC-SHA256 über Nonce + Chiffretext. Die Vermittler sehen nur Chiffretext.
//
// Senden geht über öffentliche MQTT-Broker (WebSocket): ntfy.sh nimmt seit Ende 2026 keine Nachrichten
// mehr aus Webseiten an (HTTP 403 „blocked“). Empfangen (Rückmeldung vom Fernseher) über beide:
// ältere App-Versionen antworten nur über ntfy.sh.

export const RELAY = 'https://ntfy.sh';
/** Gleiche Liste wie TvLink.brokers in lib/tv_link.dart. */
export const BROKERS = ['wss://broker.hivemq.com:8884/mqtt', 'wss://broker.emqx.io:8084/mqtt'];
const ALPHABET = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
const enc = new TextEncoder();
const subtle = globalThis.crypto.subtle;

/** „k7m2q-9xr4t“ → „K7M2Q9XR4T“, Verwechsler O/I/L/U korrigiert; null = ungültig. */
export function normalize(input) {
  const c = String(input).toUpperCase().replace(/[^0-9A-Z]/g, '')
    .replace(/O/g, '0').replace(/[IL]/g, '1').replace(/U/g, 'V');
  return c.length === 10 && [...c].every((x) => ALPHABET.includes(x)) ? c : null;
}

const hmacKey = (raw) => subtle.importKey('raw', raw, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
const hmac = async (key, data) => new Uint8Array(await subtle.sign('HMAC', key, data));
const b64 = (u8) => btoa(String.fromCharCode(...u8));
const unb64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
const concat = (...parts) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
};

// ---------------- MQTT 3.1.1 über WebSocket (gleich wie lib/mqtt_relay.dart) ----------------

const TIMEOUT = 12000;
const remaining = (n) => { const out = []; do { let b = n % 128; n = Math.floor(n / 128); if (n > 0) b |= 128; out.push(b); } while (n > 0); return out; };
const str = (s) => { const b = enc.encode(s); return [b.length >> 8, b.length & 255, ...b]; };
const packet = (header, body) => new Uint8Array([header, ...remaining(body.length), ...body]);
const clientId = () => 'cmx' + [...globalThis.crypto.getRandomValues(new Uint8Array(8))].map((b) => b.toString(16).padStart(2, '0')).join('');

/** Erstes vollständiges Paket in b, null = noch nicht alles da. */
function parsePacket(b) {
  if (b.length < 2) return null;
  let len = 0, mul = 1, i = 1;
  for (;;) {
    if (i >= b.length || i > 4) return null;
    const x = b[i++];
    len += (x & 127) * mul; mul *= 128;
    if (!(x & 128)) break;
  }
  if (b.length < i + len) return null;
  return { type: b[0] >> 4, flags: b[0] & 15, body: b.subarray(i, i + len), size: i + len };
}

/** Verbindung zum Broker; onPublish(topic, text) für abonnierte Nachrichten, onClose bei Abbruch. */
function mqttConnect(url, onPublish, onClose) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(url, 'mqtt');
    ws.binaryType = 'arraybuffer';
    let buf = new Uint8Array(0), ready = false, ping = null, id = 0;
    const acks = new Map();
    const send = (p) => { try { ws.send(p); } catch { /* schon zu */ } };
    const fail = (why) => {
      clearInterval(ping); clearTimeout(timer);
      for (const a of acks.values()) a.reject(new Error(why));
      acks.clear();
      if (!ready) reject(new Error(why)); else onClose?.();
      ready = false;
    };
    const timer = setTimeout(() => { fail('MQTT: Zeitüberschreitung'); try { ws.close(); } catch { /* */ } }, TIMEOUT);
    const waitAck = (packetId) => new Promise((res, rej) => {
      acks.set(packetId, { resolve: res, reject: rej });
      setTimeout(() => { if (acks.delete(packetId)) rej(new Error('MQTT: keine Bestätigung')); }, TIMEOUT);
    });
    const api = {
      subscribe(topic) { id = id % 65535 + 1; send(packet(0x82, [id >> 8, id & 255, ...str(topic), 0])); return waitAck(id); },
      publish(topic, text) {
        id = id % 65535 + 1;
        send(packet(0x32, [...str(topic), id >> 8, id & 255, ...enc.encode(text)]));
        return waitAck(id);
      },
      close() { clearInterval(ping); ready = false; send(new Uint8Array([0xe0, 0])); try { ws.close(); } catch { /* */ } },
    };
    ws.onopen = () => send(packet(0x10, [...str('MQTT'), 4, 0x02, 0, 60, ...str(clientId())]));
    ws.onmessage = (e) => {
      buf = concat(buf, new Uint8Array(e.data));
      for (let p; (p = parsePacket(buf)); buf = buf.subarray(p.size)) {
        if (p.type === 2) { // CONNACK
          if (p.body[1] !== 0) { fail('MQTT: Verbindung abgelehnt (' + p.body[1] + ')'); ws.close(); return; }
          ready = true; clearTimeout(timer);
          ping = setInterval(() => send(new Uint8Array([0xc0, 0])), 30000);
          resolve(api);
        } else if (p.type === 3) { // PUBLISH
          const b = p.body, tl = (b[0] << 8) | b[1];
          const off = 2 + tl + (((p.flags >> 1) & 3) > 0 ? 2 : 0);
          onPublish?.(new TextDecoder().decode(b.subarray(2, 2 + tl)), new TextDecoder().decode(b.subarray(off)));
        } else if (p.type === 4 || p.type === 9) { // PUBACK, SUBACK
          const a = acks.get((p.body[0] << 8) | p.body[1]);
          if (a) { acks.delete((p.body[0] << 8) | p.body[1]); a.resolve(); }
        }
      }
    };
    ws.onerror = () => fail('MQTT: keine Verbindung');
    ws.onclose = () => fail('MQTT: Verbindung getrennt');
  });
}

/** Text veröffentlichen; erfüllt, sobald der Broker ihn bestätigt hat (QoS 1). */
async function mqttPublish(url, topic, text) {
  const c = await mqttConnect(url);
  try { await c.publish(topic, text); } finally { c.close(); }
}

/** Abonnieren mit Neuverbindung; gibt { ready, stop } zurück. ready: erstes Abo steht. */
function mqttSubscribe(url, topic, onText) {
  let stopped = false, conn = null, readyResolve;
  const ready = new Promise((r) => { readyResolve = r; });
  (async () => {
    while (!stopped) {
      try {
        let closed;
        const gone = new Promise((r) => { closed = r; });
        conn = await mqttConnect(url, (t, text) => { if (t === topic && !stopped) onText(text); }, () => closed());
        if (stopped) break;
        await conn.subscribe(topic);
        readyResolve();
        await gone;
      } catch { /* Broker nicht erreichbar: gleich neu versuchen */ }
      conn?.close();
      if (!stopped) await new Promise((r) => setTimeout(r, 3000));
    }
  })();
  return { ready, stop() { stopped = true; conn?.close(); } };
}

export async function link(code, { brokers = BROKERS, ntfy = true } = {}) {
  const root = await hmacKey(enc.encode(code));
  const derive = (purpose) => hmac(root, enc.encode('cinemamax-link-v1/' + purpose));
  const [topicRaw, encRaw, macRaw] = await Promise.all([derive('topic'), derive('enc'), derive('mac')]);
  const encKey = await hmacKey(encRaw), macKey = await hmacKey(macRaw);
  const topic = 'cmx-' + [...topicRaw].map((b) => b.toString(16).padStart(2, '0')).join('').slice(0, 32);
  const mqttTopic = 'cinemamax/' + topic;

  async function stream(nonce, length) {
    const out = new Uint8Array(length + 32);
    for (let i = 0, o = 0; o < length; i++, o += 32) {
      const ctr = new Uint8Array([(i >>> 24) & 255, (i >>> 16) & 255, (i >>> 8) & 255, i & 255]);
      out.set(await hmac(encKey, concat(nonce, ctr)), o);
    }
    return out.subarray(0, length);
  }

  async function seal(message) {
    const nonce = globalThis.crypto.getRandomValues(new Uint8Array(16));
    const plain = enc.encode(JSON.stringify(message));
    const ks = await stream(nonce, plain.length);
    const c = plain.map((b, i) => b ^ ks[i]);
    const tag = await hmac(macKey, concat(nonce, c));
    return JSON.stringify({ v: 1, n: b64(nonce), c: b64(c), t: b64(tag) });
  }

  async function open(body) {
    try {
      const j = JSON.parse(body);
      if (j.v !== 1) return null;
      const nonce = unb64(j.n), c = unb64(j.c), tag = unb64(j.t);
      const want = await hmac(macKey, concat(nonce, c));
      let diff = tag.length ^ want.length;
      for (let i = 0; i < want.length && i < tag.length; i++) diff |= tag[i] ^ want[i];
      if (diff) return null;
      const ks = await stream(nonce, c.length);
      return JSON.parse(new TextDecoder().decode(c.map((b, i) => b ^ ks[i])));
    } catch { return null; }
  }

  /** Über alle Broker senden; Fehler nur, wenn keiner die Nachricht bestätigt hat. */
  async function send(message) {
    const body = await seal(message);
    // Fertig, sobald ein Broker bestätigt hat; die übrigen laufen im Hintergrund weiter
    try {
      await Promise.any(brokers.map((b) => mqttPublish(b, mqttTopic, body)));
    } catch (e) {
      throw e.errors?.[0] ?? new Error('Kein Vermittler erreichbar');
    }
  }

  /**
   * Ruft onMessage für jede entschlüsselte Nachricht ab jetzt (von allen Vermittlern, jede nur einmal).
   * Gibt eine Stopp-Funktion zurück; deren ready erfüllt sich, sobald ein Broker-Abo steht.
   */
  function listen(onMessage) {
    const seen = new Set();
    const handle = async (body) => {
      const m = await open(body);
      if (!m) return;
      const nonce = JSON.parse(body).n;
      if (seen.has(nonce)) return;
      seen.add(nonce);
      onMessage(m);
    };
    const subs = brokers.map((b) => mqttSubscribe(b, mqttTopic, handle));
    let es = null;
    if (ntfy && typeof EventSource !== 'undefined') {
      const since = Math.floor(Date.now() / 1000) - 5;
      es = new EventSource(`${RELAY}/${topic}/sse?since=${since}`);
      es.onmessage = (e) => {
        try { handle(JSON.parse(e.data).message); } catch { /* Keepalive o. ä. */ }
      };
    }
    const stop = () => { es?.close(); subs.forEach((s) => s.stop()); };
    stop.ready = subs.length ? Promise.any(subs.map((s) => s.ready)) : Promise.resolve();
    return stop;
  }

  return { code, topic, mqttTopic, seal, open, send, listen };
}
