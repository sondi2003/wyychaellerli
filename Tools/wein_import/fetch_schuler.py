"""Schuler: das ganze Weinsortiment über die Produktseiten des Shops.

Eine offene Schnittstelle gibt es nicht (/api/ ist laut robots.txt gesperrt). Die Liste der
Produkte steht in der Sitemap (https://www.schuler.ch/sitemap.xml, alle Seiten /p/…, auch
Zubehör und Pakete). Jede Produktseite trägt strukturierte Daten (JSON-LD «Product»): Name,
Artikelnummer, Bild, Preis je Flasche, Lagerstand, Weinsorte, Land, Traubensorte, Alkohol und
Inhalt. Jahrgang und Herkunft («Spanien, Mallorca») und die Speisen («Passt zu») stehen nur im
Text der Seite und werden dort gelesen (geprüft 12.12.2026).

Nicht geliefert: Produzent (Schuler nennt ihn nicht; der Katalog gleicht solche Weine über den
Namen ab, wie bei LANDI und Volg) und Strichcodes.

Aktionen: Schuler gewährt fast nur Mengenrabatt («Ab CHF 14.90» beim Kauf mehrerer Kartons).
Das ist kein Preis je Flasche; gezählt wird der Einzelpreis aus den strukturierten Daten, ohne
Aktion. Ausverkaufte Weine kommen ohne Preis.

Ausgabe wie bei LANDI: schuler_catalog_wines_ungeprueft.json (mit «price» und «catalogMatch»)
und schuler_existing_barcode_updates.json (immer leer). Danach gleicht dedupe_schuler.py ohne
Produzent über den Namen mit Katalog und übrigen Händlern ab; unsichere Fälle entscheidest du
in schuler_duplikate_vorschau.html. Schlüssel wie die App (preise.catalog_key).
"""
import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

import preise

BASE_DIR = os.environ.get("WEIN_IMPORT_DIR", "/root/wein_import")
OUT_RAW = os.path.join(BASE_DIR, "schuler_raw.json")
# Erst dedupe_schuler.py schreibt daraus schuler_catalog_wines.json für merge_catalog.py.
OUT_CATALOG = os.path.join(BASE_DIR, "schuler_catalog_wines_ungeprueft.json")
OUT_CK_UPDATES = os.path.join(BASE_DIR, "schuler_existing_barcode_updates.json")
CK_FILE = os.path.join(BASE_DIR, "cloudkit_weine.json")

RETAILER = "schuler"
SHOP_URL = "https://www.schuler.ch"
SITEMAP_URL = f"{SHOP_URL}/sitemap.xml"
HEADERS = {
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
}
# Eine Seite nach der anderen, mit Pause: rund 600 Seiten, gut 8 Minuten.
PAGE_PAUSE = 0.6
RATE_LIMIT_WAITS = (10, 30, 60, 120)

# Weinsorte -> Weintyp der App. Dessertwein, Orangewein, Alkoholfreies, Spirituosen und
# Zubehör bleiben draussen.
TYPE_BY_SORT = {
    "rotwein": "red",
    "weisswein": "white",
    "roséwein": "rose",
    "rosewein": "rose",
    "schaumwein": "sparkling",
    "schaumweine": "sparkling",
    "champagner": "sparkling",
}

COUNTRY_NORMALIZE = {"vereinigte staaten": "USA", "usa": "USA"}

# Standardflasche zuerst, siehe main().
SIZE_RANK = {750: 0}

# Bezeichnungen der Tabelle unter dem Preis, in der Reihenfolge der Seite.
FACT_LABELS = ("Traubensorte", "Herkunft", "Jahrgang", "Weinstil", "Alkoholgehalt",
               "Serviertemperatur", "Geniessen bis", "Ausbau in Barrique", "Flasche")


def fetch(url: str) -> str:
    """Mit Wartezeit bei 429 (zu viele Abfragen) und bei Netzfehlern."""
    waits = list(RATE_LIMIT_WAITS)
    while True:
        try:
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=30) as resp:
                return resp.read().decode("utf-8", errors="replace")
        except urllib.error.HTTPError as exc:
            if exc.code == 404 or exc.code != 429 or not waits:
                raise
            wait = waits.pop(0)
            print(f"    (Shop bremst, warte {wait} s)", flush=True)
            time.sleep(wait)
        except urllib.error.URLError:
            if not waits:
                raise
            time.sleep(waits.pop(0))


def product_urls() -> list:
    xml = fetch(SITEMAP_URL)
    urls = re.findall(r"<loc>\s*([^<\s]+/p/[^<\s]+)\s*</loc>", xml)
    return list(dict.fromkeys(urls))


def json_ld_product(page: str) -> dict | None:
    for block in re.findall(r"<script[^>]*ld\+json[^>]*>(.*?)</script>", page, re.S):
        try:
            data = json.loads(block)
        except ValueError:
            continue
        for node in data.get("@graph", [data]) if isinstance(data, dict) else []:
            if node.get("@type") == "Product":
                return node
    return None


def page_lines(page: str) -> list:
    text = re.sub(r"<script.*?</script>|<style.*?</style>", "", page, flags=re.S)
    text = html.unescape(re.sub(r"<[^>]+>", "\n", text))
    return [line.strip() for line in text.split("\n") if line.strip()]


def facts(lines: list) -> dict:
    """Tabelle nach «Art.-Nr.»: Bezeichnung auf einer Zeile, Wert auf der nächsten."""
    start = next((i for i, l in enumerate(lines) if l.startswith("Art.-Nr.")), None)
    if start is None:
        return {}
    out = {}
    for i in range(start + 1, min(start + 40, len(lines) - 1)):
        if lines[i] in FACT_LABELS and lines[i] not in out:
            out[lines[i]] = lines[i + 1]
    return out


def food_pairings(lines: list) -> list:
    """Zeile nach «Passt zu»: «Grillgerichte, Lamm, gegrilltes Gemüse, Wild und reife Hartkäse»."""
    for i, line in enumerate(lines[:-1]):
        if line == "Passt zu":
            parts = re.split(r",| und ", lines[i + 1])
            return [p.strip() for p in parts if p.strip()][:8]
    return []


def prop(product: dict, name: str):
    for p in product.get("additionalProperty") or []:
        if p.get("name") == name:
            return p.get("value")
    return None


def clean_name(name: str, vintage: int) -> str:
    """«El Principio 2021» -> «El Principio»."""
    name = (name or "").strip()
    if vintage:
        name = re.sub(rf"\s+{vintage}$", "", name)
    return name.strip()


def main() -> int:
    print("1/4 Lade Liste der Produkte...", flush=True)
    try:
        urls = product_urls()
    except (urllib.error.URLError, ValueError) as exc:
        print(f"!!! Sitemap nicht geladen: {exc}")
        return 1
    if not urls:
        print("!!! Keine Produkte in der Sitemap – Shop umgestellt?")
        return 1
    print(f"    -> {len(urls)} Produktseiten", flush=True)

    print("2/4 Lade Produktseiten...", flush=True)
    raw, failed = [], 0
    for n, url in enumerate(urls, 1):
        try:
            page = fetch(url)
        except (urllib.error.URLError, ValueError):
            failed += 1
            continue
        product = json_ld_product(page)
        if product:
            lines = page_lines(page)
            raw.append({"url": url, "product": product, "facts": facts(lines), "food": food_pairings(lines)})
        if n % 100 == 0 or n == len(urls):
            print(f"    -> {n}/{len(urls)}", flush=True)
        time.sleep(PAGE_PAUSE)
    # Fällt mehr als ein Zehntel aus, stimmt etwas nicht: lieber diese Woche auslassen.
    if failed > len(urls) // 10:
        print(f"!!! {failed} von {len(urls)} Seiten nicht geladen – Abbruch.")
        return 1
    with open(OUT_RAW, "w", encoding="utf-8") as f:
        json.dump(raw, f, ensure_ascii=False, indent=2)

    print("3/4 Lade CloudKit-Bestand...", flush=True)
    by_key, by_source = {}, {}
    if os.path.exists(CK_FILE):
        with open(CK_FILE, "r", encoding="utf-8") as f:
            raw_ck = json.load(f)
        ck_wines = raw_ck[0]["wines"] if isinstance(raw_ck, list) else raw_ck["wines"]
        for w in ck_wines:
            by_key[preise.catalog_key(w.get("producer", ""), w.get("name", ""), int(w.get("vintage") or 0))] = w
            if RETAILER in str(w.get("source", "")).split(",") and w.get("sourceID"):
                by_source[str(w["sourceID"]).strip()] = w
    else:
        print("    -> cloudkit_weine.json fehlt: jeder Wein gilt als neu.")

    print("4/4 Bereinige Schuler-Weine...", flush=True)
    items = []
    skipped = 0
    for r in raw:
        product = r["product"]
        type_raw = TYPE_BY_SORT.get(str(prop(product, "Weinsorte") or "").strip().lower(), "")
        if not type_raw:
            skipped += 1
            continue
        size = int(round(preise.to_float(prop(product, "Inhalt")) * 10)) or 750
        items.append((r, type_raw, size))
    # Standardflaschen zuerst: Gibt es denselben Wein in 50 cl und 75 cl, steht im Katalog
    # die 75-cl-Flasche (Bild, Artikelnummer); die Preise wählt merge_catalog.py.
    items.sort(key=lambda x: SIZE_RANK.get(x[2], 1))

    catalog, seen = [], {}
    for r, type_raw, size in items:
        product, fact = r["product"], r["facts"]
        vintage = int(re.sub(r"\D", "", fact.get("Jahrgang", ""))[:4] or 0)
        name = clean_name(product.get("name"), vintage)
        origin = [x.strip() for x in fact.get("Herkunft", "").split(",") if x.strip()]
        country = str(prop(product, "Land") or (origin[0] if origin else "")).strip()
        country = COUNTRY_NORMALIZE.get(country.lower(), country)
        # «Kanton Wallis» -> «Wallis», wie die Schweizer Regionen im Katalog heissen.
        region = ", ".join(re.sub(r"^Kanton\s+", "", x) for x in origin[1:])
        alc = preise.to_float(re.sub(r"[^\d.,]", "", str(prop(product, "Alkoholgehalt") or fact.get("Alkoholgehalt", ""))))
        grapes = str(prop(product, "Traubensorte") or fact.get("Traubensorte", "")).strip()
        offer = product.get("offers") or {}
        if isinstance(offer, list):
            offer = offer[0] if offer else {}
        in_stock = str(offer.get("availability", "")).endswith("InStock")
        # Mit Mengenrabatt ist es ein «AggregateOffer»: lowPrice gilt erst ab 12 Flaschen,
        # highPrice ist der Preis für eine Flasche («Ab 1 Flasche»).
        single = offer.get("price") if offer.get("price") is not None else offer.get("highPrice")
        price = preise.price_entry(RETAILER, single, size_ml=size, url=r["url"]) if in_stock else None
        rec_name = preise.catalog_key("", name, vintage)

        if rec_name in seen:
            # Andere Flaschengrösse desselben Weins: nur der Preis zählt noch.
            if price:
                catalog.append(dict(seen[rec_name], price=price))
            continue

        sku = str(product.get("sku") or "")
        matched = by_source.get(sku) or by_key.get(rec_name)
        images = product.get("image") or []
        if isinstance(images, str):
            images = [images]
        entry = {
            "recordName": rec_name,
            "name": name,
            "producer": "",
            "vintage": vintage,
            "typeRaw": type_raw,
            "grape": grapes,
            "region": region,
            "country": country,
            "alcoholPercent": alc if 0 < alc < 30 else 0.0,
            "foodPairings": r["food"],
            "barcode": "",
            "source": RETAILER,
            "sourceID": sku,
            "imageURL": images[0] if images else "",
            "isNewForCloudKit": matched is None,
            "catalogMatch": preise.catalog_match(matched),
        }
        seen[rec_name] = entry
        catalog.append(dict(entry, price=price))

    with open(OUT_CATALOG, "w", encoding="utf-8") as f:
        json.dump(catalog, f, ensure_ascii=False, indent=2)
    with open(OUT_CK_UPDATES, "w", encoding="utf-8") as f:
        json.dump([], f)

    unique = list(seen.values())
    prices = [w["price"] for w in catalog if w.get("price")]
    print("\n=== SCHULER ABGLEICH FERTIG ===")
    print(f"Seiten:                           {len(urls)} (nicht geladen: {failed})")
    print(f"Weine:                            {len(unique)} (ausgelassen: {skipped})")
    print(f"Neu für deinen CloudKit-Katalog:  {sum(1 for w in unique if w['isNewForCloudKit'])}")
    print(f"Preise:                           {len(prices)}")
    print(f"Gespeichert unter: {OUT_CATALOG}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
