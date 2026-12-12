"""Duplikat-Abgleich für Händler ohne Produzent (LANDI, Schuler).

Ablauf:  fetch_<händler>.py  ->  dedupe_<händler>.py  ->  (Vorschau prüfen)  ->  dedupe_<händler>.py  ->  merge_catalog.py

Weder LANDI noch Schuler nennen den Produzenten (LANDI auch keinen Jahrgang). Ein gleicher
Name heisst deshalb noch nicht gleicher Wein («Pinot Noir» bei LANDI ist nicht der «Pinot
Noir» eines Winzers), und der Schlüssel des Katalogs (Produzent, Name, Jahrgang) trifft einen
Wein, der mit Produzent im Katalog steht, nie. Darum:

- vorhanden: nur, was das Abrufskript eindeutig gefunden hat (gleiche Artikelnummer des
             Händlers oder exakt gleicher Eintrag im Katalog)
- unsicher:  ähnlicher Name -> landet in der Vorschau, du entscheidest
- neu:       nichts Ähnliches gefunden

Verglichen wird mit dem ganzen Katalog (cloudkit_weine.json) und den neuen Weinen der übrigen
Händler aus demselben Lauf. Kennen beide Seiten den Jahrgang und weicht er ab, ist es ein
anderer Katalogeintrag und kein Kandidat.

Die Entscheide aus der Vorschau («Entscheide herunterladen») gehören als
<händler>_entscheide.json in den Import-Ordner (Server: /root/wein_import) und werden beim
nächsten Lauf übernommen. Unentschiedene unsichere Weine werden NICHT importiert; sie
bleiben offen, bis du entschieden hast.

Zum Testen ausserhalb des Servers: WEIN_IMPORT_DIR=/anderer/ordner

Strichcodes werden hier nicht importiert (zu unsicher ohne Produzent); sie kommen später über
die Ergänzungen der Nutzer in der App.
"""
import html
import json
import os
import re
import unicodedata
from collections import defaultdict
from rapidfuzz import fuzz

import preise

BASE = os.environ.get("WEIN_IMPORT_DIR", "/root/wein_import")
KEEP_BARCODES = False

# Je Händler: angezeigter Name und die Händler, deren neue Weine als Kandidaten zählen.
# LANDI läuft vor Volg, DiVino, Weinmeister und Schuler und vergleicht deshalb nur mit den
# vier, die vor ihm frisch abgerufen sind; Schuler läuft zuletzt und sieht alle.
RETAILERS = {
    "landi": ("LANDI", ("migros", "denner", "aldi", "lidl")),
    "schuler": ("Schuler", ("migros", "denner", "aldi", "lidl", "landi", "volg", "divino", "weinmeister")),
}

# Wörter, die nichts über die Identität eines Weins sagen. Zusätzlich zu den Füllwörtern der
# Händler-Skripte: Kantonskürzel («Fendant VS») und Herkunftsangaben.
FILLERS = {
    "wein", "vin", "vino", "wine", "wines", "rouge", "rosso", "rotwein",
    "blanc", "bianco", "weisswein", "sparkling", "schaumwein",
    "dry", "trocken", "extra", "cru", "classe", "classico", "superiore",
    "premier", "1er", "aoc", "aop", "doc", "docg", "igp", "igt", "do", "doca",
    "vdp", "gg", "grosses", "gewachs", "chateau", "domaine", "weingut",
    "cantina", "cantine", "bodega", "bodegas", "tenuta", "azienda", "agricola",
    "cave", "caves", "maison", "winery", "estate", "vineyard", "vineyards",
    "family", "brothers", "sohne", "erben", "the", "les", "des", "del",
    "della", "di", "da", "de", "du", "la", "le", "el", "il", "von", "und", "et", "y",
    "landi", "schuler", "vs", "gr", "vd", "ge", "ne", "ti", "sh", "zh", "ag", "tg", "bl", "lu", "sg",
    "valais", "wallis", "cl",
}
REVIEW_THRESHOLD = 88          # ähnlich genug, um es dir zu zeigen
MAX_CANDIDATES = 4


def strip_accents(s):
    s = unicodedata.normalize("NFD", s or "")
    return "".join(c for c in s if unicodedata.category(c) != "Mn").lower().replace("ß", "ss")


def tokens(text):
    clean = strip_accents(text)
    clean = re.sub(r"\b(19|20)\d{2}\b", " ", clean)
    clean = re.sub(r"\b\d+[\.,]?\d*\s*(cl|ml|l)\b", " ", clean)
    words = re.findall(r"[a-z0-9]{2,}", clean)
    core = [w for w in words if w not in FILLERS and not w.isdigit()]
    return " ".join(core if core else [w for w in words if not w.isdigit()])


def same_or_unknown(a, b):
    return not a or not b or strip_accents(a) == strip_accents(b)


def same_vintage_or_unknown(a, b):
    a, b = int(a or 0), int(b or 0)
    return not a or not b or a == b


def grapes(s):
    return {strip_accents(g).strip() for g in re.split(r"[,/&]| und ", s or "") if g.strip()}



def run(retailer: str) -> None:
    global RETAILER, LABEL, OTHER_LABEL, IN_FILE, OUT_FILE, STATUS_OUT, HTML_OUT, CK_FILE, OTHER_SOURCES, DECISION_FILES
    RETAILER = retailer
    LABEL, others = RETAILERS[retailer]
    IN_FILE = os.path.join(BASE, f"{retailer}_catalog_wines_ungeprueft.json")   # vom Abrufskript
    OUT_FILE = os.path.join(BASE, f"{retailer}_catalog_wines.json")             # für merge_catalog.py
    STATUS_OUT = os.path.join(BASE, f"{retailer}_duplikate_status.json")
    HTML_OUT = os.path.join(BASE, f"{retailer}_duplikate_vorschau.html")
    CK_FILE = os.path.join(BASE, "cloudkit_weine.json")
    OTHER_SOURCES = [(s, os.path.join(BASE, f"{s}_catalog_wines.json")) for s in others]
    DECISION_FILES = [os.path.join(BASE, f"{retailer}_entscheide.json")]
    OTHER_LABEL = preise_names(others)
    _abgleich()


def preise_names(codes) -> str:
    names = {"migros": "Migros", "denner": "Denner", "aldi": "ALDI", "lidl": "Lidl", "landi": "LANDI",
             "volg": "Volg", "divino": "Rutishauser-DiVino", "weinmeister": "Weinmeister"}
    labels = [names.get(c, c) for c in codes]
    return ", ".join(labels[:-1]) + " und " + labels[-1] if len(labels) > 1 else "".join(labels)


def _abgleich() -> None:
    # ---------- Daten laden ----------

    with open(IN_FILE, encoding="utf-8") as f:
        incoming = json.load(f)

    candidates = []
    with open(CK_FILE, encoding="utf-8") as f:
        raw_ck = json.load(f)
    for w in (raw_ck[0]["wines"] if isinstance(raw_ck, list) else raw_ck["wines"]):
        candidates.append({**w, "_origin": f"Katalog ({w.get('source') or '?'})", "_inCatalog": True})
    for src, path in OTHER_SOURCES:
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                for w in json.load(f):
                    if w.get("isNewForCloudKit"):  # die übrigen stehen schon im Katalog
                        candidates.append({**w, "_origin": src.capitalize(), "_inCatalog": False})

    index = defaultdict(list)
    for i, c in enumerate(candidates):
        c["_name"] = tokens(c.get("name", ""))
        c["_full"] = tokens(f"{c.get('producer', '')} {c.get('name', '')}")
        for t in set(c["_full"].split()):
            if len(t) >= 4:
                index[t].append(i)

    decisions = {}
    for path in DECISION_FILES:
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                decisions.update(json.load(f))
            print(f"Entscheide übernommen aus {path}: {len(decisions)}")
            break

    # ---------- Abgleich ----------

    results = []
    for w in incoming:
        if not w.get("isNewForCloudKit", True):
            results.append((w, "vorhanden", []))  # schon über Artikelnummer oder Schlüssel gefunden
            continue
        lt = tokens(w["name"])
        pool = set()
        for t in lt.split():
            if len(t) >= 4:
                pool.update(index.get(t, []))
        scored = []
        for i in pool:
            c = candidates[i]
            if not same_or_unknown(w.get("typeRaw"), c.get("typeRaw")):
                continue
            if not same_or_unknown(w.get("country"), c.get("country")):
                continue
            if not same_vintage_or_unknown(w.get("vintage"), c.get("vintage")):
                continue
            exact = fuzz.token_sort_ratio(lt, c["_name"])
            subset = fuzz.token_set_ratio(lt, c["_full"])
            score = max(exact, subset)
            if score < REVIEW_THRESHOLD:
                continue
            g_match = bool(grapes(w.get("grape")) & grapes(c.get("grape")))
            r_match = bool(w.get("region")) and strip_accents(w.get("region")) == strip_accents(c.get("region"))
            scored.append((score + (3 if g_match else 0) + (2 if r_match else 0), score, c))
        scored.sort(key=lambda x: -x[0])
        top = scored[:MAX_CANDIDATES]

        if not top:
            status = "neu"
        else:
            status = "unsicher"
        results.append((w, status, top))

    # ---------- Entscheide anwenden und Katalogdatei schreiben ----------

    counts = defaultdict(int)
    status_rows = []
    out = []
    for w, status, top in results:
        decision = decisions.get(w["sourceID"])
        final = status
        if status == "unsicher":
            final = {"neu": "neu", "gleich": "vorhanden", "weglassen": "weglassen"}.get(decision, "offen")
        elif decision == "weglassen":
            final = "weglassen"
        counts[final] += 1

        entry = dict(w)
        entry["isNewForCloudKit"] = final == "neu"
        # Preis: «gleich» nennt kein Ziel. Eindeutig ist es nur bei genau einem Kandidaten;
        # bei mehreren bleibt der Preis ohne Katalogeintrag (merge_catalog.py zählt ihn).
        if final == "vorhanden" and not entry.get("catalogMatch") and len(top) == 1:
            entry["catalogMatch"] = preise.catalog_match(top[0][2])
        if not KEEP_BARCODES:
            entry["barcode"] = ""
        out.append(entry)
        status_rows.append({
            "sourceID": w["sourceID"], "name": w["name"], "status": final,
            "kandidaten": [{"recordName": c.get("recordName", ""), "name": c.get("name"),
                            "producer": c.get("producer"), "herkunft": c["_origin"], "aehnlichkeit": int(e)}
                           for _, e, c in top],
        })

    with open(OUT_FILE, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
    with open(STATUS_OUT, "w", encoding="utf-8") as f:
        json.dump(status_rows, f, ensure_ascii=False, indent=2)

    # ---------- Vorschau ----------

    def esc(s):
        return html.escape(str(s or ""))


    def facts(w):
        parts = [w.get("producer"), w.get("vintage") or None, w.get("typeRaw"), w.get("grape"),
                 w.get("region"), w.get("country"),
                 f"{w['alcoholPercent']} %" if w.get("alcoholPercent") else None]
        return " · ".join(esc(p) for p in parts if p)


    def img(url):
        if not url:
            return '<div class="noimg">kein Bild</div>'
        return f'<img src="{esc(url)}" loading="lazy" alt="">'


    TYPE_LABEL = {"neu": "Neu", "vorhanden": "Schon vorhanden", "unsicher": "Unsicher – bitte entscheiden"}

    rows = []
    order = {"unsicher": 0, "vorhanden": 1, "neu": 2}
    for w, status, top in sorted(results, key=lambda r: (order[r[1]], r[0]["name"])):
        sid = esc(w["sourceID"])
        cands = "".join(
            f'<div class="cand">{img(c.get("imageURL"))}<div><b>{esc(c.get("name"))}</b>'
            f'<div class="muted">{facts(c)}</div>'
            f'<div class="muted small">{esc(c["_origin"])} · Ähnlichkeit {int(exact)} %</div></div></div>'
            for _, exact, c in top)
        buttons = ""
        if status == "unsicher":
            buttons = (f'<div class="choice" data-id="{sid}">'
                       f'<button data-v="neu">Neu aufnehmen</button>'
                       f'<button data-v="gleich">Ist schon vorhanden</button>'
                       f'<button data-v="weglassen">Weglassen</button></div>')
        rows.append(
            f'<section class="wine {status}" data-status="{status}">'
            f'<div class="own">{img(w.get("imageURL"))}<div>'
            f'<span class="badge {status}">{TYPE_LABEL[status]}</span>'
            f'<h3>{esc(w["name"])}</h3><div class="muted">{facts(w)}</div>'
            f'<div class="muted small">{LABEL} {sid}</div>{buttons}</div></div>'
            f'<div class="cands">{cands or ""}</div></section>')

    initial = json.dumps({k: v for k, v in decisions.items()}, ensure_ascii=False)
    page = f"""<!DOCTYPE html>
<html lang="de"><head><meta charset="utf-8">
<title>{LABEL} – Duplikat-Abgleich</title>
<style>
 body {{ font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; background:#141416; color:#f2f2f5; padding:24px; margin:0 auto; max-width:1200px; }}
 h1 {{ font-size:22px; margin:0 0 6px; }}
 .stats {{ display:flex; gap:12px; margin:16px 0; flex-wrap:wrap; }}
 .stat {{ background:#1e1e22; border:1px solid #2e2e34; padding:12px 16px; border-radius:12px; }}
 .stat b {{ font-size:22px; display:block; }} .stat span {{ font-size:12px; color:#9a9aa2; }}
 .bar {{ position:sticky; top:0; background:#141416; padding:10px 0; display:flex; gap:10px; align-items:center; z-index:2; flex-wrap:wrap; }}
 .bar button, .choice button {{ background:#2a2a32; color:#f2f2f5; border:1px solid #3a3a44; border-radius:8px; padding:7px 12px; font:inherit; font-size:13px; cursor:pointer; }}
 .bar button.primary {{ background:#99172f; border-color:#99172f; }}
 .choice button.on {{ background:#1b4332; border-color:#2d6a4f; color:#95d5b2; }}
 .choice button.on[data-v="gleich"] {{ background:#4a3b12; border-color:#7a6220; color:#ffd166; }}
 .choice button.on[data-v="weglassen"] {{ background:#4a1820; border-color:#7a2a35; color:#ff9aa8; }}
 .wine {{ display:grid; grid-template-columns:minmax(300px,1fr) 2fr; gap:16px; background:#1e1e22; border:1px solid #2a2a32; border-radius:14px; padding:14px; margin:10px 0; }}
 .own, .cand {{ display:flex; gap:12px; align-items:flex-start; }}
 .cands {{ display:grid; grid-template-columns:repeat(auto-fill,minmax(240px,1fr)); gap:10px; }}
 .cand {{ background:#26262c; border-radius:10px; padding:8px; font-size:13px; }}
 img, .noimg {{ width:72px; height:96px; object-fit:contain; background:#fff; border-radius:8px; flex:none; }}
 .noimg {{ background:#2a2a32; color:#77777f; font-size:11px; display:flex; align-items:center; justify-content:center; text-align:center; }}
 .cand img, .cand .noimg {{ width:54px; height:72px; }}
 h3 {{ margin:6px 0 2px; font-size:16px; }}
 .muted {{ color:#9a9aa2; font-size:13px; }} .small {{ font-size:12px; margin-top:4px; }}
 .badge {{ display:inline-block; padding:3px 8px; border-radius:8px; font-weight:600; font-size:12px; }}
 .badge.neu {{ background:#1b4332; color:#95d5b2; }} .badge.vorhanden {{ background:#2a2a32; color:#b0b0ba; }}
 .badge.unsicher {{ background:#4a3b12; color:#ffd166; }}
 .choice {{ display:flex; gap:6px; flex-wrap:wrap; margin-top:10px; }}
 .hidden {{ display:none; }}
</style></head><body>
<h1>{LABEL} – Duplikat-Abgleich</h1>
<div class="muted">Verglichen mit {len(candidates)} Weinen aus deinem Katalog und den neuen Weinen von {OTHER_LABEL}.</div>
<div class="stats">
 <div class="stat"><b>{sum(1 for r in results if r[1]=='unsicher')}</b><span>unsicher</span></div>
 <div class="stat"><b>{sum(1 for r in results if r[1]=='vorhanden')}</b><span>schon vorhanden</span></div>
 <div class="stat"><b>{sum(1 for r in results if r[1]=='neu')}</b><span>neu</span></div>
 <div class="stat"><b id="decided">0</b><span>von dir entschieden</span></div>
</div>
<div class="bar">
 <button data-f="unsicher">Nur unsichere</button><button data-f="vorhanden">Vorhandene</button>
 <button data-f="neu">Neue</button><button data-f="alle">Alle</button>
 <span style="flex:1"></span>
 <button class="primary" id="save">Entscheide herunterladen</button>
</div>
{''.join(rows)}
<script>
 const KEY = '{RETAILER}-entscheide';
 const decisions = Object.assign({initial}, JSON.parse(localStorage.getItem(KEY) || '{{}}'));
 function paint() {{
   document.querySelectorAll('.choice').forEach(c => c.querySelectorAll('button').forEach(b =>
     b.classList.toggle('on', decisions[c.dataset.id] === b.dataset.v)));
   document.getElementById('decided').textContent = Object.keys(decisions).length;
 }}
 document.querySelectorAll('.choice button').forEach(b => b.addEventListener('click', () => {{
   const id = b.parentElement.dataset.id;
   if (decisions[id] === b.dataset.v) delete decisions[id]; else decisions[id] = b.dataset.v;
   localStorage.setItem(KEY, JSON.stringify(decisions)); paint();
 }}));
 function filter(f) {{
   document.querySelectorAll('.wine').forEach(w => w.classList.toggle('hidden', f !== 'alle' && w.dataset.status !== f));
 }}
 document.querySelectorAll('.bar [data-f]').forEach(b => b.addEventListener('click', () => filter(b.dataset.f)));
 document.getElementById('save').addEventListener('click', () => {{
   const blob = new Blob([JSON.stringify(decisions, null, 2)], {{type: 'application/json'}});
   const a = document.createElement('a'); a.href = URL.createObjectURL(blob);
   a.download = '{RETAILER}_entscheide.json'; a.click();
 }});
 filter('unsicher'); paint();
</script>
</body></html>"""

    with open(HTML_OUT, "w", encoding="utf-8") as f:
        f.write(page)

    print(f"=== {LABEL.upper()} DUPLIKAT-ABGLEICH ===")
    for k in ("neu", "vorhanden", "offen", "weglassen"):
        print(f"  {k:<10} {counts[k]}")
    print(f"Importiert werden: {counts['neu']} (mit Bild-Adresse, ohne Strichcode)")
    print(f"Vorschau: {HTML_OUT}")
