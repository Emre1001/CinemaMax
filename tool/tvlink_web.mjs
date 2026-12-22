// Test-Hilfe: sendet wie die Webseite (docs/tv/tvlink.js) Serverdaten an einen Fernseher und wartet auf
// dessen Rückmeldung. Aufruf: node tool/tvlink_web.mjs <CODE> <broker-url> [<broker-url> …]
// Ausgabe: je Rückmeldung eine Zeile „status <state>“; Ende mit Code 0 nach „ok“, sonst 1.
import { link } from '../docs/tv/tvlink.js';

const [code, ...brokers] = process.argv.slice(2);
const l = await link(code, { brokers, ntfy: false });
const done = new Promise((resolve) => {
  const stop = l.listen((m) => {
    if (m.k !== 'status') return;
    console.log('status ' + m.state);
    if (m.state === 'ok') { stop(); resolve(0); }
  });
  stop.ready.then(() => l.send({ k: 'server', type: 'xtream', url: 'http://h.tv:8080', name: 'Web', user: 'ü', pass: 'p#w', mac: '' }))
    .then(() => console.log('sent'))
    .catch((e) => { console.log('error ' + e.message); resolve(1); });
});
const timeout = new Promise((r) => setTimeout(() => r(1), 15000));
process.exit(await Promise.race([done, timeout]));
