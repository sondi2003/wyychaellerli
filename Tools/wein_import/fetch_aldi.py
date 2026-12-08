import json
import re
import os
import html as html_lib
import hashlib
import unicodedata
import subprocess
from concurrent.futures import ThreadPoolExecutor
from datetime import date

import preise

OUT_RAW = os.path.expanduser("/root/wein_import/aldi_raw.json")
OUT_CATALOG = os.path.expanduser("/root/wein_import/aldi_catalog_wines.json")
OUT_CK_UPDATES = os.path.expanduser("/root/wein_import/aldi_existing_barcode_updates.json")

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

def curl_json(url: str):
    raw = subprocess.check_output(
        ["curl", "-s", "-L", "-A", UA, "-H", "Accept: application/json", url],
        text=True,
        stderr=subprocess.DEVNULL
    )
    return json.loads(raw)


def aldi_price(p):
    """Preis je Flasche in Rappen (amountRelevant). wasPriceDisplay ist ein Streichpreis ohne
    Aktionsangabe: Er wird Normalpreis, aber keine Aktion. Ein Verkaufsbeginn in der Zukunft
    («verfügbar ab») heisst: heute noch nicht im Laden, also kein Preis."""
    on_sale = str(p.get("onSaleDate") or "")[:10]
    if on_sale and on_sale > date.today().isoformat():
        return None
    pr = p.get("price") or {}
    _, ml = preise.parse_pack(p.get("sellingSize") or "")
    canonical = str(p.get("canonical") or "").strip("/")
    url = f"https://www.aldi-suisse.ch/de/product/{canonical}" if canonical else ""
    return preise.price_entry("aldi", (pr.get("amountRelevant") or pr.get("amount") or 0) / 100,
                              regular=preise.to_float(pr.get("wasPriceDisplay")), size_ml=ml, url=url)

print("1/4 Lade ALDI-Weinliste über commerce/v3/product-search...")
# Oberkategorie 1588161418433036 = Alkohol & Tabakwaren (enthält alle Unterkategorien!)
skus = []
seen_skus = set()
offset = 0
limit = 60

cat_keys = ["1588161418433036"] + [f"1588161418433036{i:02d}" for i in range(1, 15)]
for ckey in cat_keys:
    offset = 0
    while True:
        url = (
            f"https://asl.api.aldi-suisse.ch/commerce/v3/product-search"
            f"?currency=CHF&serviceType=walk-in&categoryKey={ckey}"
            f"&limit={limit}&offset={offset}&sort=relevance&servicePoint=E172"
        )
        res = curl_json(url)
        data = res.get("data")
        items = data if isinstance(data, list) else ((data or {}).get("products") or (data or {}).get("items") or [])
        if not items:
            break
        for p in items:
            sku = str(p.get("sku") or "").strip()
            if not sku or sku in seen_skus:
                continue
            cats = p.get("categories") or []
            cat_names = " ".join(str(c.get("name") or "") + " " + str(c.get("urlSlugText") or "") for c in cats).lower()
            title_str = f"{p.get('brandName') or ''} {p.get('name') or ''}".lower()
            if any(k in cat_names for k in ["wein", "wine", "schaum", "champag", "prosecco", "rose", "rosé"]) or any(k in title_str for k in ["wein", "merlot", "cabernet", "pinot", "chardonnay", "sauvignon", "prosecco", "champagne", "rioja", "chianti", "primitivo", "fendant", "dôle", "dole"]):
                seen_skus.add(sku)
                skus.append(sku)
        if len(items) < limit:
            break
        offset += limit

print(f"    -> {len(skus)} ALDI-Wein-SKUs gefunden.")

def fetch_aldi_detail(sku: str):
    try:
        url = f"https://asl.api.aldi-suisse.ch/commerce/v2/products/{sku}?servicePoint=E172&serviceType=walk-in"
        res = curl_json(url)
        return res.get("data")
    except Exception:
        return None

print("2/4 Lade ALDI-Produktdetails parallel (10 Threads)...")
raw_aldi = []
with ThreadPoolExecutor(max_workers=10) as ex:
    for idx, prod in enumerate(ex.map(fetch_aldi_detail, skus), 1):
        if prod and prod.get("name"):
            raw_aldi.append(prod)
        if idx % 50 == 0 or idx == len(skus):
            print(f"    -> {idx} / {len(skus)} Details geladen ({len(raw_aldi)} gültig)")

with open(OUT_RAW, "w", encoding="utf-8") as f:
    json.dump(raw_aldi, f, ensure_ascii=False, indent=2)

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

print("4/4 Bereinige ALDI-Weine...")
aldi_catalog = []
existing_updates = []  # bleibt leer: ohne eigene Codes keine Code-Ergänzungen (merge_catalog liest die Datei)
seen_records = set()

for p in raw_aldi:
    name = clean_text(p.get("name") or "")
    producer = clean_text(p.get("brandName") or "")
    sku = str(p.get("sku") or "").strip()

    # Weinart aus Kategorien ableiten
    cats = p.get("categories") or []
    cat_str = " ".join(str(c.get("name") or "") for c in cats).lower()
    wtype_raw = ""
    if any(k in cat_str for k in ["schaum", "champag", "prosecco", "sekt", "cava"]):
        wtype_raw = "sparkling"
    elif "rotwein" in cat_str:
        wtype_raw = "red"
    elif "weisswein" in cat_str or "weißwein" in cat_str:
        wtype_raw = "white"
    elif "rosé" in cat_str or "rose" in cat_str or has_rose_hint(f"{producer} {name}"):
        wtype_raw = "rose"
    elif "dessert" in cat_str or "süss" in cat_str:
        wtype_raw = "dessert"
    if not wtype_raw:
        continue

    # Beschreibung parsen: "Herkunft: Italien<br />Rebsorte: Merlot<br />Passend zu: Rind, Lamm..."
    desc_lines = [clean_text(re.sub(r"<[^>]+>", "", line)) for line in re.split(r"<br\s*/?>", p.get("description") or "", flags=re.I)]
    country = ""
    region = ""
    grape = ""
    food_pairings = []
    for line in desc_lines:
        if line.lower().startswith("herkunft:"):
            val = line.split(":", 1)[1].strip()
            parts = [x.strip() for x in val.split(",") if x.strip()]
            if parts:
                country = COUNTRY_NORMALIZE.get(parts[0].lower(), parts[0])
                if len(parts) > 1:
                    region = ", ".join(parts[1:])
        elif line.lower().startswith("rebsorte:") or line.lower().startswith("rebsorten:"):
            grape = line.split(":", 1)[1].strip()
        elif line.lower().startswith("passend zu:"):
            fp_val = line.split(":", 1)[1].strip()
            food_pairings = [x.strip() for x in fp_val.split(",") if x.strip()]

    # Alkoholgehalt
    alc = 0.0
    alc_str = str(p.get("alcohol") or "")
    m_alc = re.search(r"(\d{1,2}[\.,]\d|\d{1,2})", alc_str)
    if m_alc:
        try:
            alc = float(m_alc.group(1).replace(",", "."))
        except Exception:
            alc = 0.0

    # Jahrgang aus Name
    m_y = re.search(r"\b(19[8-9]\d|20[0-2]\d)\b", f"{producer} {name}")
    vintage = int(m_y.group(1)) if m_y else 0

    # Bild-URL auflösen
    img_url = ""
    assets = p.get("assets") or []
    if assets and isinstance(assets[0], dict) and assets[0].get("url"):
        slug = p.get("urlSlugText") or "wine"
        img_url = assets[0]["url"].replace("{width}", "800").replace("{slug}", slug)

    rec_name = make_record_name(producer, name, vintage)
    if rec_name in seen_records:
        continue
    seen_records.add(rec_name)

    matched_ck = existing_by_source_id.get(sku) or existing_by_key.get(rec_name)

    aldi_catalog.append({
        "recordName": rec_name,
        "name": name,
        "producer": producer,
        "vintage": vintage,
        "typeRaw": wtype_raw,
        "grape": grape,
        "region": region,
        "country": country,
        "alcoholPercent": alc,
        "foodPairings": food_pairings,
        # ALDI liefert keine Strichcodes. Codes kommen nur aus echten Händlerdaten
        # oder über bestätigte Scans in der App, nie über ähnliche Namen.
        "barcode": "",
        "source": "aldi",
        "sourceID": sku,
        "imageURL": img_url,
        "isNewForCloudKit": matched_ck is None,
        # Nur für merge_catalog.py (Preisdatei), nicht für CloudKit.
        "price": aldi_price(p),
        "catalogMatch": preise.catalog_match(matched_ck),
    })

with open(OUT_CATALOG, "w", encoding="utf-8") as f:
    json.dump(aldi_catalog, f, ensure_ascii=False, indent=2)

with open(OUT_CK_UPDATES, "w", encoding="utf-8") as f:
    json.dump(existing_updates, f, ensure_ascii=False, indent=2)

new_ck = sum(1 for w in aldi_catalog if w["isNewForCloudKit"])
print("\n=== ALDI SUISSE ABGLEICH FERTIG ===")
print(f"Bereinigte ALDI-Weine:            {len(aldi_catalog)}")
print(f"Neu für deinen CloudKit-Katalog:  {new_ck}")
print(f"Gespeichert unter: {OUT_CATALOG}")
