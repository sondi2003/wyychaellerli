import re
import json
import os
import time
from datetime import datetime, timezone

import preise

BASE_DIR = os.environ.get("WEIN_IMPORT_DIR", "/root/wein_import")
SOURCES = [
    ("migros", os.path.join(BASE_DIR, "migros_catalog_wines.json")),
    ("denner", os.path.join(BASE_DIR, "denner_catalog_wines.json")),
    ("aldi", os.path.join(BASE_DIR, "aldi_catalog_wines.json")),
    ("lidl", os.path.join(BASE_DIR, "lidl_catalog_wines.json")),
    # Geprüft von dedupe_landi.py; ohne Strichcodes, deshalb keine Update-Datei.
    ("landi", os.path.join(BASE_DIR, "landi_catalog_wines.json")),
    # Nur die Aktionsweine des Monats, ausserhalb der Aktion mit dem Normalpreis (fetch_volg.py).
    ("volg", os.path.join(BASE_DIR, "volg_catalog_wines.json")),
    # Ganzes Sortiment über die Shop-Schnittstelle, ohne Strichcodes (fetch_divino.py).
    ("divino", os.path.join(BASE_DIR, "divino_catalog_wines.json")),
    # Ganzes Sortiment über die Shopify-Schnittstelle, nur Strichcodes der Hersteller (fetch_weinmeister.py).
    ("weinmeister", os.path.join(BASE_DIR, "weinmeister_catalog_wines.json")),
    # Geprüft von dedupe_schuler.py; ohne Produzent und ohne Strichcodes (fetch_schuler.py).
    ("schuler", os.path.join(BASE_DIR, "schuler_catalog_wines.json")),
]

UPDATE_FILES = [
    os.path.join(BASE_DIR, "migros_existing_barcode_updates.json"),
    os.path.join(BASE_DIR, "denner_existing_barcode_updates.json"),
    os.path.join(BASE_DIR, "aldi_existing_barcode_updates.json"),
    os.path.join(BASE_DIR, "lidl_existing_barcode_updates.json"),
    os.path.join(BASE_DIR, "volg_existing_barcode_updates.json"),
    os.path.join(BASE_DIR, "divino_existing_barcode_updates.json"),
    os.path.join(BASE_DIR, "weinmeister_existing_barcode_updates.json"),
    # schuler_existing_barcode_updates.json bleibt immer leer (keine Strichcodes), wie bei LANDI keine.
]

OUT_NEW = os.path.join(BASE_DIR, "cloudkit_new_wines_ready.json")
OUT_UPDATES = os.path.join(BASE_DIR, "cloudkit_barcode_updates_ready.json")
OUT_PRICES = os.path.join(BASE_DIR, "cloudkit_prices_ready.json")
# Verlauf und zuletzt gesehene Preise; nie löschen, sonst beginnt der Verlauf neu.
PRICE_STATE = os.path.join(BASE_DIR, "preise_stand.json")
# Nur Felder für die Preisdatei, nicht für CatalogWine.
PRICE_ONLY_FIELDS = ("isNewForCloudKit", "price", "catalogMatch")

def split_eans(val):
    return [x.strip() for x in str(val or "").split(",") if x.strip()]

def merge_eans(a, b):
    return ", ".join(list(dict.fromkeys(split_eans(a) + split_eans(b))))

merged_new = {}
ean_to_record = {}
new_target = {}        # Datensatzname eines neuen Weins -> Eintrag, in dem er aufgeht
priced = []            # alle Einträge mit Preis, neu oder schon im Katalog
active_retailers = set()

for src_name, path in SOURCES:
    if not os.path.exists(path):
        continue
    # Nur heute abgerufene Händler zählen; eine liegengebliebene Datei liesse sonst alte
    # Preise als aktuell erscheinen.
    fresh = time.time() - os.path.getmtime(path) < 20 * 3600
    with open(path, "r", encoding="utf-8") as f:
        wines = json.load(f)
    if fresh:
        active_retailers.add(src_name)

    for w in wines:
        if fresh and w.get("price"):
            priced.append(w)
            active_retailers.add(w["price"]["retailer"])
        if not w.get("isNewForCloudKit", True):
            continue

        rname = w["recordName"]
        eans = split_eans(w.get("barcode"))

        # Prüfen ob gleicher Wein bereits über EAN oder recordName existiert
        target_key = rname if rname in merged_new else None
        if not target_key:
            for e in eans:
                if e in ean_to_record:
                    target_key = ean_to_record[e]
                    break

        new_target[rname] = target_key or rname
        if not target_key:
            clean_rec = {k: v for k, v in w.items() if k not in PRICE_ONLY_FIELDS}
            merged_new[rname] = clean_rec
            for e in eans:
                ean_to_record[e] = rname
        else:
            existing = merged_new[target_key]
            existing["barcode"] = merge_eans(existing.get("barcode"), w.get("barcode"))
            # Fehlende Felder aus zweitem Händler ergänzen
            for field in ("producer", "grape", "region", "country", "imageURL"):
                if not existing.get(field) and w.get(field):
                    existing[field] = w[field]
            if not existing.get("alcoholPercent") and w.get("alcoholPercent"):
                existing["alcoholPercent"] = w["alcoholPercent"]
            if not existing.get("foodPairings") and w.get("foodPairings"):
                existing["foodPairings"] = w["foodPairings"]
            if src_name not in str(existing.get("source", "")).split(","):
                existing["source"] = f"{existing['source']},{src_name}"
            for e in eans:
                ean_to_record[e] = target_key

# Bestehende CloudKit-Barcode-Updates zusammenführen
updates_by_record = {}
for path in UPDATE_FILES:
    if not os.path.exists(path):
        continue
    with open(path, "r", encoding="utf-8") as f:
        items = json.load(f)
    for u in items:
        rname = u["recordName"]
        if rname not in updates_by_record:
            updates_by_record[rname] = dict(u)
        else:
            updates_by_record[rname]["barcode"] = merge_eans(
                updates_by_record[rname].get("barcode"),
                u.get("barcode")
            )

COUNTRY_ALIASES = {
    "suisse": "Schweiz",
    "switzerland": "Schweiz",
    "france": "Frankreich",
    "francia": "Frankreich",
    "espagne": "Spanien",
    "spain": "Spanien",
    "espana": "Spanien",
    "italia": "Italien",
    "italy": "Italien",
    "australia": "Australien",
    "germany": "Deutschland",
    "austria": "Österreich",
    "south africa": "Südafrika",
    "new zealand": "Neuseeland",
    "argentina": "Argentinien",
    "hungary": "Ungarn",
    "united states": "USA",
}

REGION_TO_COUNTRY = {
    "barcelona": ("Spanien", "Barcelona"),
    "niederösterreich": ("Österreich", "Niederösterreich"),
    "south eastern australia": ("Australien", "South Eastern Australia"),
}

INVALID_COUNTRIES = {"rot", "weiss", "rosé", "rose", "schaumwein", "glühwein"}

def normalize_country_region(w):
    c = re.sub(r"\s+", " ", (w.get("country") or "").replace("_", "–")).strip()
    r = (w.get("region") or "").strip()
    if not c:
        return

    # 1. "Land/Region" (z. B. "Italien/Venetien")
    if "/" in c:
        left, right = [p.strip() for p in c.split("/", 1)]
        c = left
        if not r and right:
            r = right

    # 2. "Region – Land" oder "Region - Land" (z. B. "Toskana – Italien", "La Mancha- Spanien")
    if re.search(r"(?:–|\s+-\s+)", c):
        parts = [p.strip() for p in re.split(r"(?:\s*–\s*|\s+-\s+)", c, maxsplit=1)]
        if len(parts) == 2:
            left_low = parts[0].lower()
            right_low = parts[1].lower()
            if right_low in COUNTRY_ALIASES or parts[1] in {"Schweiz", "Italien", "Frankreich", "Spanien", "Deutschland", "Österreich", "Portugal", "USA", "Chile", "Argentinien", "Australien", "Neuseeland", "Südafrika", "Ungarn"}:
                if not r and parts[0]:
                    r = parts[0]
                c = parts[1]
            elif left_low in COUNTRY_ALIASES or parts[0] in {"Schweiz", "Italien", "Frankreich", "Spanien", "Deutschland", "Österreich", "Portugal", "USA", "Chile", "Argentinien", "Australien", "Neuseeland", "Südafrika", "Ungarn"}:
                if not r and parts[1]:
                    r = parts[1]
                c = parts[0]

    # 3. Jahreszahlen am Ende entfernen (z. B. "Schweiz 2022")
    c = re.sub(r"\s+(19\d\d|20\d\d)$", "", c).strip()
    low = c.lower()

    # 4. Bekannte Regionen ohne Land zuordnen
    if low in REGION_TO_COUNTRY:
        mapped_c, mapped_r = REGION_TO_COUNTRY[low]
        c = mapped_c
        if not r:
            r = mapped_r
    elif low in INVALID_COUNTRIES:
        c = ""
    elif low in COUNTRY_ALIASES:
        c = COUNTRY_ALIASES[low]

    w["country"] = c
    w["region"] = r

for _w in merged_new.values():
    normalize_country_region(_w)

final_new = list(merged_new.values())
final_updates = list(updates_by_record.values())

with open(OUT_NEW, "w", encoding="utf-8") as f:
    json.dump(final_new, f, ensure_ascii=False, indent=2)

with open(OUT_UPDATES, "w", encoding="utf-8") as f:
    json.dump(final_updates, f, ensure_ascii=False, indent=2)

# ---------- Preise ----------
# Ein Preis hängt am Datensatznamen des Katalogeintrags (siehe preise.py, Docs/Preisalarm.md).
current = {}
unmatched = {}
for w in priced:
    entry = w["price"]
    cm = w.get("catalogMatch")
    if cm and cm.get("recordName"):
        wine_key = new_target.get(cm["recordName"], cm["recordName"])
        target = merged_new.get(wine_key) or cm
    elif w.get("isNewForCloudKit") and w.get("recordName") in new_target:
        wine_key = new_target[w["recordName"]]
        target = merged_new[wine_key]
    else:
        unmatched[entry["retailer"]] = unmatched.get(entry["retailer"], 0) + 1
        continue
    rname = preise.price_record_name(wine_key, entry["retailer"])
    best = preise.prefer(current.get(rname), entry)
    current[rname] = dict(best, wineKey=wine_key,
                          wineGroup=preise.group_key(target.get("producer", ""), target.get("name", "")))

state = {}
if os.path.exists(PRICE_STATE):
    with open(PRICE_STATE, "r", encoding="utf-8") as f:
        state = json.load(f)
try:
    from zoneinfo import ZoneInfo
    today = datetime.now(ZoneInfo("Europe/Zurich")).date().isoformat()
except Exception:
    today = datetime.now(timezone.utc).date().isoformat()
now_iso = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
price_records, new_state = preise.build_records(current, state, today, now_iso, active_retailers)

with open(OUT_PRICES, "w", encoding="utf-8") as f:
    json.dump(price_records, f, ensure_ascii=False, indent=2)
with open(PRICE_STATE, "w", encoding="utf-8") as f:
    json.dump(new_state, f, ensure_ascii=False)

with_ean = sum(1 for w in final_new if w.get("barcode"))
with_img = sum(1 for w in final_new if w.get("imageURL"))

print("=== GESAMT-MERGE ALLER HÄNDLER FERTIG ===")
print(f"Neue eindeutige Weine für CloudKit:  {len(final_new)}")
print(f"  -> davon mit EAN-Barcode:          {with_ean}")
print(f"  -> davon mit Flaschenbild:         {with_img}")
print(f"Bestehende CK-Weine mit EAN-Update:  {len(final_updates)}")
print("Preise:")
for r in sorted({e["retailer"] for e in current.values()} | set(unmatched)):
    mine = [e for e in current.values() if e["retailer"] == r]
    print(f"  {r:<7} {len(mine):4d} Preise, davon Aktion {sum(1 for e in mine if e['isPromo']):3d}, "
          f"ohne Katalogeintrag {unmatched.get(r, 0)}")
gone = sum(1 for e in price_records if not e["available"])
print(f"  Datensätze für CloudKit: {len(price_records)} (davon nicht mehr erhältlich: {gone})")
print(f"\nImportdatei (Neu):     {OUT_NEW}")
print(f"Importdatei (Updates): {OUT_UPDATES}")
print(f"Importdatei (Preise):  {OUT_PRICES}")
