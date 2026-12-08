import json
import re
import os
import html as html_lib
import hashlib
import unicodedata
import urllib.request
from concurrent.futures import ThreadPoolExecutor

import preise

OUT_RAW = os.path.expanduser("/root/wein_import/denner_raw.json")
OUT_CATALOG = os.path.expanduser("/root/wein_import/denner_catalog_wines.json")
OUT_CK_UPDATES = os.path.expanduser("/root/wein_import/denner_existing_barcode_updates.json")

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

def extract_year(text: str) -> int:
    m = re.search(r"\b(19[5-9]\d|20[0-2]\d)\b", text or "")
    return int(m.group(1)) if m else 0

def map_denner_type(wtype: str, name_str: str) -> str:
    wl = (wtype or "").lower()
    nl = (name_str or "").lower()
    if "schaum" in wl or "champag" in wl or "prosecco" in wl or "sparkling" in wl or "cava" in wl:
        return "sparkling"
    if "rot" in wl or "red" in wl:
        return "red"
    if "weiss" in wl or "white" in wl:
        return "white"
    if "rosé" in wl or "rose" in wl or has_rose_hint(nl):
        return "rose"
    if "süss" in wl or "dessert" in wl:
        return "dessert"
    return ""

def fetch_url(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=20) as r:
        return r.read().decode("utf-8", errors="ignore")

print("1/4 Lade Denner Sitemap...")
xml = fetch_url("https://www.denner.ch/sitemap.product.xml")
wine_urls = sorted(set(re.findall(r"https://www\.denner\.ch/de/weinshop/[^<]+", xml)))
print(f"    -> {len(wine_urls)} deutsche Denner-Wein-URLs gefunden.")

def denner_price(page: str, prod: dict, url: str):
    """Preis je Flasche aus den Seitendaten (__NUXT_DATA__), Objekt mit «priceSingleUnit».

    Das JSON-LD nennt nur den Kartonpreis (6 Flaschen) und fehlt auf Aktionsseiten ganz.
    insteadPrice ist der Normalpreis während einer Aktion, percentage die Bezeichnung («25%»).
    Inhalt der Flasche aus der Beschreibung («Frankreich, Rhonetal, 75 cl»)."""
    payload = preise.nuxt_payload(page)
    sales = preise.nuxt_find(payload, "amount", "priceSingleUnit") if payload else None
    single = (sales or {}).get("priceSingleUnit") or {}
    price = single.get("raw")
    if not price:
        return None
    instead = (single.get("insteadPrice") or {}).get("raw") or 0
    label = (single.get("percentage") or {}).get("formatted") or ""
    promo_info = (preise.nuxt_find(payload, "promotionLabel") or {}) if payload else {}
    _, ml = preise.parse_pack(prod.get("description") or "")
    if not ml and payload:
        ml = int(preise.to_float((preise.nuxt_find(payload, "unit_base_measure_ml") or {}).get("unit_base_measure_ml")))
    promo = preise.to_float(instead) > preise.to_float(price)
    return preise.price_entry(
        "denner", price, regular=instead, promo=promo,
        label=(promo_info.get("promotionLabel") or label or "Aktion"),
        promo_from=str(promo_info.get("promotionFrom") or "")[:10] or None,
        promo_until=str(promo_info.get("promotionTo") or "")[:10] or None,
        size_ml=ml, url=url)

def scrape_denner_page(url: str):
    try:
        page = fetch_url(url)
    except Exception:
        return None
    ld_blocks = re.findall(r'<script[^>]+type="application/ld\+json"[^>]*>(.*?)</script>', page, re.S)
    prod = None
    for b in ld_blocks:
        try:
            obj = json.loads(b)
            if isinstance(obj, list):
                for item in obj:
                    if isinstance(item, dict) and item.get("@type") == "Product":
                        prod = item
                        break
            elif isinstance(obj, dict) and obj.get("@type") == "Product":
                prod = obj
            if prod:
                break
        except Exception:
            continue
    if not prod:
        return None

    # Alkoholgehalt aus HTML-Text extrahieren (z.B. "13.5 % Vol." oder "13,5% vol")
    alc = 0.0
    m_alc = re.search(r"(\d{1,2}[\.,]\d|\d{1,2})\s*%\s*(?:vol|alk)", page, re.IGNORECASE)
    if m_alc:
        try:
            alc = float(m_alc.group(1).replace(",", "."))
        except Exception:
            alc = 0.0

    # Jahrgang aus HTML-Text oder Bild-URL (_Y2022_)
    vintage = 0
    imgs = prod.get("image") or []
    img_url = imgs[0] if isinstance(imgs, list) and imgs else (imgs if isinstance(imgs, str) else "")
    m_y_img = re.search(r"_Y(19[8-9]\d|20[0-2]\d)_", img_url)
    if m_y_img:
        vintage = int(m_y_img.group(1))
    else:
        m_y_html = re.search(r"Jahrgang[^0-9]{0,25}(19[8-9]\d|20[0-2]\d)", page, re.IGNORECASE)
        if m_y_html:
            vintage = int(m_y_html.group(1))

    props = {}
    for p in prod.get("additionalProperty") or []:
        if isinstance(p, dict) and p.get("name"):
            props[p["name"]] = clean_text(str(p.get("value") or ""))

    brand_obj = prod.get("brand") or {}
    brand_name = clean_text(brand_obj.get("name") if isinstance(brand_obj, dict) else str(brand_obj))
    if brand_name.lower() == "denner":
        brand_name = ""

    return {
        "url": url,
        "sku": clean_text(str(prod.get("sku") or "")),
        "name": clean_text(prod.get("name") or ""),
        "producer": brand_name,
        "vintage": vintage,
        "alcoholPercent": alc,
        "description": clean_text(prod.get("description") or ""),
        "imageURL": img_url,
        "props": props,
        "price": denner_price(page, prod, url),
    }

print("2/4 Lade Denner-Produktseiten parallel (12 Threads)...")
raw_denner = []
with ThreadPoolExecutor(max_workers=12) as ex:
    for idx, item in enumerate(ex.map(scrape_denner_page, wine_urls), 1):
        if item and item["name"]:
            raw_denner.append(item)
        if idx % 100 == 0 or idx == len(wine_urls):
            print(f"    -> {idx} / {len(wine_urls)} Seiten verarbeitet ({len(raw_denner)} Weine)")

with open(OUT_RAW, "w", encoding="utf-8") as f:
    json.dump(raw_denner, f, ensure_ascii=False, indent=2)

print("3/4 Lade CloudKit-Bestand...")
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

print("4/4 Bereinige Denner-Weine...")
denner_catalog = []
existing_updates = []  # bleibt leer: ohne eigene Codes keine Code-Ergänzungen (merge_catalog liest die Datei)
seen_records = set()

for d in raw_denner:
    props = d["props"]
    wtype_raw = map_denner_type(props.get("Wine type", ""), d["name"])
    if not wtype_raw:
        continue  # Zubehör, Geschenkkartons, Glühwein etc. überspringen

    country = COUNTRY_NORMALIZE.get(props.get("Country", "").lower(), props.get("Country", ""))
    region = props.get("Region", "")
    grape = props.get("Grape variety", "")
    fp_raw = props.get("Food pairing", "")
    food_pairings = [x.strip() for x in fp_raw.split(",") if x.strip()]

    rec_name = make_record_name(d["producer"], d["name"], d["vintage"])
    if rec_name in seen_records:
        continue
    seen_records.add(rec_name)

    matched_ck = existing_by_source_id.get(d["sku"]) or existing_by_key.get(rec_name)

    denner_catalog.append({
        "recordName": rec_name,
        "name": d["name"],
        "producer": d["producer"],
        "vintage": d["vintage"],
        "typeRaw": wtype_raw,
        "grape": grape,
        "region": region,
        "country": country,
        "alcoholPercent": d["alcoholPercent"],
        "foodPairings": food_pairings,
        # Denner liefert keine Strichcodes. Codes kommen nur aus echten Händlerdaten
        # (Migros führt viele Denner-Weine mit GTIN) oder über bestätigte Scans in der App.
        "barcode": "",
        "source": "denner",
        "sourceID": d["sku"],
        "imageURL": d["imageURL"],
        "isNewForCloudKit": matched_ck is None,
        # Nur für merge_catalog.py (Preisdatei), nicht für CloudKit.
        "price": d.get("price"),
        "catalogMatch": preise.catalog_match(matched_ck),
    })

with open(OUT_CATALOG, "w", encoding="utf-8") as f:
    json.dump(denner_catalog, f, ensure_ascii=False, indent=2)

with open(OUT_CK_UPDATES, "w", encoding="utf-8") as f:
    json.dump(existing_updates, f, ensure_ascii=False, indent=2)

new_ck = sum(1 for w in denner_catalog if w["isNewForCloudKit"])
print("\n=== DENNER ABGLEICH FERTIG ===")
print(f"Bereinigte Denner-Weine:          {len(denner_catalog)}")
print(f"Neu für deinen CloudKit-Katalog:  {new_ck}")
print(f"Gespeichert unter: {OUT_CATALOG}")
