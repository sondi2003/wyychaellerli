// Einmalige Bereinigung der Länder im gemeinsamen Katalog (CatalogWine, öffentliche Datenbank).
// Gleiche Regel wie normalizeCountry im n8n-Knoten „Detailhandel in CloudKit (Prod)“ (Docs/Katalog-Felder.md, 4.4):
// jede gängige Weinsprache -> deutscher Name, USA heisst „USA“. Einträge mit adminEdited = 1 bleiben unberührt.
//
// Aufruf (im Ordner Tools/wein_import, ck-prod.pem liegt daneben):
//   Trockenlauf:  CK_KEY_ID=<Production-Key-ID> node laender_bereinigen.js
//   Schreiben:    CK_KEY_ID=<Production-Key-ID> node laender_bereinigen.js --schreiben
//
// Liest die Kandidaten aus cloudkit_weine.json, fragt jeden Eintrag frisch in CloudKit ab und ändert nur das Feld
// country. Jede Änderung wird mit altem und neuem Wert in laender_bereinigt_<Zeit>.json festgehalten (zum Rückgängigmachen).
'use strict';
const crypto = require('crypto');
const fs = require('fs');
const https = require('https');
const path = require('path');

const DIR = __dirname;
const SCHREIBEN = process.argv.includes('--schreiben');
const KEY_ID = String(process.env.CK_KEY_ID || '').trim();
const BASE = '/database/1/iCloud.com.sondinetwork.weinkeller.app/production/public';
const BLOCK = 200;

// ===== Länderregel (identisch mit dem n8n-Knoten) =====
const LAND_SPRACHEN = ['de', 'en', 'fr', 'it', 'es', 'pt'];
const landFold = s => String(s || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '')
  .toLowerCase().replace(/ß/g, 'ss').replace(/[\s\u00a0]+/g, ' ').replace(/^[\s.,;:!?]+|[\s.,;:!?]+$/g, '');
const LAND_CODES = (() => {
  const map = new Map();
  const names = LAND_SPRACHEN.map(l => new Intl.DisplayNames([l], { type: 'region' }));
  for (let a = 65; a <= 90; a++) for (let b = 65; b <= 90; b++) {
    const code = String.fromCharCode(a, b);
    for (const n of names) {
      let name; try { name = n.of(code); } catch (e) { continue; }
      if (name && name !== code) map.set(landFold(name), code);
    }
  }
  const alias = {
    'usa': 'US', 'u.s.a': 'US', 'us': 'US', 'amerika': 'US', 'kalifornien': 'US', 'california': 'US',
    'napa': 'US', 'napa valley': 'US', 'uk': 'GB', 'england': 'GB', 'grossbritannien': 'GB',
    'great britain': 'GB', 'sudafrika': 'ZA', 'suedafrika': 'ZA', 'osterreich': 'AT', 'oesterreich': 'AT',
    'niederosterreich': 'AT', 'hellas': 'GR', 'moldawien': 'MD', 'tschechien': 'CZ',
    'elsass': 'FR', 'bordeaux': 'FR', 'burgund': 'FR', 'champagne': 'FR', 'suisse': 'CH',
    'toskana': 'IT', 'piemont': 'IT', 'sizilien': 'IT', 'venetien': 'IT', 'rioja': 'ES', 'barcelona': 'ES',
    'wallis': 'CH', 'waadt': 'CH', 'tessin': 'CH', 'south eastern australia': 'AU'
  };
  for (const [k, v] of Object.entries(alias)) map.set(k, v);
  return map;
})();
const LAND_DE = new Intl.DisplayNames(['de-CH'], { type: 'region' });
const LAND_SAMMEL = { 'europa': 'Europa', 'europe': 'Europa', 'european union': 'Europa',
  'verschiedene lander': 'Verschiedene Länder' };
const landName = code => code === 'US' ? 'USA' : LAND_DE.of(code).replace(/ß/g, 'ss');
const normalizeCountry = raw => {
  const original = String(raw || '').replace(/[\s\u00a0]+/g, ' ').trim();
  if (!original) return '';
  const key = landFold(original);
  if (LAND_SAMMEL[key]) return LAND_SAMMEL[key];
  if (LAND_CODES.has(key)) return landName(LAND_CODES.get(key));
  for (const teil of key.split(/[\/_,;()–-]+|\s\d+\s*$/).map(t => t.replace(/\d+/g, '').trim()).filter(Boolean)) {
    if (LAND_CODES.has(teil)) return landName(LAND_CODES.get(teil));
  }
  return original;
};
// =====================================================

const PEM = fs.readFileSync(path.join(DIR, 'ck-prod.pem'), 'utf8');

const ck = (subpath, payload) => new Promise((resolve, reject) => {
  const body = JSON.stringify(payload);
  const date = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
  const hash = crypto.createHash('sha256').update(body).digest('base64');
  const signature = crypto.createSign('sha256').update(`${date}:${hash}:${BASE}${subpath}`).sign(PEM, 'base64');
  const req = https.request('https://api.apple-cloudkit.com' + BASE + subpath, {
    method: 'POST',
    headers: { 'Content-Type': 'text/plain', 'X-Apple-CloudKit-Request-KeyID': KEY_ID,
      'X-Apple-CloudKit-Request-ISO8601Date': date, 'X-Apple-CloudKit-Request-SignatureV1': signature },
  }, res => {
    const chunks = [];
    res.on('data', c => chunks.push(c));
    res.on('end', () => {
      const text = Buffer.concat(chunks).toString('utf8');
      let parsed; try { parsed = JSON.parse(text); } catch (e) { return reject(new Error(`HTTP ${res.statusCode}: ${text.slice(0, 200)}`)); }
      if (res.statusCode >= 400 || parsed.serverErrorCode) return reject(new Error(`CloudKit ${res.statusCode}: ${parsed.serverErrorCode || ''} ${parsed.reason || ''}`));
      resolve(parsed);
    });
  });
  req.on('error', reject);
  req.end(body);
});

(async () => {
  if (!KEY_ID) throw new Error('CK_KEY_ID fehlt (Production-Key-ID aus der CloudKit-Konsole).');
  const exportDatei = path.join(DIR, 'cloudkit_weine.json');
  const wines = JSON.parse(fs.readFileSync(exportDatei, 'utf8')).wines;
  const kandidaten = wines.filter(w => normalizeCountry(w.country) !== String(w.country || ''));
  console.log(`${SCHREIBEN ? 'SCHREIBEN' : 'TROCKENLAUF'} – Export: ${wines.length} Einträge, Kandidaten: ${kandidaten.length}`);

  const aenderungen = [], uebersprungenAdmin = [], fehler = [];
  for (let i = 0; i < kandidaten.length; i += BLOCK) {
    const block = kandidaten.slice(i, i + BLOCK);
    const lookup = await ck('/records/lookup', { records: block.map(w => ({ recordName: w.recordName })),
      desiredKeys: ['country', 'adminEdited', 'name', 'producer'] });
    const ops = [];
    for (const r of lookup.records || []) {
      if (r.serverErrorCode) { fehler.push(`${r.recordName}: ${r.serverErrorCode}`); continue; }
      const alt = String(r.fields?.country?.value || '');
      const neu = normalizeCountry(alt);
      if (neu === alt) continue;
      const eintrag = { recordName: r.recordName, wein: `${r.fields?.producer?.value || ''} ${r.fields?.name?.value || ''}`.trim(), alt, neu };
      if (Number(r.fields?.adminEdited?.value || 0) === 1) { uebersprungenAdmin.push(eintrag); continue; }
      aenderungen.push(eintrag);
      ops.push({ operationType: 'update', record: { recordType: 'CatalogWine', recordName: r.recordName,
        recordChangeTag: r.recordChangeTag, fields: { country: { value: neu } } } });
    }
    if (SCHREIBEN && ops.length) {
      const res = await ck('/records/modify', { operations: ops, atomic: false });
      for (const r of res.records || []) if (r.serverErrorCode) fehler.push(`${r.recordName}: ${r.serverErrorCode} ${r.reason || ''}`);
    }
  }

  const zaehlen = list => Object.entries(list.reduce((m, e) => { const k = `${e.alt} -> ${e.neu}`; m[k] = (m[k] || 0) + 1; return m; }, {}))
    .sort((a, b) => b[1] - a[1]);
  console.log('\nÄnderungen' + (SCHREIBEN ? '' : ' (würden geschrieben)') + `: ${aenderungen.length}`);
  for (const [k, n] of zaehlen(aenderungen)) console.log(`  ${String(n).padStart(4)}  ${k}`);
  console.log(`\nÜbersprungen wegen adminEdited = 1: ${uebersprungenAdmin.length}`);
  for (const [k, n] of zaehlen(uebersprungenAdmin)) console.log(`  ${String(n).padStart(4)}  ${k}`);
  console.log(`\nFehler: ${fehler.length}`);
  for (const f of fehler.slice(0, 20)) console.log('  ' + f);

  if (SCHREIBEN) {
    const datei = path.join(DIR, `laender_bereinigt_${new Date().toISOString().replace(/[:.]/g, '-')}.json`);
    fs.writeFileSync(datei, JSON.stringify({ geschrieben: aenderungen, uebersprungenAdmin, fehler }, null, 2));
    console.log(`\nProtokoll: ${datei}`);
  }
})().catch(e => { console.error('Abbruch: ' + e.message); process.exit(1); });
