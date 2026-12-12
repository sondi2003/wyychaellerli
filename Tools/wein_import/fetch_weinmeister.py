"""Weinmeister: das ganze Weinsortiment über die Shop-Schnittstelle (Shopify).

Die Sammlung «alle-weine» liefert über /products.json je Wein Titel (mit Jahrgang), Produzent
(vendor), Weinart (product_type) und Tags der Form «schlüssel:wert»: produzent, jahrgang,
traube (mehrfach), land, region, unterregion, alkohol, flasche (nur bei anderer Grösse als
75 cl). Je Produkt gibt es genau eine Variante mit Preis, Streichpreis und Lagerstand
(geprüft 12.12.2026: 1'671 Produkte). Den Strichcode liefert erst /products/<handle>.js.

Strichcodes: Rund die Hälfte sind hauseigene Codes (2050… + Artikelnummer, GS1-Bereich 20–29
für den Laden selbst). Die stehen nur auf dem Etikett des Ladens und können bei einem anderen
Händler einen anderen Wein meinen; sie gehen deshalb nicht in den Katalog. Echte Codes des
Herstellers schon.

Aktion: Ein Streichpreis (compare_at_price) über dem Preis wird als regularPrice mitgegeben,
aber nicht als Aktion bezeichnet; ob er deutlich genug ist, entscheidet die App (wie bei den
übrigen Händlern ohne eigenes Aktionskennzeichen). Spirituosen, Süssweine, Porto & Co.,
Delikatessen und Alkoholfreies bleiben draussen.

Ausgabe wie die übrigen Händler: weinmeister_catalog_wines.json (mit «price» und
«catalogMatch») und weinmeister_existing_barcode_updates.json. Schlüssel wie die App
(preise.catalog_key).
"""
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

import preise

BASE_DIR = os.environ.get("WEIN_IMPORT_DIR", "/root/wein_import")
OUT_RAW = os.path.join(BASE_DIR, "weinmeister_raw.json")
OUT_CATALOG = os.path.join(BASE_DIR, "weinmeister_catalog_wines.json")
OUT_CK_UPDATES = os.path.join(BASE_DIR, "weinmeister_existing_barcode_updates.json")
# Schon geholte Strichcodes je Variante; nie löschen, sonst holt der nächste Lauf wieder alle
# (rund 1'600 Abfragen, wegen der Bremse des Shops rund eine halbe Stunde).
BARCODE_CACHE = os.path.join(BASE_DIR, "weinmeister_strichcodes.json")
CK_FILE = os.path.join(BASE_DIR, "cloudkit_weine.json")

RETAILER = "weinmeister"
SHOP_URL = "https://weinmeister.ch"
COLLECTION_URL = f"{SHOP_URL}/collections/alle-weine/products.json"
# Ohne «Accept: application/json»: damit antwortet der Shop mit 403 (geprüft 12.12.2026).
HEADERS = {
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
}
PAGE_SIZE = 250
# Der Shop bremst ab wenigen Abfragen pro Sekunde (429, geprüft 12.12.2026): die Strichcodes
# deshalb nacheinander, mit Pause, und bei 429 länger warten.
BARCODE_PAUSE = 1.0
RATE_LIMIT_WAITS = (10, 30, 60, 120)
# Mehr Strichcodes pro Lauf nicht; der Rest kommt nächste Woche dran.
BARCODE_MAX_PER_RUN = 2500

TYPE_BY_PRODUCT_TYPE = {
    "rotwein": "red",
    "weisswein": "white",
    "roséwein": "rose",
    "rosewein": "rose",
    "schaumwein": "sparkling",
}

COUNTRY_NORMALIZE = {"vereinigte staaten": "USA", "usa": "USA"}

# Standardflasche zuerst, siehe main().
SIZE_RANK = {750: 0}


def fetch_json(url: str):
    """Mit Wartezeit bei 429 (zu viele Abfragen) und bei Netzfehlern."""
    waits = list(RATE_LIMIT_WAITS)
    while True:
        try:
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=30) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            if exc.code != 429 or not waits:
                raise
            wait = waits.pop(0)
            retry_after = exc.headers.get("Retry-After") if exc.headers else None
            if retry_after and retry_after.isdigit():
                wait = max(wait, int(retry_after))
            print(f"    (Shop bremst, warte {wait} s)", flush=True)
            time.sleep(wait)
        except urllib.error.URLError:
            if not waits:
                raise
            time.sleep(waits.pop(0))


def tags_of(product: dict) -> dict:
    """«traube:Merlot», «land:Frankreich» … -> {"traube": ["Merlot"], "land": ["Frankreich"]}."""
    meta: dict = {}
    for tag in product.get("tags") or []:
        if ":" in tag:
            key, value = tag.split(":", 1)
            meta.setdefault(key.strip().lower(), []).append(value.strip())
    return meta


def first(meta: dict, key: str) -> str:
    values = meta.get(key) or []
    return values[0] if values else ""


def size_ml(meta: dict) -> int:
    """Tag «flasche:1500 ml»; ohne Tag die Standardflasche."""
    m = re.search(r"(\d+(?:[.,]\d+)?)\s*(ml|cl|l)\b", first(meta, "flasche").lower())
    if not m:
        return 750
    amount = float(m.group(1).replace(",", "."))
    return int(round(amount * {"ml": 1, "cl": 10, "l": 1000}[m.group(2)]))


def clean_name(title: str, vintage: int) -> str:
    """Titel ohne Jahrgang bzw. «NV» am Ende: «Yvorne Ligne Prestige 2024» -> «Yvorne Ligne Prestige»."""
    name = (title or "").strip()
    if vintage:
        name = re.sub(rf"\s+{vintage}$", "", name)
    name = re.sub(r"\s+(NV|N\.V\.)$", "", name, flags=re.I)
    return name.strip()


def clean_producer(product: dict, meta: dict) -> str:
    """«Domaine Tollot-Beaut / Nathalie Tollot» -> «Domaine Tollot-Beaut»: der Zusatz nach dem
    Schrägstrich ist die Familie oder Person und steht bei keinem anderen Händler."""
    producer = first(meta, "produzent") or product.get("vendor") or ""
    return producer.split(" / ")[0].strip()


def real_gtin(code: str) -> str:
    """Nur Codes des Herstellers; hauseigene (GS1-Bereich 20–29) bleiben draussen."""
    code = re.sub(r"\D", "", code or "")
    if len(code) not in (8, 12, 13, 14):
        return ""
    if len(code) == 13 and code[0] == "2":
        return ""
    return code


def barcode_of(handle: str) -> str | None:
    """Rohcode der ersten Variante; None, wenn die Abfrage scheitert (nächstes Mal nochmals)."""
    try:
        data = fetch_json(f"{SHOP_URL}/products/{handle}.js")
    except (urllib.error.URLError, ValueError):
        return None
    variants = data.get("variants") or []
    return str(variants[0].get("barcode") or "") if variants else ""


def load_barcodes(wines: list) -> list:
    """Strichcode je Wein, aus dem Merkzettel oder einzeln vom Shop."""
    cache = {}
    if os.path.exists(BARCODE_CACHE):
        with open(BARCODE_CACHE, "r", encoding="utf-8") as f:
            cache = json.load(f)
    key = lambda w: str(((w[0].get("variants") or [{}])[0]).get("id") or w[0].get("id"))
    unknown = [w for w in wines if key(w) not in cache]
    missing = unknown[:BARCODE_MAX_PER_RUN]
    later = f", {len(unknown) - len(missing)} erst nächste Woche" if len(unknown) > len(missing) else ""
    print(f"    -> {len(wines) - len(unknown)} bekannt, {len(missing)} neu zu holen{later}", flush=True)
    failed = 0
    for n, w in enumerate(missing, 1):
        code = barcode_of(w[0].get("handle"))
        if code is None:
            failed += 1
        else:
            cache[key(w)] = code
        if n % 100 == 0 or n == len(missing):
            print(f"    -> {n}/{len(missing)}", flush=True)
            with open(BARCODE_CACHE, "w", encoding="utf-8") as f:
                json.dump(cache, f, indent=0)
        time.sleep(BARCODE_PAUSE)
    if failed:
        print(f"    -> {failed} nicht erhalten, nächster Lauf versucht es nochmals")
    return [real_gtin(cache.get(key(w), "")) for w in wines]


def price_of(product: dict, size: int):
    variant = (product.get("variants") or [{}])[0]
    if not variant.get("available"):
        return None
    price = preise.to_float(variant.get("price"))
    regular = preise.to_float(variant.get("compare_at_price"))
    url = f"{SHOP_URL}/products/{product.get('handle')}"
    return preise.price_entry(RETAILER, price, regular=regular, size_ml=size, url=url)


def main() -> int:
    print("1/4 Lade Weine...", flush=True)
    products, page = [], 1
    try:
        while True:
            batch = fetch_json(f"{COLLECTION_URL}?limit={PAGE_SIZE}&page={page}").get("products", [])
            if not batch:
                break
            products.extend(batch)
            print(f"    -> Seite {page}, {len(products)} Produkte", flush=True)
            page += 1
            time.sleep(0.3)
    except (urllib.error.URLError, ValueError) as exc:
        print(f"!!! Abruf abgebrochen: {exc}")
        return 1
    if not products:
        print("!!! Keine Weine erhalten – Schnittstelle geändert?")
        return 1

    wines = []
    skipped = 0
    for product in products:
        type_raw = TYPE_BY_PRODUCT_TYPE.get((product.get("product_type") or "").strip().lower(), "")
        meta = tags_of(product)
        alc = preise.to_float(first(meta, "alkohol").replace("%", ""))
        if not type_raw or "non-alcoholic" in (product.get("title") or "").lower() or 0 < alc < 1:
            skipped += 1
            continue
        wines.append((product, meta, type_raw, alc))

    print(f"2/4 Lade Strichcodes für {len(wines)} Weine...", flush=True)
    codes = load_barcodes(wines)
    print(f"    -> {sum(1 for c in codes if c)} mit Strichcode des Herstellers")
    with open(OUT_RAW, "w", encoding="utf-8") as f:
        json.dump([dict(w[0], barcode=c) for w, c in zip(wines, codes)], f, ensure_ascii=False, indent=2)

    print("3/4 Lade CloudKit-Bestand...")
    by_key, by_ean, by_source = {}, {}, {}
    if os.path.exists(CK_FILE):
        with open(CK_FILE, "r", encoding="utf-8") as f:
            raw_ck = json.load(f)
        ck_wines = raw_ck[0]["wines"] if isinstance(raw_ck, list) else raw_ck["wines"]
        for w in ck_wines:
            by_key[preise.catalog_key(w.get("producer", ""), w.get("name", ""), int(w.get("vintage") or 0))] = w
            for b in str(w.get("barcode") or "").split(","):
                if b.strip():
                    by_ean[b.strip()] = w
            if RETAILER in str(w.get("source", "")).split(",") and w.get("sourceID"):
                by_source[str(w["sourceID"]).strip()] = w
    else:
        print("    -> cloudkit_weine.json fehlt: jeder Wein gilt als neu.")

    print("4/4 Bereinige Weinmeister-Weine...")
    # Standardflaschen zuerst: Gibt es denselben Wein in 37.5 cl und 75 cl, steht im Katalog
    # die 75-cl-Flasche (Bild, Artikelnummer); die Preise wählt merge_catalog.py.
    order = sorted(range(len(wines)), key=lambda i: SIZE_RANK.get(size_ml(wines[i][1]), 1))
    catalog, seen, updates = [], {}, {}
    for i in order:
        product, meta, type_raw, alc = wines[i]
        code = codes[i]
        size = size_ml(meta)
        vintage = int(re.sub(r"\D", "", first(meta, "jahrgang")) or 0)
        producer = clean_producer(product, meta)
        name = clean_name(product.get("title"), vintage)
        country = first(meta, "land")
        country = COUNTRY_NORMALIZE.get(country.lower(), country)
        rec_name = preise.catalog_key(producer, name, vintage)
        price = price_of(product, size)
        variant = (product.get("variants") or [{}])[0]
        source_id = str(variant.get("sku") or product.get("id") or "")

        if rec_name in seen:
            # Andere Flaschengrösse desselben Weins: nur der Preis und der Strichcode zählen noch.
            if code and code not in seen[rec_name]["barcode"].split(", "):
                seen[rec_name]["barcode"] = ", ".join(x for x in [seen[rec_name]["barcode"], code] if x)
            if price:
                catalog.append(dict(seen[rec_name], price=price))
            continue

        matched = by_source.get(source_id) or (by_ean.get(code) if code else None) or by_key.get(rec_name)
        if matched and code:
            old = [x.strip() for x in str(matched.get("barcode") or "").split(",") if x.strip()]
            if code not in old:
                prev = updates.get(matched["recordName"])
                merged = list(dict.fromkeys((prev["barcode"].split(", ") if prev else old) + [code]))
                updates[matched["recordName"]] = {
                    "recordName": matched["recordName"],
                    "recordChangeTag": matched.get("recordChangeTag"),
                    "name": matched.get("name", ""),
                    "producer": matched.get("producer", ""),
                    "barcode": ", ".join(merged),
                }
        images = product.get("images") or []
        entry = {
            "recordName": rec_name,
            "name": name,
            "producer": producer,
            "vintage": vintage,
            "typeRaw": type_raw,
            "grape": ", ".join(meta.get("traube") or []),
            "region": first(meta, "region"),
            "country": country,
            "alcoholPercent": alc if 0 < alc < 30 else 0.0,
            "foodPairings": [],
            "barcode": code,
            "source": RETAILER,
            "sourceID": source_id,
            "imageURL": images[0].get("src", "") if images else "",
            "isNewForCloudKit": matched is None,
            "catalogMatch": preise.catalog_match(matched),
        }
        seen[rec_name] = entry
        catalog.append(dict(entry, price=price))

    # Strichcodes weiterer Grössen stehen erst nach der Schleife fest: in alle Zeilen übernehmen.
    for row in catalog:
        row["barcode"] = seen[row["recordName"]]["barcode"]

    with open(OUT_CATALOG, "w", encoding="utf-8") as f:
        json.dump(catalog, f, ensure_ascii=False, indent=2)
    with open(OUT_CK_UPDATES, "w", encoding="utf-8") as f:
        json.dump(list(updates.values()), f, ensure_ascii=False, indent=2)

    unique = list(seen.values())
    prices = [w["price"] for w in catalog if w.get("price")]
    print("\n=== WEINMEISTER ABGLEICH FERTIG ===")
    print(f"Weine:                            {len(unique)} (ausgelassen: {skipped})")
    print(f"Neu für deinen CloudKit-Katalog:  {sum(1 for w in unique if w['isNewForCloudKit'])}")
    print(f"Bestehende CK-Weine mit neuem EAN:{len(updates)}")
    print(f"Preise:                           {len(prices)}, davon mit Streichpreis {sum(1 for p in prices if p['regularPrice'])}")
    print(f"Gespeichert unter: {OUT_CATALOG}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
