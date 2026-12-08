import json
import re
import os
import html as html_lib
import hashlib
import unicodedata
import subprocess

import preise

OUT_RAW = os.path.expanduser("/root/wein_import/lidl_raw.json")
OUT_CATALOG = os.path.expanduser("/root/wein_import/lidl_catalog_wines.json")
OUT_CK_UPDATES = os.path.expanduser("/root/wein_import/lidl_existing_barcode_updates.json")

CK_FILE = os.path.expanduser("/root/wein_import/cloudkit_weine.json")

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

COUNTRY_NORMALIZE = {
    "deutschland": "Deutschland", "germany": "Deutschland",
    "österreich": "Österreich", "osterreich": "Österreich", "austria": "Österreich",
    "chile": "Chile",
    "argentinien": "Argentinien", "argentina": "Argentinien",
    "portugal": "Portugal",
    "frankreich": "Frankreich", "france": "Frankreich",
    "usa": "USA", "united states": "USA", "vereinigte staaten": "USA",
    "italien": "Italien", "italy": "Italien",
    "spanien": "Spanien", "spain": "Spanien",
    "neuseeland": "Neuseeland", "new zealand": "Neuseeland",
    "südafrika": "Südafrika", "sudafrika": "Südafrika", "south africa": "Südafrika",
    "australien": "Australien", "australia": "Australien",
    "griechenland": "Griechenland", "greece": "Griechenland",
    "schweiz": "Schweiz", "switzerland": "Schweiz",
    "serbien": "Serbien", "serbia": "Serbien",
    "nordmazedonien": "Nordmazedonien", "north macedonia": "Nordmazedonien",
    "europa": "Europa", "europe": "Europa", "european union": "Europa"
}

NON_WINE_REGEX = re.compile(
    r"\b(whisky|whiskey|vodka|wodka|gin|rum|tequila|likör|likor|liqueur|cognac|brandy|"
    r"grappa|schnaps|obstler|williams|kirsch|bier|beer|lager|ipa|ale|cider|sidre|"
    r"aperol|campari|vermouth|wermut|martini|gin\s*tonic|hugo|spritz|energy|cola|"
    r"mineral|wasser|saft|sirup|kaffee|tee|tabak|zigaretten)\b",
    re.I
)

GRAPE_KEYWORDS = [
    "Cabernet Sauvignon", "Pinot Noir", "Sauvignon Blanc", "Pinot Grigio", "Pinot Gris",
    "Merlot", "Chardonnay", "Syrah", "Shiraz", "Tempranillo", "Primitivo", "Zinfandel",
    "Malbec", "Sangiovese", "Nebbiolo", "Barbera", "Montepulciano", "Garnacha", "Grenache",
    "Monastrell", "Mourvèdre", "Carménère", "Carmenere", "Pinotage", "Gamay", "Chasselas",
    "Riesling", "Gewürztraminer", "Grüner Veltliner", "Viognier", "Verdejo", "Albariño",
    "Chenin Blanc", "Sémillon", "Trebbiano", "Vermentino", "Glera", "Corvina", "Nero d'Avola",
    "Negroamaro", "Dolcetto", "Touriga Nacional", "Tinta Roriz", "Aragonez", "Petite Arvine",
    "Humagne Rouge", "Cornalin", "Syrah"
]

def strip_accents(s: str) -> str:
    s = unicodedata.normalize("NFD", s or "")
    s = "".join(c for c in s if unicodedata.category(c) != "Mn")
    return s.lower().replace("ß", "ss")

def clean_text(s: str) -> str:
    return html_lib.unescape(s or "").replace("\xa0", " ").strip()

def make_record_name(producer: str, name: str, vintage: int) -> str:
    key = f"{strip_accents(producer).strip()}|{strip_accents(name).strip()}|{vintage}"
    return f"wine_{hashlib.md5(key.encode('utf-8')).hexdigest()}"

def has_rose_hint(text: str) -> bool:
    t = strip_accents(text)
    return bool(re.search(r"\b(rose|rosado|rosato|oeil de perdrix|dole blanche)\b", t))

def fetch_html(url: str) -> str:
    return subprocess.check_output(
        ["curl", "-s", "-L", "-A", UA, url],
        text=True,
        stderr=subprocess.DEVNULL
    )

def extract_grid_items(raw_html: str):
    # Im Lidl-HTML steckt jedes Produkt-JSON in data-grid-data="..."
    items = []
    for m in re.finditer(r'data-grid-data="([^"]+)"', raw_html):
        try:
            obj = json.loads(html_lib.unescape(m.group(1)))
            if isinstance(obj, dict) and obj.get("itemId"):
                items.append(obj)
        except Exception:
            pass
    # Fallback: eingebettete JSON-Objekte mit fullTitle & itemId
    if not items:
        unesc = html_lib.unescape(raw_html)
        for m in re.finditer(r'\{"[^}]*"fullTitle"\s*:\s*"[^"]+"[^}]*"itemId"\s*:\s*\d+[^}]*\}', unesc):
            try:
                obj = json.loads(m.group(0))
                if obj.get("itemId"):
                    items.append(obj)
            except Exception:
                pass
    return items

def plus_offer(it):
    """Preis mit Kundenkarte und Normalpreis aus einem Eintrag mit «lidlPlus» -> (Kundenpreis, Normalpreis)."""
    for lp in it.get("lidlPlus") or []:
        p = (lp or {}).get("price") or {}
        if p.get("price"):
            deleted = (p.get("discount") or {}).get("deletedPrice") or p.get("oldPrice") or 0
            return p.get("price"), deleted
    return 0, 0

def lidl_price(it, kf_lis, plus):
    """Preis je Flasche. Der Händler nennt Aktionen mit Datum (storeStartDate/-EndDate, Unix) und
    gibt Gebinde als «Pro 0,75 l» oder «Pro 6 x 0,75 l» an; der Preis gilt fürs ganze Gebinde.
    Ein Preis nur mit Kundenkarte steht als eigener Eintrag mit «lidlPlus» und ohne eigenen Preis da:
    Er wird Kundenpreis, nie Aktion."""
    pack = next((li for li in kf_lis if li.lower().startswith("pro ")), "")
    count, ml = preise.parse_pack(pack)
    count = max(1, count)
    p = it.get("price") or {}
    disc = p.get("discount") or {}
    member, plus_regular = plus
    price = p.get("price") or plus_regular
    if not price:
        return None
    regular = p.get("oldPrice") or disc.get("deletedPrice") or 0
    promo = bool(disc.get("showDiscount")) and preise.to_float(regular) > preise.to_float(price)
    label = (disc.get("discountText") or "").replace("﹪", "%").replace("\xa0", " ").strip()
    # «(Aktion nur in der Westschweiz gültig)» im Titel: Hinweis an die Bezeichnung hängen.
    m_reg = re.search(r"\(Aktion nur ([^)]*?) gültig\)", it.get("fullTitle") or "")
    if promo and m_reg:
        label = f"{label} (nur {re.sub(r'^(in der|im|in) ', '', m_reg.group(1))})".strip()
    return preise.price_entry(
        "lidl", preise.to_float(price) / count,
        regular=preise.to_float(regular) / count,
        member=preise.to_float(member) / count if member else 0,
        promo=promo, label=label,
        promo_from=preise.iso_date_from_unix(it.get("storeStartDate")),
        promo_until=preise.iso_date_from_unix(it.get("storeEndDate")),
        size_ml=ml,
        url=("https://www.lidl.ch" + it["canonicalUrl"]) if str(it.get("canonicalUrl") or "").startswith("/") else (it.get("canonicalUrl") or ""),
    )

print("1/3 Lade Lidl Schweiz Weinsortiment über Kategorieseiten...")
raw_by_id = {}
cat_ids = ["10096268", "10096272", "10096274"]

for cid in cat_ids:
    offset = 0
    empty_streak = 0
    while offset <= 600:
        url = f"https://www.lidl.ch/c/de-CH/essen-trinken/s10068374?category.id={cid}&offset={offset}"
        page_html = fetch_html(url)
        items = extract_grid_items(page_html)
        new_count = 0
        for it in items:
            iid = str(it.get("itemId"))
            if iid not in raw_by_id:
                raw_by_id[iid] = it
                new_count += 1
        print(f"    -> cat={cid} offset={offset}: {len(items)} Karten ({new_count} neu, gesamt {len(raw_by_id)})")
        if new_count == 0:
            empty_streak += 1
            if empty_streak >= 2:
                break
        else:
            empty_streak = 0
        offset += 12

raw_lidl = list(raw_by_id.values())
with open(OUT_RAW, "w", encoding="utf-8") as f:
    json.dump(raw_lidl, f, ensure_ascii=False, indent=2)

print("2/3 Lade CloudKit-Bestand...")
existing_by_key = {}
existing_by_source_id = {}
if os.path.exists(CK_FILE):
    with open(CK_FILE, "r", encoding="utf-8") as f:
        raw_ck = json.load(f)
    ck_wines = raw_ck[0]["wines"] if isinstance(raw_ck, list) else raw_ck["wines"]
    for w in ck_wines:
        rname = make_record_name(w.get("producer", ""), w.get("name", ""), int(w.get("vintage") or 0))
        existing_by_key[rname] = w
        if w.get("sourceID"):
            existing_by_source_id[str(w["sourceID"]).strip()] = w

print("3/3 Bereinige Lidl-Weine...")
lidl_catalog = []
existing_updates = []  # bleibt leer: ohne eigene Codes keine Code-Ergänzungen (merge_catalog liest die Datei)
seen_records = set()

# Kundenkarten-Preise stehen als eigener Eintrag mit demselben Titel da.
plus_by_title = {}
for it in raw_lidl:
    if it.get("lidlPlus"):
        plus_by_title[clean_text(it.get("fullTitle") or it.get("title") or "")] = plus_offer(it)

# Einträge mit eigenem Preis zuerst: Bei doppeltem Titel gewinnt der Eintrag mit Normal- oder
# Aktionspreis, nicht der reine Kundenkarten-Eintrag.
for it in sorted(raw_lidl, key=lambda x: not (x.get("price") or {}).get("price")):
    full_title = clean_text(it.get("fullTitle") or it.get("title") or "")
    if not full_title:
        continue

    acc = clean_text((it.get("image_V1") or {}).get("accessibility") or "")
    kf_html = (it.get("keyfacts") or {}).get("description") or ""
    kf_text = clean_text(re.sub(r"<[^>]+>", " ", kf_html))
    combined_meta = f"{full_title} {acc} {kf_text}"

    # Spirituosen, Bier und Non-Wine aussortieren
    if NON_WINE_REGEX.search(combined_meta):
        continue

    # Weinart bestimmen (aus accessibility, keyfacts oder Titel)
    meta_lower = combined_meta.lower()
    wtype_raw = ""
    if any(k in meta_lower for k in ["schaumwein", "champagner", "champagne", "prosecco", "cava", "crémant", "cremant", "sekt", "spumante", "franciacorta"]):
        wtype_raw = "sparkling"
    elif has_rose_hint(combined_meta) or "roséwein" in meta_lower or "rosewein" in meta_lower:
        wtype_raw = "rose"
    elif "weisswein" in meta_lower or "weißwein" in meta_lower or "white wine" in meta_lower or "vin blanc" in meta_lower or "vino bianco" in meta_lower:
        wtype_raw = "white"
    elif "rotwein" in meta_lower or "red wine" in meta_lower or "vin rouge" in meta_lower or "vino rosso" in meta_lower or "tinto" in meta_lower:
        wtype_raw = "red"
    elif any(k in meta_lower for k in ["portwein", "sherry", "süsswein", "dessertwein"]):
        wtype_raw = "dessert"
    else:
        # Fallback über typische Rebsorten / Appellationen
        if any(k in meta_lower for k in ["chardonnay", "sauvignon blanc", "pinot grigio", "riesling", "fendant", "chasselas", "verdejo"]):
            wtype_raw = "white"
        elif any(k in meta_lower for k in ["merlot", "cabernet", "pinot noir", "tempranillo", "primitivo", "rioja", "chianti", "malbec", "syrah", "shiraz", "dôle", "dole"]):
            wtype_raw = "red"
    if not wtype_raw:
        continue

    # Produzent & Weinname trennen (Lidl schreibt Marke oft in GROSSBUCHSTABEN voran, z.B. "CIMAROSA Pinotage")
    producer = clean_text((it.get("brand") or {}).get("name") or "")
    name = full_title
    if not producer:
        m_brand = re.match(r"^([A-ZÄÖÜÉÈÀÂÊÎÔÛÇ0-9'&\.\-]{2,}(?:\s+[A-ZÄÖÜÉÈÀÂÊÎÔÛÇ0-9'&\.\-]{2,})*)\s+(.+)$", full_title)
        if m_brand and not m_brand.group(1).isdigit():
            producer = m_brand.group(1).title() if len(m_brand.group(1)) > 4 else m_brand.group(1)
            name = m_brand.group(2).strip()

    # Herkunft & Region aus keyfacts <li>...</li> parsen (z.B. "Südafrika – Westkap")
    li_items = [clean_text(re.sub(r"<[^>]+>", "", x)) for x in re.findall(r"<li[^>]*>(.*?)</li>", kf_html, re.S)]
    country = ""
    region = ""
    for li in li_items:
        if any(x in li.lower() for x in ["pro 0,", "1 l =", "chf", "vol.", "%"]):
            continue
        parts = [x.strip() for x in re.split(r"\s*[–\-—/]\s*", li, maxsplit=1) if x.strip()]
        if parts:
            c_norm = COUNTRY_NORMALIZE.get(parts[0].lower())
            if c_norm:
                country = c_norm
                if len(parts) > 1:
                    region = parts[1]
                break

    # Rebsorte erkennen
    grape = ""
    for g in GRAPE_KEYWORDS:
        if re.search(rf"\b{re.escape(g)}\b", combined_meta, re.I):
            grape = g
            break

    # Jahrgang
    m_y = re.search(r"\b(19[8-9]\d|20[0-2]\d)\b", full_title)
    vintage = int(m_y.group(1)) if m_y else 0

    # Bild-URL
    img_url = clean_text(it.get("image") or ((it.get("image_V1") or {}).get("image") or ""))
    # Höhere Auflösung anfordern falls imgproxy-URL
    #     img_url = re.sub(r"/w:\d+/h:\d+/", "/w:800/h:800/", img_url) (deaktiviert wegen imgproxy HMAC-Signatur)

    item_id = str(it.get("itemId") or "").strip()
    rec_name = make_record_name(producer, name, vintage)
    if rec_name in seen_records:
        continue
    seen_records.add(rec_name)

    matched_ck = existing_by_source_id.get(item_id) or existing_by_key.get(rec_name)

    lidl_catalog.append({
        "recordName": rec_name,
        "name": name,
        "producer": producer,
        "vintage": vintage,
        "typeRaw": wtype_raw,
        "grape": grape,
        "region": region,
        "country": country,
        "alcoholPercent": 0.0,
        "foodPairings": [],
        # Lidl liefert keine Strichcodes. Codes kommen nur aus echten Händlerdaten
        # oder über bestätigte Scans in der App, nie über ähnliche Namen.
        "barcode": "",
        "source": "lidl",
        "sourceID": item_id,
        "imageURL": img_url,
        "isNewForCloudKit": matched_ck is None,
        # Nur für merge_catalog.py (Preisdatei), nicht für CloudKit.
        "price": lidl_price(it, li_items, plus_by_title.get(full_title, (0, 0))),
        "catalogMatch": preise.catalog_match(matched_ck),
    })

with open(OUT_CATALOG, "w", encoding="utf-8") as f:
    json.dump(lidl_catalog, f, ensure_ascii=False, indent=2)

with open(OUT_CK_UPDATES, "w", encoding="utf-8") as f:
    json.dump(existing_updates, f, ensure_ascii=False, indent=2)

new_ck = sum(1 for w in lidl_catalog if w["isNewForCloudKit"])
print("\n=== LIDL SCHWEIZ ABGLEICH FERTIG ===")
print(f"Bereinigte Lidl-Weine:            {len(lidl_catalog)}")
print(f"Neu für deinen CloudKit-Katalog:  {new_ck}")
print(f"Gespeichert unter: {OUT_CATALOG}")
