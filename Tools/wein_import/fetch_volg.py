"""Volg: die Aktionsweine des Monats aus dem Weinshop.

Volg zeigt online nur die Weinaktionen des laufenden Monats (Dezember 2026: 9 Weine), kein
ganzes Sortiment. Dafür sind die Angaben vollständig: Produzent, Jahrgang, Strichcode, Region,
Rebsorte, Alkohol, «Passt zu», Aktions- und Normalpreis, und im Titel der Liste der
Aktionszeitraum («Weinaktionen im Dezember 30.11. bis 02.01.27»).

Endet eine Aktion, verschwindet der Wein von der Seite. Er bleibt dann mit seinem
**Normalpreis** stehen (entschieden 10.12.2026): Im Laden gibt es ihn meist weiter, und kommt
er wieder in eine Aktion, ändert sich nur der Preis. Dafür merkt sich das Skript jeden je
gesehenen Wein in volg_bekannt.json – diese Datei nie löschen.

Ausgabe wie die übrigen Händler: volg_catalog_wines.json (mit «price» und «catalogMatch» für
merge_catalog.py) und volg_existing_barcode_updates.json. Schlüssel wie die App
(preise.catalog_key), nicht wie die älteren Händler-Skripte.
"""
import html as html_lib
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from datetime import date, datetime, timezone

import preise

BASE_DIR = os.environ.get("WEIN_IMPORT_DIR", "/root/wein_import")
OUT_RAW = os.path.join(BASE_DIR, "volg_raw.json")
OUT_CATALOG = os.path.join(BASE_DIR, "volg_catalog_wines.json")
OUT_CK_UPDATES = os.path.join(BASE_DIR, "volg_existing_barcode_updates.json")
# Alle je gesehenen Volg-Weine mit Normalpreis; nie löschen (siehe oben).
KNOWN_FILE = os.path.join(BASE_DIR, "volg_bekannt.json")
CK_FILE = os.path.join(BASE_DIR, "cloudkit_weine.json")

BASE_URL = "https://www.volg.ch"
OVERVIEW_URL = f"{BASE_URL}/weinshop/"
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
PROMO_LABEL = "Weinaktion"

COUNTRY_NORMALIZE = {
    "deutschland": "Deutschland", "österreich": "Österreich", "chile": "Chile",
    "argentinien": "Argentinien", "portugal": "Portugal", "frankreich": "Frankreich",
    "usa": "USA", "vereinigte staaten": "USA", "italien": "Italien", "spanien": "Spanien",
    "neuseeland": "Neuseeland", "südafrika": "Südafrika", "australien": "Australien",
    "griechenland": "Griechenland", "schweiz": "Schweiz", "ungarn": "Ungarn",
}


def fetch(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=20) as resp:
        return resp.read().decode("utf-8", errors="replace")


def clean(text: str) -> str:
    text = re.sub(r"<[^>]+>", " ", text or "")
    return re.sub(r"\s+", " ", html_lib.unescape(text)).replace("\xa0", " ").strip()


def promo_period(title: str):
    """«Weinaktionen im Dezember 30.11. bis 02.01.27» -> ("2026-11-30", "2027-01-02").
    Das Jahr steht nur beim Ende; liegt der Beginn danach im Kalender, gehört er ins Vorjahr."""
    m = re.search(r"(\d{1,2})\.(\d{1,2})\.(\d{2,4})?\s*(?:bis|-|–)\s*(\d{1,2})\.(\d{1,2})\.(\d{2,4})", title or "")
    if not m:
        return None, None
    d1, m1, y1, d2, m2, y2 = m.groups()
    year2 = int(y2) + (2000 if len(y2) == 2 else 0)
    if y1:
        year1 = int(y1) + (2000 if len(y1) == 2 else 0)
    else:
        year1 = year2 if (int(m1), int(d1)) <= (int(m2), int(d2)) else year2 - 1
    try:
        return date(year1, int(m1), int(d1)).isoformat(), date(year2, int(m2), int(d2)).isoformat()
    except ValueError:
        return None, None


def map_type(category: str, name: str) -> str:
    t = f"{category} {name}".lower()
    if "glühwein" in t or "gluehwein" in t:
        return "mulled"
    if any(k in t for k in ("schaum", "champagner", "prosecco", "sekt", "cava", "crémant", "cremant", "spumante")):
        return "sparkling"
    if "rosé" in t or "rose" in category.lower():
        return "rose"
    if "rot" in t:
        return "red"
    if "weiss" in t or "weiß" in t:
        return "white"
    return ""


def parse_overview(page: str):
    m = re.search(r'<div class="c-cartlist__title">\s*<h2>(.*?)</h2>', page, re.S)
    title = clean(m.group(1)) if m else ""
    urls = []
    for link in re.findall(r'href="(/weinshop/detail/\?tx_kochwine_wineshow[^"]+)"', page):
        url = urllib.parse.urljoin(BASE_URL, html_lib.unescape(link))
        if url not in urls:
            urls.append(url)
    return title, urls


def parse_detail(url: str) -> dict:
    page = fetch(url)

    h1 = re.search(r'<h1 class="visible-md-up">(.*?)</h1>', page, re.S)
    title, subtitle = "", ""
    if h1:
        sub = re.search(r"<p>(.*?)</p>", h1.group(1), re.S)
        subtitle = clean(sub.group(1)) if sub else ""
        title = clean(re.sub(r"<p>.*?</p>", "", h1.group(1), flags=re.S))

    props = {}
    for key, value in re.findall(
            r'<strong class="c-wine-list__title">(.*?)</strong>.*?<span class="c-wine-list__info">(.*?)</span>',
            page, re.S):
        props[clean(key)] = clean(value)

    hidden = {}
    for tag in re.findall(r'<input type="hidden"[^>]+>', page):
        name_m = re.search(r'name="([^"]+)"', tag)
        value_m = re.search(r'value="([^"]*)"', tag)
        if name_m and value_m:
            hidden[name_m.group(1).split("[")[-1].rstrip("]")] = html_lib.unescape(value_m.group(1)).strip()

    price_m = re.search(r'<span class="c-product__price-main">(.*?)</span>', page, re.S)
    regular_m = re.search(r"statt\s+(?:CHF\s*)?([0-9]+(?:\.[0-9]+)?)\s*/\s*Flasche", page)
    images = re.findall(r'<div class="c-slider__item">\s*<img[^>]+src="([^"]+)"', page, re.S)

    return {
        "url": url,
        "title": title,
        "subtitle": subtitle,
        "props": props,
        "articleNumber": props.get("Artikelnummer") or hidden.get("articleNumber", ""),
        "ean": hidden.get("ean", ""),
        "price": clean(price_m.group(1)) if price_m else "",
        "regular": regular_m.group(1) if regular_m else "",
        "imageURL": urllib.parse.urljoin(BASE_URL, html_lib.unescape(images[0])) if images else "",
    }


def to_wine(d: dict) -> dict | None:
    """Rohdaten einer Detailseite -> Katalogfelder (ohne Preis und Abgleich)."""
    props = d["props"]
    type_raw = map_type(props.get("Kategorie", ""), d["title"])
    if not type_raw or not d["articleNumber"]:
        return None
    producer = props.get("Produzent", "").strip()
    name = d["title"]
    # Der Titel beginnt meist mit dem Produzenten («Fincas Valdemar Valdemacuco Crianza …»).
    if producer and preise.norm(name).startswith(preise.norm(producer)) and len(name) > len(producer):
        name = name[len(producer):].strip(" -–,")
    m_year = re.search(r"\b(19[5-9]\d|20[0-4]\d)\b", props.get("Jahrgang", "") or d["subtitle"])
    vintage = int(m_year.group(1)) if m_year else 0
    country_raw = re.sub(r"\b(19|20)\d{2}\b", "", d["subtitle"]).strip()
    country = COUNTRY_NORMALIZE.get(country_raw.lower(), country_raw)
    m_alc = re.search(r"(\d{1,2}(?:[.,]\d)?)\s*%", props.get("Alkoholgehalt", ""))
    # Manche Weine tragen mehrere Codes («3432780015368, 3432780012411»).
    eans = list(dict.fromkeys(re.findall(r"\d{8,14}", d["ean"])))
    return {
        "name": name,
        "producer": producer,
        "vintage": vintage,
        "typeRaw": type_raw,
        "grape": props.get("Rebsorte", ""),
        "region": props.get("Region", ""),
        "country": country,
        "alcoholPercent": float(m_alc.group(1).replace(",", ".")) if m_alc else 0.0,
        "foodPairings": [x.strip() for x in props.get("Passt zu", "").split(",") if x.strip()],
        "barcode": ", ".join(eans),
        "source": "volg",
        "sourceID": d["articleNumber"],
        "imageURL": d["imageURL"],
    }


def main() -> int:
    print("1/4 Lade Volg-Weinshop...")
    try:
        overview = fetch(OVERVIEW_URL)
    except Exception as exc:
        print(f"!!! Übersicht nicht geladen: {exc}")
        return 1
    title, urls = parse_overview(overview)
    if not title:
        # Ohne Titel der Aktionsliste hat Volg die Seite umgebaut; lieber auslassen als raten.
        print("!!! Titel der Aktionsliste nicht gefunden – Seitenaufbau geändert?")
        return 1
    promo_from, promo_until = promo_period(title)
    print(f"    -> {title}")
    print(f"    -> Aktionszeitraum {promo_from} bis {promo_until}, {len(urls)} Weine")

    print("2/4 Lade Detailseiten...")
    raw, failed = [], 0
    for idx, url in enumerate(urls, 1):
        try:
            raw.append(parse_detail(url))
        except Exception as exc:
            failed += 1
            print(f"    [{idx}/{len(urls)}] fehlgeschlagen: {exc}")
        time.sleep(0.3)
    if urls and failed == len(urls):
        print("!!! Keine Detailseite geladen.")
        return 1
    with open(OUT_RAW, "w", encoding="utf-8") as f:
        json.dump(raw, f, ensure_ascii=False, indent=2)

    known = {}
    if os.path.exists(KNOWN_FILE):
        with open(KNOWN_FILE, "r", encoding="utf-8") as f:
            known = json.load(f)

    today = datetime.now(timezone.utc).date().isoformat()
    on_promo = {}
    for d in raw:
        wine = to_wine(d)
        if not wine:
            continue
        price = preise.to_float(d["price"])
        regular = preise.to_float(d["regular"])
        size_ml = preise.parse_pack(wine_size(d))[1]
        # Ohne Streichpreis ist der angezeigte Preis der Normalpreis.
        normal = regular if regular > price else price
        known[wine["sourceID"]] = {"wine": wine, "normalPrice": normal, "sizeMl": size_ml,
                                   "url": d["url"], "lastPromo": today}
        on_promo[wine["sourceID"]] = preise.price_entry(
            "volg", price, regular=regular, promo=regular > price, label=PROMO_LABEL,
            promo_from=promo_from, promo_until=promo_until, size_ml=size_ml, url=d["url"])

    with open(KNOWN_FILE, "w", encoding="utf-8") as f:
        json.dump(known, f, ensure_ascii=False, indent=2)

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
            if "volg" in str(w.get("source", "")).split(",") and w.get("sourceID"):
                by_source[str(w["sourceID"]).strip()] = w
    else:
        print("    -> cloudkit_weine.json fehlt: jeder Wein gilt als neu.")

    print("4/4 Bereinige Volg-Weine...")
    catalog, updates = [], []
    for source_id, item in known.items():
        wine = dict(item["wine"])
        rec_name = preise.catalog_key(wine["producer"], wine["name"], wine["vintage"])
        eans = [x.strip() for x in wine["barcode"].split(",") if x.strip()]
        matched = (by_source.get(source_id) or next((by_ean[e] for e in eans if e in by_ean), None)
                   or by_key.get(rec_name))
        if matched and eans:
            old = [x.strip() for x in str(matched.get("barcode") or "").split(",") if x.strip()]
            merged = list(dict.fromkeys(old + eans))
            if merged != old:
                updates.append({
                    "recordName": matched["recordName"],
                    "recordChangeTag": matched.get("recordChangeTag"),
                    "name": matched.get("name", ""),
                    "producer": matched.get("producer", ""),
                    "barcode": ", ".join(merged),
                })
        # In der Aktion der Aktionspreis, sonst der zuletzt gesehene Normalpreis.
        price = on_promo.get(source_id) or preise.price_entry(
            "volg", item["normalPrice"], size_ml=item.get("sizeMl", 0), url=item.get("url", ""))
        catalog.append(dict(wine, recordName=rec_name, isNewForCloudKit=matched is None,
                            price=price, catalogMatch=preise.catalog_match(matched)))

    with open(OUT_CATALOG, "w", encoding="utf-8") as f:
        json.dump(catalog, f, ensure_ascii=False, indent=2)
    with open(OUT_CK_UPDATES, "w", encoding="utf-8") as f:
        json.dump(updates, f, ensure_ascii=False, indent=2)

    print("\n=== VOLG ABGLEICH FERTIG ===")
    print(f"In der Aktion:                    {len(on_promo)}")
    print(f"Bekannt, mit Normalpreis:         {len(catalog) - len(on_promo)}")
    print(f"Neu für deinen CloudKit-Katalog:  {sum(1 for w in catalog if w['isNewForCloudKit'])}")
    print(f"Bestehende CK-Weine mit neuem EAN:{len(updates)}")
    print(f"Gespeichert unter: {OUT_CATALOG}")
    return 0


def wine_size(d: dict) -> str:
    return d["props"].get("Flaschengrösse", "") or d["title"]


if __name__ == "__main__":
    sys.exit(main())
