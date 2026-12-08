import json
import re
import os
import time
import hashlib
import unicodedata
import urllib.request
import urllib.error
from datetime import datetime, timezone

import preise

OUT_RAW = os.path.expanduser("/root/wein_import/migros_raw.json")
OUT_CATALOG = os.path.expanduser("/root/wein_import/migros_catalog_wines.json")
OUT_CK_UPDATES = os.path.expanduser("/root/wein_import/migros_existing_barcode_updates.json")
CK_FILE = os.path.expanduser("/root/wein_import/cloudkit_weine.json")

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
TODAY_ISO = datetime.now(timezone.utc).strftime("%Y-%m-%dT00:00:00")
OFFER_FILTER = {"storeType": "ONLINE", "warehouseId": 8, "ongoingOfferDate": TODAY_ISO}

def get_guest_token():
    req = urllib.request.Request(
        "https://www.migros.ch/authentication/public/v1/api/guest?cand=true",
        headers={"User-Agent": UA, "Accept": "application/json"}
    )
    with urllib.request.urlopen(req, timeout=20) as r:
        return r.headers.get("leshopch") or r.headers.get("Leshopch")

def post_json(url, payload, token):
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Accept": "application/json",
            "Accept-Language": "de",
            "User-Agent": UA,
            "leshopch": token
        }
    )
    with urllib.request.urlopen(req, timeout=25) as r:
        return json.loads(r.read().decode("utf-8"))

def strip_accents(s: str) -> str:
    s = unicodedata.normalize("NFD", s or "")
    s = "".join(c for c in s if unicodedata.category(c) != "Mn")
    return s.lower().replace("ß", "ss")

def make_record_name(producer: str, name: str, vintage: int) -> str:
    key = f"{strip_accents(producer).strip()}|{strip_accents(name).strip()}|{vintage}"
    digest = hashlib.md5(key.encode("utf-8")).hexdigest()
    return f"wine_{digest}"

def map_type(breadcrumbs, name_str):
    slugs = {s for b in (breadcrumbs or []) for s in b.get("slugs", [])}
    nl = (name_str or "").lower()
    if "spritzweine" in slugs or "schaumwein" in nl or "champagne" in nl or "prosecco" in nl:
        return "sparkling"
    if "rotwein" in slugs:
        return "red"
    if "weisswein" in slugs:
        return "white"
    if "rosewein" in slugs or "rosé" in nl:
        return "rose"
    return ""

def parse_versioning(versioning: str):
    parts = [p.strip() for p in (versioning or "").split(" - ") if p.strip()]
    if len(parts) >= 2:
        return parts[0], parts[-1]
    if len(parts) == 1:
        return "", parts[0]
    return "", ""

def parse_grapes(ingredients: str) -> str:
    if not ingredients:
        return ""
    m = re.search(r"Rebsorten?\s*:\s*([^.]+)", ingredients, re.IGNORECASE)
    return m.group(1).strip() if m else ""

def parse_food_pairings(usage: str):
    if not usage:
        return []
    m = re.search(r"Kulinarische Harmonie\s*:\s*(.+)", usage, re.IGNORECASE)
    if not m:
        return []
    text = m.group(1).strip().rstrip(".")
    # Klammer-Details entfernen, damit saubere Tags entstehen ("Helles Fleisch", "Rotes Fleisch", "Käse")
    text_no_parens = re.sub(r"\([^)]*\)", "", text)
    items = [x.strip() for x in text_no_parens.split(",") if x.strip()]
    return items

def extract_vintage_and_clean_name(brand_line: str, title: str):
    raw = (brand_line or "").strip()
    if not raw and title:
        raw = title.split("·")[0].strip()
    m = re.search(r"\s*-\s*(19[5-9]\d|20[0-2]\d)\s*$", raw)
    if m:
        year = int(m.group(1))
        clean = raw[:m.start()].strip()
        return clean, year
    return raw, 0

def migros_price(p):
    """Preis je Flasche. Der Preis gilt fürs ganze Gebinde («6 × 75 cl», multiplier 6).
    promotionPrice ist eine Aktion; die Bezeichnung steht im Badge PERCENTAGE_PROMOTION.
    Auch Einträge mit DENNER-Badge tragen den Preis dieses Händlers, nicht den von Händler D."""
    offer = p.get("offer") or {}
    count, ml = preise.parse_pack(offer.get("quantity") or "")
    base = offer.get("price") or {}
    count = max(1, count if count > 1 else int(base.get("multiplier") or 1))
    promo_obj = offer.get("promotionPrice") or {}
    regular = base.get("effectiveValue") or base.get("advertisedValue")
    promo_value = promo_obj.get("effectiveValue") or promo_obj.get("advertisedValue")
    label = next((b.get("description") or "" for b in offer.get("badges") or []
                  if b.get("type") == "PERCENTAGE_PROMOTION"), "")
    dates = offer.get("promotionDateRange") or {}
    def day(key):
        value = dates.get(key) if isinstance(dates, dict) else None
        return str(value)[:10] if value else None
    url = p.get("productUrls") or ""
    if isinstance(url, list):
        url = url[0] if url else ""
    if isinstance(url, dict):
        url = url.get("de") or next(iter(url.values()), "")
    if promo_value and preise.to_float(promo_value) < preise.to_float(regular):
        return preise.price_entry("migros", preise.to_float(promo_value) / count,
                                  regular=preise.to_float(regular) / count, promo=True,
                                  label=label or "Aktion", promo_from=day("startDate"),
                                  promo_until=day("endDate"), size_ml=ml, url=url)
    return preise.price_entry("migros", preise.to_float(regular) / count, size_ml=ml, url=url)

print("1/4 Hole Migros Gast-Token...")
token = get_guest_token()
if not token:
    raise RuntimeError("Kein Gast-Token erhalten!")
print("    -> Token aktiv.")

print("2/4 Lade alle Wein-Produkt-IDs aus Kategorie 10794777...")
all_uids = []
from_idx = 0
while True:
    res = post_json(
        "https://www.migros.ch/product-display/public/web/v1/products/category/10794777/search",
        {
            "regionId": "8",
            "language": "de",
            "sortFields": [],
            "sortOrder": "asc",
            "from": from_idx,
            "limit": 100,
            "filters": {},
            "searchAlgorithm": "DEFAULT",
            "sponsoredProductsIds": [],
            "enabledSponsoredProducts": True,
            "experimentVariant": "B"
        },
        token
    )
    uids = res.get("productIds", [])
    total = res.get("numberOfProducts", 0)
    all_uids.extend(uids)
    print(f"    -> Batch ab {from_idx}: {len(uids)} IDs (Gesamt: {len(all_uids)} / {total})")
    if not uids or len(all_uids) >= total:
        break
    from_idx += len(uids)

print("3/4 Lade Produktkarten (GTINs, Bilder, Preise) in 100er-Paketen...")
cards = []
for i in range(0, len(all_uids), 100):
    chunk = all_uids[i:i+100]
    part = post_json(
        "https://www.migros.ch/product-display/public/v4/product-cards",
        {"offerFilter": OFFER_FILTER, "productFilter": {"uids": chunk}},
        token
    )
    cards.extend(part)
    print(f"    -> {len(cards)} / {len(all_uids)} Karten geladen")

print("4/4 Lade Detaildaten (Rebsorten, Alkohol %, Speiseempfehlungen)...")
full_products = []
for idx, card in enumerate(cards, 1):
    mo_id = card.get("migrosOnlineId")
    detail = None
    if mo_id:
        try:
            detail = post_json(
                f"https://www.migros.ch/product-display/public/v1/products/mo/{mo_id}",
                {"offerFilter": OFFER_FILTER},
                token
            )
        except Exception:
            detail = None
    merged_item = detail if detail else card
    full_products.append(merged_item)
    if idx % 50 == 0 or idx == len(cards):
        print(f"    -> {idx} / {len(cards)} Details verarbeitet")
    time.sleep(0.05)

with open(OUT_RAW, "w", encoding="utf-8") as f:
    json.dump(full_products, f, ensure_ascii=False, indent=2)

# CloudKit-Export zum Abgleich laden
existing_by_ean = {}
existing_by_key = {}
if os.path.exists(CK_FILE):
    with open(CK_FILE, "r", encoding="utf-8") as f:
        raw_ck = json.load(f)
    ck_wines = raw_ck[0]["wines"] if isinstance(raw_ck, list) else raw_ck["wines"]
    for w in ck_wines:
        rname = make_record_name(w.get("producer", ""), w.get("name", ""), int(w.get("vintage") or 0))
        existing_by_key[rname] = w
        for b in str(w.get("barcode") or "").split(","):
            b_clean = b.strip()
            if b_clean:
                existing_by_ean[b_clean] = w

catalog_wines = []
existing_updates = []
seen_record_names = set()

for p in full_products:
    producer = (p.get("brand") or "").strip()
    clean_name, vintage = extract_vintage_and_clean_name(p.get("brandLine"), p.get("title"))
    if not clean_name:
        continue

    # Kochwein / Glühwein überspringen
    slugs = {s for b in p.get("breadcrumb", []) for s in b.get("slugs", [])}
    if "kochwein-sangria" in slugs and "sangria" not in clean_name.lower():
        continue

    type_raw = map_type(p.get("breadcrumb"), p.get("name"))
    region, country = parse_versioning(p.get("versioning"))

    info = p.get("productInformation") or {}
    main_info = info.get("mainInformation") or {}
    usage_info = info.get("usageInformation") or {}
    other_info = info.get("otherInformation") or {}

    alcohol = float(main_info.get("alcoholContent") or 0)
    grape = parse_grapes(main_info.get("ingredients"))
    food_pairings = parse_food_pairings(usage_info.get("usage"))
    gtins = [str(g).strip() for g in (p.get("gtins") or []) if str(g).strip()]
    barcode_str = ", ".join(dict.fromkeys(gtins))

    badges = {b.get("type") for b in (p.get("offer") or {}).get("badges", [])}
    dist = (other_info.get("distributorName") or "").lower()
    source = "denner" if ("DENNER" in badges or "denner" in dist) else "migros"
    source_id = str(p.get("migrosOnlineId") or p.get("uid") or "")

    img_obj = p.get("imageTransparent") or (p.get("images")[0] if p.get("images") else {})
    # «{stack}» ist ein Platzhalter von Migros für eine Bildgrösse. Der früher eingesetzte
    # Wert «mo-boxed/v-w-600-h-600» liefert Fehler 400 (geprüft 8.12.2026); ohne Platzhalter
    # kommt das Originalbild.
    img_url = (img_obj.get("url") or "").replace("{stack}/", "").replace("{stack}", "")

    rec_name = make_record_name(producer, clean_name, vintage)
    if rec_name in seen_record_names:
        continue
    seen_record_names.add(rec_name)

    # Prüfen, ob der Wein in CloudKit schon existiert
    matched_ck = existing_by_key.get(rec_name)
    if not matched_ck:
        for g in gtins:
            if g in existing_by_ean:
                matched_ck = existing_by_ean[g]
                break

    if matched_ck:
        old_eans = [x.strip() for x in str(matched_ck.get("barcode") or "").split(",") if x.strip()]
        new_eans = list(dict.fromkeys(old_eans + gtins))
        if new_eans != old_eans:
            existing_updates.append({
                "recordName": matched_ck["recordName"],
                "recordChangeTag": matched_ck["recordChangeTag"],
                "name": matched_ck["name"],
                "producer": matched_ck["producer"],
                "barcode": ", ".join(new_eans)
            })

    catalog_wines.append({
        "recordName": rec_name,
        "name": clean_name,
        "producer": producer,
        "vintage": vintage,
        "typeRaw": type_raw,
        "grape": grape,
        "region": region,
        "country": country,
        "alcoholPercent": alcohol,
        "foodPairings": food_pairings,
        "barcode": barcode_str,
        "source": source,
        "sourceID": source_id,
        "imageURL": img_url,
        "isNewForCloudKit": matched_ck is None,
        # Nur für merge_catalog.py (Preisdatei), nicht für CloudKit.
        "price": migros_price(p),
        "catalogMatch": preise.catalog_match(matched_ck),
    })

with open(OUT_CATALOG, "w", encoding="utf-8") as f:
    json.dump(catalog_wines, f, ensure_ascii=False, indent=2)

with open(OUT_CK_UPDATES, "w", encoding="utf-8") as f:
    json.dump(existing_updates, f, ensure_ascii=False, indent=2)

new_count = sum(1 for w in catalog_wines if w["isNewForCloudKit"])
with_gtin = sum(1 for w in catalog_wines if w["barcode"])
print("\n=== MIGROS / DENNER ABGLEICH FERTIG ===")
print(f"Geladene Weine gesamt:            {len(catalog_wines)}")
print(f"Davon mit echtem GTIN-Barcode:    {with_gtin}")
print(f"Neu für deinen CloudKit-Katalog:  {new_count}")
print(f"Bestehende CK-Weine mit neuem EAN:{len(existing_updates)}")
print(f"Dateien gespeichert in /root/wein_import/:")
print(f"  - {OUT_CATALOG}")
print(f"  - {OUT_CK_UPDATES}")
