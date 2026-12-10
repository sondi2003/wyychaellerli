"""Rutishauser-DiVino: das ganze Weinsortiment über die Shop-Schnittstelle (GraphQL).

Die Schnittstelle des Shops (Magento) liefert je Wein Produzent, Jahrgang, Rebsorten (als
Nummern, übersetzt über customAttributeMetadata), Region, Land (über die Kategorie
«laender/regionen-…»), Alkohol, Flaschengrösse, Lagerstand, Normal- und Aktionspreis samt
Zeitraum. Strichcodes liefert sie nicht (Feld «ean» immer leer, geprüft 10.12.2026), Speisen
auch nicht.

Aktion: Ein «special_price» mit Ende innerhalb eines Jahres ist eine Aktion (mit promoFrom /
promoUntil). Ein Ende in weiter Ferne (2030, 2035, 9999) ist ein dauerhaft gesenkter Preis:
keine Aktion; der alte Preis steht trotzdem als regularPrice drin (die App streicht ihn nur bei
einer Aktion durch). Süsswein, Portwein und Alkoholfreies bleiben draussen.

Ausverkaufte Weine kommen in den Katalog, aber ohne Preis; merge_catalog.py markiert ihren
Preis dann als «nicht mehr erhältlich».

Ausgabe wie die übrigen Händler: divino_catalog_wines.json (mit «price» und «catalogMatch»)
und divino_existing_barcode_updates.json (immer leer: keine Strichcodes). Schlüssel wie die
App (preise.catalog_key).
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request
from datetime import date, datetime, timedelta, timezone

import preise

BASE_DIR = os.environ.get("WEIN_IMPORT_DIR", "/root/wein_import")
OUT_RAW = os.path.join(BASE_DIR, "divino_raw.json")
OUT_CATALOG = os.path.join(BASE_DIR, "divino_catalog_wines.json")
OUT_CK_UPDATES = os.path.join(BASE_DIR, "divino_existing_barcode_updates.json")
CK_FILE = os.path.join(BASE_DIR, "cloudkit_weine.json")

RETAILER = "divino"
GRAPHQL_URL = "https://api.rutishauser-divino.ch/graphql"
SHOP_URL = "https://www.rutishauser-divino.ch"
WINE_CATEGORY = "MjA5OQ=="  # Kategorie «Wein», alle Weine
HEADERS = {
    "Content-Type": "application/json",
    "Store": "de",
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
}
PAGE_SIZE = 100
PROMO_LABEL = "Aktion"
# Ein Aktionsende weiter weg als das gilt als dauerhaft gesenkter Preis.
PROMO_MAX_DAYS = 366

PRODUCTS_QUERY = """
query($pageSize: Int!, $currentPage: Int!) {
  products(filter: { category_uid: { eq: "%s" } }, pageSize: $pageSize, currentPage: $currentPage) {
    total_count
    page_info { total_pages }
    items {
      sku name url_key jahrgang produzent rebsorte alcohol_content stock_status
      amount { value }
      area { name }
      categories { name url_path }
      special_price special_from_date special_to_date
      price_range { minimum_price { regular_price { value } final_price { value } } }
      image { url }
    }
  }
}
""" % WINE_CATEGORY

GRAPES_QUERY = """
{ customAttributeMetadata(attributes: [{ attribute_code: "rebsorte", entity_type: "4" }]) {
    items { attribute_options { label value } } } }
"""

# Erste Kategorie eines Weins -> Weintyp der App. Süsswein und Übriges (Portwein,
# alkoholfreier Schaumwein) bleiben draussen.
TYPE_BY_CATEGORY = {
    "rotwein": "red",
    "weisswein": "white",
    "rosewein": "rose",
    "champagner-und-sekt": "sparkling",
}

COUNTRY_NORMALIZE = {"vereinigte staaten": "USA", "usa": "USA"}

# Standardflasche zuerst, siehe main().
SIZE_RANK = {750: 0}


def graphql(query: str, variables: dict | None = None) -> dict:
    payload = json.dumps({"query": query, "variables": variables or {}}).encode("utf-8")
    req = urllib.request.Request(GRAPHQL_URL, data=payload, headers=HEADERS, method="POST")
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    if data.get("errors"):
        raise RuntimeError(data["errors"][0].get("message", "GraphQL-Fehler"))
    return data["data"]


def iso_day(value: str | None) -> str | None:
    """«2026-12-31 23:59:59» -> «2026-12-31»."""
    if not value:
        return None
    try:
        return datetime.strptime(value[:10], "%Y-%m-%d").date().isoformat()
    except ValueError:
        return None


def country_and_region(item: dict) -> tuple:
    """Land aus «laender/regionen-italien», Region aus dem Feld area oder der Kategorie darunter."""
    country, region = "", (item.get("area") or {}).get("name") or ""
    for cat in item.get("categories") or []:
        path = cat.get("url_path") or ""
        if path.startswith("laender/regionen-"):
            depth = path.count("/")
            if depth == 1:
                country = cat.get("name") or ""
            elif depth == 2 and not region:
                region = cat.get("name") or ""
    country = COUNTRY_NORMALIZE.get(country.lower(), country)
    return country, region


def price_of(item: dict, today: date):
    if item.get("stock_status") != "IN_STOCK":
        return None
    p = item["price_range"]["minimum_price"]
    regular = preise.to_float(p["regular_price"]["value"])
    final = preise.to_float(p["final_price"]["value"])
    size_ml = int(round(preise.to_float((item.get("amount") or {}).get("value")) * 1000))
    url = f"{SHOP_URL}/{item.get('url_key')}/"
    until = iso_day(item.get("special_to_date"))
    is_promo = (final < regular and until is not None
                and date.fromisoformat(until) - today <= timedelta(days=PROMO_MAX_DAYS))
    return preise.price_entry(
        RETAILER, final, regular=regular, promo=is_promo, label=PROMO_LABEL,
        promo_from=iso_day(item.get("special_from_date")) if is_promo else None,
        promo_until=until if is_promo else None, size_ml=size_ml, url=url)


def main() -> int:
    print("1/4 Lade Rebsorten...")
    try:
        options = graphql(GRAPES_QUERY)["customAttributeMetadata"]["items"][0]["attribute_options"]
        grape_names = {str(o["value"]): o["label"] for o in options}
    except (urllib.error.URLError, RuntimeError, KeyError, IndexError) as exc:
        print(f"!!! Rebsorten nicht geladen: {exc}")
        return 1
    print(f"    -> {len(grape_names)} Rebsorten")

    print("2/4 Lade Weine...")
    items, page = [], 1
    try:
        while True:
            data = graphql(PRODUCTS_QUERY, {"pageSize": PAGE_SIZE, "currentPage": page})["products"]
            items.extend(data["items"])
            print(f"    -> Seite {page}/{data['page_info']['total_pages']}, {len(items)} von {data['total_count']}")
            if page >= data["page_info"]["total_pages"]:
                break
            page += 1
            time.sleep(0.3)
    except (urllib.error.URLError, RuntimeError, KeyError) as exc:
        print(f"!!! Abruf abgebrochen: {exc}")
        return 1
    if not items:
        print("!!! Keine Weine erhalten – Schnittstelle geändert?")
        return 1
    with open(OUT_RAW, "w", encoding="utf-8") as f:
        json.dump(items, f, ensure_ascii=False, indent=2)

    print("3/4 Lade CloudKit-Bestand...")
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

    print("4/4 Bereinige DiVino-Weine...")
    today = datetime.now(timezone.utc).date()
    # Standardflaschen zuerst: Gibt es denselben Wein in 50 cl und 75 cl, steht im Katalog
    # die 75-cl-Flasche (Bild, Artikelnummer); die Preise wählt merge_catalog.py.
    items.sort(key=lambda i: SIZE_RANK.get(int(round(preise.to_float((i.get("amount") or {}).get("value")) * 1000)), 1))
    catalog, seen, skipped = [], {}, []
    for item in items:
        cats = item.get("categories") or []
        type_raw = TYPE_BY_CATEGORY.get(cats[0].get("url_path") if cats else "", "")
        if not type_raw:
            skipped.append(item.get("name"))
            continue
        producer = (item.get("produzent") or "").strip()
        name = (item.get("name") or "").strip()
        vintage = int(item.get("jahrgang") or 0)
        grapes = [grape_names.get(g.strip(), "") for g in str(item.get("rebsorte") or "").split(",") if g.strip()]
        country, region = country_and_region(item)
        alc = preise.to_float(item.get("alcohol_content"))
        rec_name = preise.catalog_key(producer, name, vintage)
        price = price_of(item, today)

        if rec_name in seen:
            # Andere Flaschengrösse desselben Weins: nur der Preis zählt noch.
            if price:
                catalog.append(dict(seen[rec_name], price=price))
            continue

        matched = by_source.get(str(item.get("sku"))) or by_key.get(rec_name)
        entry = {
            "recordName": rec_name,
            "name": name,
            "producer": producer,
            "vintage": vintage,
            "typeRaw": type_raw,
            "grape": ", ".join(g for g in grapes if g),
            "region": region,
            "country": country,
            "alcoholPercent": alc if 0 < alc < 30 else 0.0,
            "foodPairings": [],
            "barcode": "",
            "source": RETAILER,
            "sourceID": str(item.get("sku") or ""),
            "imageURL": (item.get("image") or {}).get("url") or "",
            "isNewForCloudKit": matched is None,
            "catalogMatch": preise.catalog_match(matched),
        }
        seen[rec_name] = entry
        catalog.append(dict(entry, price=price))

    with open(OUT_CATALOG, "w", encoding="utf-8") as f:
        json.dump(catalog, f, ensure_ascii=False, indent=2)
    with open(OUT_CK_UPDATES, "w", encoding="utf-8") as f:
        json.dump([], f)

    wines = list(seen.values())
    prices = [w["price"] for w in catalog if w.get("price")]
    print("\n=== RUTISHAUSER-DIVINO ABGLEICH FERTIG ===")
    print(f"Weine:                            {len(wines)} (ausgelassen: {len(skipped)})")
    print(f"Neu für deinen CloudKit-Katalog:  {sum(1 for w in wines if w['isNewForCloudKit'])}")
    print(f"Preise:                           {len(prices)}, davon Aktion {sum(1 for p in prices if p['isPromo'])}")
    print(f"Gespeichert unter: {OUT_CATALOG}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
