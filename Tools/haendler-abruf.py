#!/usr/bin/env python3
"""Einmaliger Abruf des Weinsortiments eines Händlers für den privaten Katalog.

Bewusst **kein** wiederkehrender Abruf: von Hand starten, nie per Cron. Die Daten sind
nur für den privaten Gebrauch und den TestFlight-Kreis gedacht (Entscheid 6.12.2026),
nicht für eine Veröffentlichung im App Store.

Drei Schritte, je ein Unterbefehl:

    python3 -I Tools/haendler-abruf.py holen [--anzahl N]   Produktseiten holen (fortsetzbar)
    python3 -I Tools/haendler-abruf.py aufbereiten          Gebinde zusammenfassen -> katalog.json
    python3 -I Tools/haendler-abruf.py bilder [--anzahl N]  Vorder- und Rückseite der gewählten Weine

Ablage ausserhalb des Repos: ~/Haendler-Abruf (anders mit HAENDLER_DIR=...).
Eine Sperrantwort (403/429) bricht sofort ab; ein neuer Start macht dort weiter, wo der
letzte aufgehört hat. Nur Standardbibliothek, kein pip.
"""

import argparse
import json
import os
import random
import re
import sys
import time
import unicodedata
import urllib.error
import urllib.request
from collections import defaultdict
from datetime import datetime, timezone
from hashlib import md5
from pathlib import Path

HOST = "https://www.denner.ch"
SITEMAP = HOST + "/sitemap.product.xml"
PRODUCT_PATH = "/de/weinshop/"
UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36")
IMAGE_HEIGHT = 1600            # imgix liefert ohne Angabe nur rund 1060 px Höhe
PAUSE_PAGE = (3, 6)            # Sekunden zwischen zwei Seiten
PAUSE_IMAGE = (1, 2)
TIMEOUT = 60
SOURCE = "haendler"            # Wert für CatalogWine.source

BASE = Path(os.environ.get("HAENDLER_DIR", str(Path.home() / "Haendler-Abruf")))
RAW = BASE / "roh"
IMAGES = BASE / "bilder"


class Blocked(Exception):
    """Sperrantwort: sofort aufhören, nicht weiter anfragen."""


# MARK: - Netz

def fetch(url: str) -> tuple[bytes, str]:
    request = urllib.request.Request(url, headers={"User-Agent": UA, "Accept-Language": "de-CH,de;q=0.9"})
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT) as response:
            return response.read(), response.geturl()
    except urllib.error.HTTPError as error:
        if error.code in (403, 429):
            raise Blocked(f"HTTP {error.code} bei {url}") from error
        raise


def pause(span):
    time.sleep(random.uniform(*span))


# MARK: - Nuxt-Daten

def nuxt_payload(html: str) -> list:
    match = re.search(r'<script[^>]*id="__NUXT_DATA__"[^>]*>(.*?)</script>', html, re.S)
    if not match:
        raise ValueError("kein __NUXT_DATA__")
    return json.loads(match.group(1))


def resolver(data: list):
    """Löst das Format von devalue auf: Jeder Wert in einem Objekt ist ein Verweis auf eine Stelle der Liste."""
    wrappers = {"Reactive", "ShallowReactive", "Ref", "ShallowRef"}
    cache: dict[int, object] = {}

    def resolve(index, depth=0):
        if not isinstance(index, int) or isinstance(index, bool) or index < 0 or index >= len(data):
            return None
        if index in cache:
            return cache[index]
        if depth > 40:
            return None
        value = data[index]
        if isinstance(value, dict):
            out: dict = {}
            cache[index] = out
            for key, ref in value.items():
                out[key] = resolve(ref, depth + 1)
            return out
        if isinstance(value, list):
            if value and isinstance(value[0], str) and value[0] in wrappers:
                return resolve(value[1], depth + 1)
            out_list: list = []
            cache[index] = out_list
            out_list.extend(resolve(ref, depth + 1) for ref in value)
            return out_list
        return value

    return resolve


def extract(html: str, final_url: str) -> dict:
    """Das Produkt der Seite (nicht die Empfehlungs-Kacheln fremder Weine) samt JSON-LD."""
    data = nuxt_payload(html)
    resolve = resolver(data)
    page_id = (re.search(r"~p(\d+)", final_url) or [None, ""])[1]
    product, jsonld = None, None
    for index, value in enumerate(data):
        if not isinstance(value, dict):
            continue
        if {"sapId", "wine", "images", "title"} <= value.keys():
            candidate = resolve(index)
            if product is None or str(candidate.get("sapId")) == page_id:
                product = candidate
        elif "@context" in value and "@type" in value and jsonld is None:
            candidate = resolve(index)
            if candidate.get("@type") == "Product":
                jsonld = candidate
    if product is None:
        raise ValueError("kein Produktobjekt")
    return {"product": product, "jsonld": jsonld}


# MARK: - Schritt 1: holen

def product_urls() -> list[str]:
    body, _ = fetch(SITEMAP)
    urls = re.findall(r"<loc>([^<]+)</loc>", body.decode("utf-8"))
    return sorted({u for u in urls if PRODUCT_PATH in u})


def cmd_holen(args):
    RAW.mkdir(parents=True, exist_ok=True)
    urls = product_urls()
    print(f"{len(urls)} Produkt-URLs in der Sitemap")
    (BASE / "urls.txt").write_text("\n".join(urls) + "\n")
    todo = [u for u in urls if not (RAW / f"{slug_id(u)}.json").exists()]
    print(f"{len(urls) - len(todo)} schon geholt, {len(todo)} offen")
    if args.anzahl:
        todo = todo[: args.anzahl]
    failed = 0
    for number, url in enumerate(todo, 1):
        try:
            body, final = fetch(url)
            html = body.decode("utf-8", errors="replace")
            record = {"url": url, "finalUrl": final, "geholt": now(), **extract(html, final)}
            (RAW / f"{slug_id(url)}.json").write_text(json.dumps(record, ensure_ascii=False))
            title = record["product"].get("title", "?")
            print(f"[{number}/{len(todo)}] {title}")
        except Blocked as error:
            print(f"Abbruch: {error}. Nicht sofort neu starten.", file=sys.stderr)
            return 2
        except Exception as error:  # einzelne kaputte Seite: merken, weiter
            failed += 1
            with open(BASE / "fehler.txt", "a") as log:
                log.write(f"{now()}\t{url}\t{error}\n")
            print(f"[{number}/{len(todo)}] Fehler: {url}: {error}", file=sys.stderr)
        pause(PAUSE_PAGE)
    print(f"Fertig. {failed} Fehler (siehe fehler.txt).")
    return 0


def slug_id(url: str) -> str:
    match = re.search(r"~(p\d+)", url)
    return match.group(1) if match else md5(url.encode()).hexdigest()


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


# MARK: - Schritt 2: aufbereiten

def norm(value: str) -> str:
    """Wie DuplicateFinder.normalized in der App: ohne Akzente, klein, ss für ß, nur Buchstaben und Ziffern."""
    text = unicodedata.normalize("NFD", value or "")
    text = "".join(ch for ch in text if unicodedata.category(ch) != "Mn").lower().replace("ß", "ss")
    return "".join(ch for ch in text if ch.isalnum())


def catalog_key(producer: str, name: str, vintage: int) -> str:
    """Wie CatalogKey.make in der App (ohne Strichcode)."""
    basis = "_".join([norm(producer), norm(name), str(max(0, vintage))])
    return "wine_" + md5(basis.encode("utf-8")).hexdigest()


TYPES = {
    "rotwein": "red", "weisswein": "white", "roséwein": "rose", "rosewein": "rose", "rosé": "rose",
    "rose": "rose", "schaumwein": "sparkling", "champagner": "sparkling", "prosecco": "sparkling",
    "glühwein": "mulled", "gluehwein": "mulled",
}

# Grobe Nachbildung von PairingCategory, nur für den Bericht: Welche Speisen versteht der Filter nicht?
PAIRING_WORDS = ["fleisch", "rind", "kalb", "lamm", "schwein", "wild", "gefluegel", "huhn", "poulet", "braten",
                 "steak", "wurst", "schinken", "charcuterie", "aufschnitt", "ente", "reh", "fisch", "meeresfruechte",
                 "lachs", "muschel", "krustentier", "kaese", "raclette", "fondue", "gemuese", "salat", "pilz", "vegetar",
                 "vegan", "pasta", "pizza", "risotto", "reis", "teigwaren", "dessert", "schokolade", "kuchen", "suess",
                 "obst", "apero", "aperitif", "snack", "tapas", "vorspeise", "antipasti", "asiatisch", "curry", "grill"]


def fold(value: str) -> str:
    text = value.lower().replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")
    return "".join(ch for ch in unicodedata.normalize("NFD", text) if unicodedata.category(ch) != "Mn")


def item_from(record: dict) -> dict | None:
    product = record["product"]
    if product.get("productType") not in (None, "wine"):
        return None
    wine = product.get("wine") or {}
    tracking = product.get("_tracking") or {}
    images = {img.get("type"): img.get("cdnUrl") for img in product.get("images") or [] if isinstance(img, dict)}
    try:
        size = int(str(tracking.get("unit_base_measure_ml") or "0").strip() or 0)
    except ValueError:
        size = 0
    year = wine.get("year")
    vintage = int(year) if isinstance(year, int) or (isinstance(year, str) and year.isdigit()) else 0
    front = images.get("front") or ""
    image_year = re.search(r"_Y(\d{4})_", front)
    type_name = ((wine.get("type") or {}).get("name") or "").strip()
    return {
        "sapId": str(product.get("sapId") or product.get("variantId") or ""),
        "legacyId": str(product.get("legacyNavisionId") or ""),
        "url": record.get("finalUrl") or record.get("url"),
        "title": (product.get("title") or wine.get("titleDetailPage") or "").strip(),
        "vintage": vintage,
        "sizeMl": size,
        "alcohol": float(wine["alcohol"]) if isinstance(wine.get("alcohol"), (int, float)) else 0.0,
        "country": ((wine.get("country") or {}).get("name") or "").strip(),
        "region": ((wine.get("region") or {}).get("name") or "").strip(),
        "grape": ", ".join(dict.fromkeys(g.get("name", "").strip() for g in wine.get("grapes") or []
                                         if isinstance(g, dict) and g.get("name"))),
        "typeName": type_name,
        "typeRaw": TYPES.get(type_name.lower(), ""),
        "foods": list(dict.fromkeys(f.get("name", "").strip() for f in wine.get("foodMatches") or []
                                    if isinstance(f, dict) and f.get("name"))),
        "front": front,
        "back": images.get("back") or "",
        "imageVintage": int(image_year.group(1)) if image_year else 0,
    }


def cmd_aufbereiten(args):
    files = sorted(RAW.glob("*.json"))
    if not files:
        print("Keine Rohdaten. Zuerst: holen", file=sys.stderr)
        return 1
    items, skipped = [], []
    for path in files:
        record = json.loads(path.read_text())
        item = item_from(record)
        if item is None or not item["title"]:
            skipped.append(path.stem)
        else:
            items.append(item)

    # Gebinde desselben Weins: gleicher Titel, gleicher Jahrgang. Das grösste gewinnt,
    # bei Gleichstand das mit Rückseite und Alkoholangabe.
    groups: dict[tuple, list] = defaultdict(list)
    for item in items:
        groups[(norm(item["title"]), item["vintage"])].append(item)

    wines, report_multi = [], []
    for members in groups.values():
        members.sort(key=lambda i: (i["sizeMl"], bool(i["back"]), i["alcohol"] > 0), reverse=True)
        best = dict(members[0])
        for other in members[1:]:          # leere Felder aus den kleineren Gebinden füllen
            for field in ("alcohol", "country", "region", "grape", "typeRaw", "typeName"):
                if not best[field] and other[field]:
                    best[field] = other[field]
            if not best["foods"] and other["foods"]:
                best["foods"] = other["foods"]
        if len(members) > 1:
            report_multi.append(f"{best['title']} ({best['vintage'] or 'ohne Jahrgang'}): "
                                + ", ".join(f"{m['sizeMl']} ml" for m in members))
        key = catalog_key("", best["title"], best["vintage"])
        wines.append({
            "key": key,
            "name": best["title"],
            "producer": "",
            "vintage": best["vintage"],
            "region": best["region"],
            "country": best["country"],
            "typeRaw": best["typeRaw"],
            "grape": best["grape"],
            "foodPairings": best["foods"],
            "alcoholPercent": round(best["alcohol"], 1),
            "source": SOURCE,
            "sourceID": best["sapId"],
            "vids": [m["sapId"] for m in members],
            "sizeMl": best["sizeMl"],
            "imageVintage": best["imageVintage"],
            "imageFile": f"{best['sapId']}-vorne.png" if best["front"] else "",
            "backImageFile": f"{best['sapId']}-hinten.png" if best["back"] else "",
            "frontUrl": best["front"],
            "backUrl": best["back"],
            "url": best["url"],
        })

    # Gleicher Schlüssel aus verschiedenen Gruppen (sollte nicht vorkommen): nur den ersten behalten.
    seen, unique = set(), []
    for wine in wines:
        if wine["key"] not in seen:
            seen.add(wine["key"])
            unique.append(wine)
    wines = sorted(unique, key=lambda w: (w["name"].lower(), w["vintage"]))

    unknown_types = sorted({i["typeName"] for i in items if not i["typeRaw"]})
    unmatched_foods = sorted({f for w in wines for f in w["foodPairings"]
                              if not any(word in fold(f) for word in PAIRING_WORDS)})
    year_mismatch = [f"{w['name']}: Daten {w['vintage'] or 'ohne'}, Bild {w['imageVintage']}"
                     for w in wines if w["imageVintage"] and w["imageVintage"] != w["vintage"]]
    summary = {
        "erstellt": now(),
        "produkte": len(items),
        "uebersprungen": len(skipped),
        "weine": len(wines),
        "mitVorderseite": sum(1 for w in wines if w["frontUrl"]),
        "mitRueckseite": sum(1 for w in wines if w["backUrl"]),
        "ohneJahrgang": sum(1 for w in wines if not w["vintage"]),
        "ohneWeinart": sum(1 for w in wines if not w["typeRaw"]),
        "ohneAlkohol": sum(1 for w in wines if not w["alcoholPercent"]),
    }
    (BASE / "katalog.json").write_text(json.dumps({**summary, "wines": wines}, ensure_ascii=False, indent=1))
    lines = [f"{k}: {v}" for k, v in summary.items()]
    lines += ["", "Weinarten ohne Zuordnung (bleiben leer):", *[f"  {t or '(leer)'}" for t in unknown_types]]
    lines += ["", "Speisen, die der Filter vermutlich nicht versteht:", *[f"  {f}" for f in unmatched_foods]]
    lines += ["", "Mehrere Gebinde (das erste wird übernommen):", *[f"  {m}" for m in sorted(report_multi)]]
    lines += ["", "Bild zeigt anderen Jahrgang als die Daten:", *[f"  {m}" for m in sorted(year_mismatch)]]
    lines += ["", "Übersprungen (kein Wein oder ohne Titel):", *[f"  {s}" for s in skipped]]
    (BASE / "bericht.txt").write_text("\n".join(lines) + "\n")
    print("\n".join(lines[:len(summary)]))
    print(f"\nkatalog.json und bericht.txt in {BASE}")
    return 0


# MARK: - Schritt 3: Bilder

def cmd_bilder(args):
    catalog = BASE / "katalog.json"
    if not catalog.exists():
        print("Keine katalog.json. Zuerst: aufbereiten", file=sys.stderr)
        return 1
    IMAGES.mkdir(parents=True, exist_ok=True)
    jobs = []
    for wine in json.loads(catalog.read_text())["wines"]:
        for url_field, file_field in (("frontUrl", "imageFile"), ("backUrl", "backImageFile")):
            if wine[url_field] and wine[file_field] and not (IMAGES / wine[file_field]).exists():
                jobs.append((wine[url_field], wine[file_field]))
    print(f"{len(jobs)} Bilder offen")
    if args.anzahl:
        jobs = jobs[: args.anzahl]
    failed = 0
    for number, (url, name) in enumerate(jobs, 1):
        try:
            body, _ = fetch(f"{url}?h={IMAGE_HEIGHT}")
            if len(body) < 1000 or not body.startswith(b"\x89PNG"):
                raise ValueError(f"kein PNG ({len(body)} Bytes)")
            tmp = IMAGES / (name + ".tmp")
            tmp.write_bytes(body)
            tmp.rename(IMAGES / name)
            print(f"[{number}/{len(jobs)}] {name} ({len(body) // 1024} KB)")
        except Blocked as error:
            print(f"Abbruch: {error}. Nicht sofort neu starten.", file=sys.stderr)
            return 2
        except Exception as error:
            failed += 1
            with open(BASE / "fehler.txt", "a") as log:
                log.write(f"{now()}\t{url}\t{error}\n")
            print(f"[{number}/{len(jobs)}] Fehler: {name}: {error}", file=sys.stderr)
        pause(PAUSE_IMAGE)
    print(f"Fertig. {failed} Fehler.")
    return 0


def main():
    parser = argparse.ArgumentParser(description="Einmaliger Abruf des Händler-Sortiments")
    sub = parser.add_subparsers(dest="befehl", required=True)
    for name in ("holen", "bilder"):
        p = sub.add_parser(name)
        p.add_argument("--anzahl", type=int, default=0, help="nur so viele (zum Testen)")
    sub.add_parser("aufbereiten")
    args = parser.parse_args()
    BASE.mkdir(parents=True, exist_ok=True)
    return {"holen": cmd_holen, "aufbereiten": cmd_aufbereiten, "bilder": cmd_bilder}[args.befehl](args)


if __name__ == "__main__":
    sys.exit(main())
