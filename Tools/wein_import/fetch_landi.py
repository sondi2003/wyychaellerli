"""LANDI-Weinsortiment abrufen.

Ablauf: fetch_landi.py -> dedupe_landi.py -> merge_catalog.py (siehe run_all.py)

Anders als bei den übrigen Händlern:
- LANDI nennt weder Produzent (überall «LANDI Schweiz AG») noch Jahrgang noch Strichcode.
  Strichcodes werden deshalb NICHT über ähnliche Namen gesucht; sie kommen über die
  Ergänzungen der Nutzer in der App.
- Der Datensatzname rechnet wie CatalogKey.make in der App (wie Tools/haendler-abruf.py).
- Das Ergebnis ist ungeprüft. Erst dedupe_landi.py entscheidet, was neu ist.
- Weinhaltige Getränke (Glühwein, Hugo, Perlwein, alkoholfreier Wein) gehören dazu.

Aufruf:  python fetch_landi.py               (Abruf von landi.ch)
         python fetch_landi.py --ohne-abruf  (gespeicherte Rohdaten neu aufbereiten)
Zum Testen ausserhalb des Servers: WEIN_IMPORT_DIR=/anderer/ordner
"""
import json
import re
import os
import sys
import time
import html as html_lib
import hashlib
import unicodedata
import urllib.request
from concurrent.futures import ThreadPoolExecutor

import preise

BASE_DIR = os.environ.get("WEIN_IMPORT_DIR", "/root/wein_import")
OUT_RAW = os.path.join(BASE_DIR, "landi_raw.json")
OUT_CATALOG = os.path.join(BASE_DIR, "landi_catalog_wines_ungeprueft.json")
CK_FILE = os.path.join(BASE_DIR, "cloudkit_weine.json")

OFFLINE = "--ohne-abruf" in sys.argv

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
BASE = "https://www.landi.ch"
CATEGORY_URL = f"{BASE}/shop/weine_2003"
SITEMAP_URL = f"{BASE}/de/sitemap.xml"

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

# Bei LANDI steht unter «Adressangabe» meist nur der Händler selbst – das ist kein Produzent.
RETAILER_ADDRESS = re.compile(r"\b(landi|fenaco)\b", re.I)


def clean_text(s: str) -> str:
    return html_lib.unescape(s or "").replace("\xa0", " ").strip()


def norm(value: str) -> str:
    """Wie DuplicateFinder.normalized in der App: ohne Akzente, klein, ss für ß, nur Buchstaben und Ziffern."""
    text = unicodedata.normalize("NFD", value or "")
    text = "".join(ch for ch in text if unicodedata.category(ch) != "Mn").lower().replace("ß", "ss")
    return "".join(ch for ch in text if ch.isalnum())


def catalog_key(producer: str, name: str, vintage: int) -> str:
    """Wie CatalogKey.make in der App (ohne Strichcode), übernommen aus Tools/haendler-abruf.py."""
    basis = "_".join([norm(producer), norm(name), str(max(0, vintage))])
    return "wine_" + hashlib.md5(basis.encode("utf-8")).hexdigest()


def has_rose_hint(text: str) -> bool:
    t = unicodedata.normalize("NFD", text or "")
    t = "".join(c for c in t if unicodedata.category(c) != "Mn").lower()
    return bool(re.search(r"\b(rose|rosado|rosato|oeil de perdrix|dole blanche)\b", t))


def bottle_size(text: str) -> str:
    t = (text or "").lower()
    if re.search(r"\b(37[\.,]?5?\s*cl|375\s*ml|20\s*cl|50\s*cl)\b", t):
        return "small"
    if re.search(r"\b(150\s*cl|1[\.,]5\s*(l|lt)|magnum|300\s*cl|3\s*l)\b", t):
        return "large"
    return "standard"


def map_landi_type(wtype: str, name_str: str) -> str:
    wl = (wtype or "").lower()
    nl = (name_str or "").lower()
    # Glühwein ist in der App eine eigene Weinart («mulled»). LANDI führt ihn als Rot- bzw.
    # Weisswein, deshalb geht der Name vor.
    if re.search(r"glühwein|gluehwein|gluhwein|vin chaud|punsch", nl):
        return "mulled"
    if any(k in wl for k in ["schaum", "champag", "prosecco", "sekt", "crémant", "cremant", "cava", "spumante"]):
        return "sparkling"
    if "rosé" in wl or "rose" in wl:
        return "rose"
    if "rot" in wl:
        return "red"
    if "weiss" in wl or "weiß" in wl:
        return "white"
    if "süss" in wl or "dessert" in wl or "likörwein" in wl or "portwein" in wl:
        return "dessert"
    # Ohne Weinart: am Namen erkennen (z. B. «Café de Paris Litchi»).
    if not wl:
        if re.search(r"café de paris|cafe de paris|\bperl|secco|mousseux|prosecco|\bsekt\b|spumante", nl):
            return "sparkling"
        if has_rose_hint(nl):
            return "rose"
    return ""


def strip_size_suffix(name: str) -> str:
    # «Dôle du Valais 75 cl» -> «Dôle du Valais», «Rioja El Coto Crianza 1,5 lt.» -> «Rioja El Coto Crianza»
    return re.sub(r"\s+\d+(?:[\.,]\d+)?\s*(?:cl|ml|lt\.?|liter|l)\s*$", "", name, flags=re.I).strip()


def fetch_url(url: str, timeout: int = 20) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read().decode("utf-8", errors="ignore")


def parse_info_rows(page: str) -> dict:
    # Produktspezifikationen und Detailinformationen: <strong>Name</strong> … <p class="value">Wert</p>
    rows = {}
    for name, value in re.findall(
        r'<strong>([^<]+)</strong>\s*(?:</p>)?\s*</div>\s*<div class="product-info-value">\s*<p class="value">(.*?)</p>',
        page, re.S):
        key = clean_text(name)
        if key and key not in rows:
            rows[key] = clean_text(re.sub(r"<[^>]+>", " ", value))
    return rows


def is_top_offer(page: str, price) -> bool:
    """LANDI kennzeichnet Aktionen als «Top Angebot», ohne Normalpreis und ohne Datum. Verlässlich
    ist das Preisbild des Artikels (landiprice.ashx?p=4.95&…&ta=True); der Text «Top Angebot»
    steht dagegen auf jeder Seite im Menü. Das Preisbild muss zum Preis im JSON-LD passen."""
    m = re.search(r"landiprice\.ashx\?p=([\d.]+)[^\"']*?ta=(True|False)", page or "")
    if not m:
        return False
    if price and abs(preise.to_float(m.group(1)) - preise.to_float(price)) > 0.005:
        return False
    return m.group(2) == "True"


def scrape_landi_page(url: str):
    time.sleep(0.5)  # LANDI schonen: 3 Threads mit Pause
    try:
        page = fetch_url(url)
    except Exception:
        return None
    prod = None
    for b in re.findall(r'<script[^>]+type="application/ld\+json"[^>]*>(.*?)</script>', page, re.S):
        try:
            obj = json.loads(b)
        except Exception:
            continue
        for item in (obj if isinstance(obj, list) else [obj]):
            if isinstance(item, dict) and item.get("@type") == "Product":
                prod = item
                break
        if prod:
            break
    if not prod:
        return None

    rows = parse_info_rows(page)

    alc = 0.0
    m_alc = re.search(r"(\d{1,2}(?:[\.,]\d)?)\s*%", rows.get("Alkoholgehalt", ""))
    if m_alc:
        alc = float(m_alc.group(1).replace(",", "."))

    full_name = clean_text(prod.get("name") or "")
    vintage = 0
    m_y = re.search(r"\b(19[8-9]\d|20[0-2]\d)\b", full_name) or \
        re.search(r"Jahrgang[^0-9]{0,25}(19[8-9]\d|20[0-2]\d)", page, re.I)
    if m_y:
        vintage = int(m_y.group(1))

    address = rows.get("Adressangabe", "")
    producer = ""
    if address and not RETAILER_ADDRESS.search(address):
        producer = address.split(",")[0].strip()

    img = prod.get("image") or ""
    img_url = img[0] if isinstance(img, list) and img else (img if isinstance(img, str) else "")
    offer = prod.get("offers") or {}

    return {
        "url": url,
        "sku": clean_text(str(prod.get("sku") or "")),
        "name": full_name,
        "producer": producer,
        "vintage": vintage,
        "alcoholPercent": alc,
        "price": offer.get("price") if isinstance(offer, dict) else None,
        "priceDate": time.strftime("%Y-%m-%d"),
        "topAngebot": is_top_offer(page, offer.get("price") if isinstance(offer, dict) else None),
        "imageURL": img_url,
        "props": rows,
    }


# ---------- 1. Weinliste und Produktseiten ----------

if OFFLINE:
    with open(OUT_RAW, "r", encoding="utf-8") as f:
        raw_landi = json.load(f)
    print(f"1/3 Verwende gespeicherte Rohdaten: {len(raw_landi)} Weine aus {OUT_RAW}")
else:
    print("1/3 Lade LANDI-Weinliste...")
    wine_urls = set()
    try:
        cat_html = fetch_url(CATEGORY_URL)
        for path in re.findall(r'href="(/shop/weine_2003/[^"?#]+_\d+)"', cat_html):
            wine_urls.add(BASE + path)
        print(f"    -> Kategorieseite: {len(wine_urls)} Weine")
    except Exception as e:
        print(f"    -> Kategorieseite nicht lesbar ({e})")
    try:
        # Die Sitemap war am 8.12.2026 defekt (Datenbankfehler); nur noch als Ergänzung.
        xml = fetch_url(SITEMAP_URL, timeout=10)
        sm = set(re.findall(r"https://www\.landi\.ch/shop/weine_2003/[^<\s]+_\d+", xml))
        print(f"    -> Sitemap: {len(sm)} Weine")
        wine_urls |= sm
    except Exception as e:
        print(f"    -> Sitemap nicht lesbar ({e})")
    wine_urls = sorted(wine_urls)
    if not wine_urls:
        raise SystemExit("Keine LANDI-Wein-URLs gefunden – Abbruch.")

    print(f"    Lade {len(wine_urls)} Produktseiten (3 Threads, mit Pause)...")
    raw_landi = []
    with ThreadPoolExecutor(max_workers=3) as ex:
        for idx, item in enumerate(ex.map(scrape_landi_page, wine_urls), 1):
            if item and item["name"]:
                raw_landi.append(item)
            if idx % 25 == 0 or idx == len(wine_urls):
                print(f"    -> {idx} / {len(wine_urls)} Seiten verarbeitet ({len(raw_landi)} Weine)")
    # Fällt mehr als ein Viertel der Seiten aus, lieber abbrechen als einen halben Bestand liefern.
    if len(raw_landi) < 0.75 * len(wine_urls):
        raise SystemExit(f"Nur {len(raw_landi)} von {len(wine_urls)} Seiten lesbar – Abbruch.")
    with open(OUT_RAW, "w", encoding="utf-8") as f:
        json.dump(raw_landi, f, ensure_ascii=False, indent=2)

# ---------- 2. Bestand ----------

print("2/3 Lade CloudKit-Bestand...")
existing_records = set()
existing_by_record = {}
existing_by_source_id = {}
if os.path.exists(CK_FILE):
    with open(CK_FILE, "r", encoding="utf-8") as f:
        raw_ck = json.load(f)
    ck_wines = raw_ck[0]["wines"] if isinstance(raw_ck, list) else raw_ck["wines"]
    for w in ck_wines:
        existing_records.add(w.get("recordName", ""))
        existing_by_record[w.get("recordName", "")] = w
        if "landi" in str(w.get("source", "")).split(",") and w.get("sourceID"):
            existing_by_source_id[str(w["sourceID"]).strip()] = w

# ---------- 3. Aufbereiten ----------

print("3/3 Bereite LANDI-Weine auf...")
landi_catalog = []
seen_records = set()
skipped = []

# Standardflaschen zuerst: Gibt es denselben Wein in 50 cl und 75 cl, bleibt 75 cl.
size_rank = {"standard": 0, "large": 1, "small": 2}
raw_landi.sort(key=lambda d: (size_rank[bottle_size(f"{d['name']} {d['props'].get('Nettofüllmenge', '')}")], d["name"]))

for d in raw_landi:
    props = d["props"]
    wtype_raw = map_landi_type(props.get("Weinart", ""), d["name"])
    if not wtype_raw:
        skipped.append(d["name"])
        continue

    country_raw = props.get("Land", "") or props.get("Produktionsland des Artikels", "")
    country = COUNTRY_NORMALIZE.get(country_raw.lower(), country_raw)
    name = strip_size_suffix(d["name"])
    rec_name = catalog_key(d["producer"], name, d["vintage"])
    if rec_name in seen_records:
        continue
    seen_records.add(rec_name)

    matched_ck = existing_by_source_id.get(d["sku"]) or existing_by_record.get(rec_name)
    found = matched_ck is not None

    landi_catalog.append({
        "recordName": rec_name,
        "name": name,
        "producer": d["producer"],
        "vintage": d["vintage"],
        "typeRaw": wtype_raw,
        "grape": props.get("Rebsorte", ""),
        "region": props.get("Region", ""),
        "country": country,
        "alcoholPercent": d["alcoholPercent"],
        "foodPairings": [x.strip() for x in props.get("Passend zu", "").split(",") if x.strip()],
        "barcode": "",
        "source": "landi",
        "sourceID": d["sku"],
        "imageURL": d["imageURL"],
        "isNewForCloudKit": not found,
        # Nur für merge_catalog.py (Preisdatei), nicht für CloudKit.
        "price": preise.price_entry(
            "landi", d.get("price"), promo=bool(d.get("topAngebot")), label="Top Angebot",
            size_ml=preise.parse_pack(props.get("Flaschengrösse", "") or d["name"])[1], url=d.get("url", "")),
        "catalogMatch": preise.catalog_match(matched_ck),
    })

with open(OUT_CATALOG, "w", encoding="utf-8") as f:
    json.dump(landi_catalog, f, ensure_ascii=False, indent=2)


def share(key):
    return f"{sum(1 for w in landi_catalog if w.get(key)):4d} / {len(landi_catalog)}"


print("\n=== LANDI ABRUF FERTIG ===")
print(f"LANDI-Weine:                      {len(landi_catalog)}")
print(f"Schon im Katalog:                 {sum(1 for w in landi_catalog if not w['isNewForCloudKit'])}")
if skipped:
    print(f"Übersprungen (keine Weinart):     {skipped}")
print("Vollständigkeit der Felder:")
for key, label in [("producer", "Produzent"), ("vintage", "Jahrgang"), ("grape", "Rebsorte"),
                   ("region", "Region"), ("country", "Land"), ("alcoholPercent", "Alkohol"),
                   ("foodPairings", "Speisen"), ("imageURL", "Bild")]:
    print(f"  {label:<11} {share(key)}")
print(f"Gespeichert unter: {OUT_CATALOG}  (weiter mit dedupe_landi.py)")
