"""Prüft preise.py und die Preisfunktionen der Abruf-Skripte, ohne etwas abzurufen.

Aufruf:  python3 test_preise.py
         python3 test_preise.py ordner_mit_rohdaten   (zusätzlich: lidl_raw.json, migros_raw.json,
                                                       aldi_raw.json, landi_raw.json durchrechnen)

Die Abruf-Skripte laufen beim Import sofort los. Deshalb holt _load die Preisfunktion als
Quelltext aus der Datei (ast) und führt nur sie aus.
"""
import ast
import json
import os
import re
import sys
from datetime import date

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import preise  # noqa: E402


def _load(script, *names):
    tree = ast.parse(open(os.path.join(HERE, script), encoding="utf-8").read())
    nodes = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names]
    env = {"preise": preise, "re": re, "date": date, "json": json}
    exec(compile(ast.Module(body=nodes, type_ignores=[]), script, "exec"), env)
    return [env[n] for n in names]


lidl_price, plus_offer = _load("fetch_lidl.py", "lidl_price", "plus_offer")
(migros_price,) = _load("fetch_migros.py", "migros_price")
(aldi_price,) = _load("fetch_aldi.py", "aldi_price")
(denner_price,) = _load("fetch_denner.py", "denner_price")
(is_top_offer,) = _load("fetch_landi.py", "is_top_offer")

failures = []


def check(label, actual, expected):
    if actual != expected:
        failures.append(f"{label}: {actual!r} statt {expected!r}")


# ---------- Schlüssel: gleich wie CatalogKey.make in der App ----------
check("norm", preise.norm("Château Mouton-Rothschild"), "chateaumoutonrothschild")
check("norm ß", preise.norm("Weißburgunder"), "weissburgunder")
check("catalog_key", preise.catalog_key("A", "B", 2020),
      "wine_" + __import__("hashlib").md5(b"a_b_2020").hexdigest())
check("group_key ohne Jahrgang", preise.group_key("A", "B"),
      "grp_" + __import__("hashlib").md5(b"a_b").hexdigest())
check("Preis-Datensatz", preise.price_record_name("wine_x", "lidl"), "wine_x__lidl")

# ---------- Zahlen und Gebinde ----------
check("to_float CHF", preise.to_float("CHF 3.99"), 3.99)
check("to_float Komma", preise.to_float("13,50"), 13.5)
check("to_float None", preise.to_float(None), 0.0)
check("pack 75 cl", preise.parse_pack("75 cl"), (1, 750))
check("pack 6 × 75 cl (schmales Leerzeichen)", preise.parse_pack("6 × 75 cl"), (6, 750))
check("pack Pro 6 x 0,75 l", preise.parse_pack("Pro 6 x 0,75 l"), (6, 750))
check("pack à 6 x 75 cl", preise.parse_pack(" à 6 x 75 cl"), (6, 750))
check("pack 1.5 l", preise.parse_pack("1.5 l"), (1, 1500))
check("pack 750 ml", preise.parse_pack("750 ml"), (1, 750))
check("pack 75\xa0cl", preise.parse_pack("Frankreich, Rhonetal, 75\xa0cl"), (1, 750))
check("pack unbekannt", preise.parse_pack(""), (1, 0))

# ---------- price_entry ----------
e = preise.price_entry("x", 5.0, regular=4.0, member=6.0)
check("Normalpreis nur wenn höher", e["regularPrice"], 0.0)
check("Kundenpreis nur wenn tiefer", e["memberPrice"], 0.0)
check("ohne Aktion keine Bezeichnung", preise.price_entry("x", 5, label="-20%")["promoLabel"], "")
check("ohne Preis kein Eintrag", preise.price_entry("x", 0), None)
check("Unix-Datum Ortszeit", preise.iso_date_from_unix(1796252400), "2026-12-03")

# ---------- prefer ----------
a = preise.price_entry("x", 9.0, size_ml=750)
b = preise.price_entry("x", 5.0, size_ml=500)
check("Standardflasche gewinnt", preise.prefer(a, b), a)
c = preise.price_entry("x", 8.0, size_ml=750)
check("kleinerer Literpreis", preise.prefer(a, c), c)

# ---------- Händler L ----------
lis = ["Südafrika – Westkap", "Pro 0,75 l", "1 l = 8.39"]
item = {"fullTitle": "CIMAROSA Pinotage", "canonicalUrl": "/p/de-CH/cimarosa/p1",
        "storeStartDate": 1796252400, "storeEndDate": 1796857199,
        "price": {"price": 6.29, "oldPrice": 6.99,
                  "discount": {"showDiscount": True, "discountText": "-10%", "deletedPrice": 6.99}}}
plus_item = {"lidlPlus": [{"price": {"price": 5.59, "oldPrice": 6.99,
                                     "discount": {"deletedPrice": 6.99}}}]}
e = lidl_price(item, lis, plus_offer(plus_item))
check("L Preis", e["price"], 6.29)
check("L Aktion", (e["isPromo"], e["promoLabel"], e["regularPrice"]), (1, "-10%", 6.99))
check("L Kundenpreis", e["memberPrice"], 5.59)
check("L Datum", (e["promoFrom"], e["promoUntil"]), ("2026-12-03", "2026-12-09"))
check("L Link", e["productURL"], "https://www.lidl.ch/p/de-CH/cimarosa/p1")
# «Aktion» ohne showDiscount ist keine Aktion
e = lidl_price({"price": {"price": 17.95, "oldPrice": 0, "discount": {"discountText": "Aktion"}}}, ["Pro 0,75 l"], (0, 0))
check("L ohne showDiscount", (e["isPromo"], e["promoLabel"]), (0, ""))
# 4+2 gratis: Preis fürs Sechserpack
e = lidl_price({"fullTitle": "Prosecco", "price": {"price": 31.96, "oldPrice": 47.94,
               "discount": {"showDiscount": True, "discountText": "4+2\xa0gratis"}}},
               ["Pro 6 x 0,75 l"], (0, 0))
check("L Sechserpack je Flasche", (e["price"], e["regularPrice"], e["promoLabel"]), (5.33, 7.99, "4+2 gratis"))
# Nur Kundenkarte: Normalpreis wird Preis, keine Aktion
e = lidl_price({"price": {}}, ["Pro 0,2 l"], plus_offer({"lidlPlus": [{"price": {"price": 1.27, "oldPrice": 1.59}}]}))
check("L nur Kundenkarte", (e["price"], e["memberPrice"], e["isPromo"]), (1.59, 1.27, 0))
# Regionale Aktion
e = lidl_price({"fullTitle": "TORRE Dão (Aktion nur in der Westschweiz gültig)",
                "price": {"price": 3.05, "oldPrice": 3.99, "discount": {"showDiscount": True, "discountText": "-23%"}}},
               ["Pro 0,75 l"], (0, 0))
check("L regionale Aktion", e["promoLabel"], "-23% (nur Westschweiz)")

# ---------- Händler M ----------
p = {"offer": {"quantity": "6 × 75 cl",
               "price": {"effectiveValue": 63.0, "multiplier": 6},
               "promotionPrice": {"effectiveValue": 37.8, "multiplier": 6},
               "badges": [{"type": "PERCENTAGE_PROMOTION", "description": "40%"}]},
     "productUrls": "https://www.migros.ch/de/product/mo/1"}
e = migros_price(p)
check("M Sechserpack Aktion", (e["price"], e["regularPrice"], e["isPromo"], e["promoLabel"], e["sizeMl"]),
      (6.3, 10.5, 1, "40%", 750))
e = migros_price({"offer": {"quantity": "75 cl", "price": {"effectiveValue": 19.95, "multiplier": 1}}})
check("M normal", (e["price"], e["isPromo"], e["retailer"]), (19.95, 0, "migros"))

# ---------- Händler A ----------
e = aldi_price({"price": {"amountRelevant": 389, "wasPriceDisplay": "CHF 3.99"}, "sellingSize": "750 ml",
                "canonical": "x-1"})
check("A Streichpreis ist keine Aktion", (e["price"], e["regularPrice"], e["isPromo"]), (3.89, 3.99, 0))
check("A erst ab morgen", aldi_price({"onSaleDate": "2999-01-01", "price": {"amountRelevant": 100}}), None)

# ---------- Händler D ----------
def nuxt_page(single):
    payload = [{"sales": 1}, {"amount": 2, "priceSingleUnit": 3}, 6, single]
    return f'<script type="application/json" id="__NUXT_DATA__">{json.dumps(payload)}</script>'


page = nuxt_page({"raw": 5.95, "insteadPrice": {"raw": 7.95}, "percentage": {"formatted": "25%"}})
e = denner_price(page, {"description": "Italien, Piemont, 75\xa0cl"}, "u")
check("D Aktion", (e["price"], e["regularPrice"], e["isPromo"], e["promoLabel"], e["sizeMl"]),
      (5.95, 7.95, 1, "25%", 750))
page = nuxt_page({"raw": 13.95, "insteadPrice": {"raw": None}, "percentage": {"formatted": ""}})
e = denner_price(page, {"description": "75 cl"}, "u")
check("D normal", (e["price"], e["isPromo"]), (13.95, 0))
check("D ohne Seitendaten", denner_price("<html></html>", {}, "u"), None)

# ---------- Händler LA ----------
check("LA Top Angebot", is_top_offer('Top Angebot <img src="/landiprice.ashx?p=4.95&amp;h=87&amp;ta=True">', 4.95), True)
check("LA normal (Menütext zählt nicht)", is_top_offer('Top Angebot <img src="/landiprice.ashx?p=11.90&amp;h=87&amp;ta=False">', 11.9), False)
check("LA anderes Preisbild", is_top_offer('<img src="/landiprice.ashx?p=3.00&amp;ta=True">', 11.9), False)

# ---------- Verlauf ----------
cur = {"w__l": dict(preise.price_entry("l", 5.0), wineKey="w", wineGroup="g")}
recs, st = preise.build_records(cur, {}, "2026-12-01", "t1")
check("Verlauf beginnt", recs[0]["historyPrices"], [5.0])
recs, st = preise.build_records(cur, st, "2026-12-02", "t2")
check("gleicher Preis, kein neuer Punkt", recs[0]["historyPrices"], [5.0])
cur["w__l"]["price"] = 4.0
recs, st = preise.build_records(cur, st, "2026-12-03", "t3")
check("Preisänderung", (recs[0]["historyDates"], recs[0]["historyPrices"]), (["2026-12-01", "2026-12-03"], [5.0, 4.0]))
recs, st2 = preise.build_records({}, st, "2026-12-04", "t4", {"m"})
check("ausgefallener Händler: nichts schreiben", recs, [])
check("ausgefallener Händler: Stand bleibt", st2, st)
recs, st = preise.build_records({}, st, "2026-12-04", "t4", {"l"})
check("verschwunden", (recs[0]["available"], recs[0]["isPromo"]), (0, 0))
recs, st = preise.build_records({}, st, "2026-12-05", "t5", {"l"})
check("verschwunden nur einmal schreiben", recs, [])
recs, st = preise.build_records({}, st, "2027-03-01", "t6", {"l"})
check("nach 60 Tagen weg", st, {})


# ---------- Rohdaten (optional) ----------
def raw_report(folder):
    def load(name):
        path = os.path.join(folder, name)
        return json.load(open(path, encoding="utf-8")) if os.path.exists(path) else None

    rows = []
    d = load("lidl_raw.json")
    if d:
        plus = {it.get("fullTitle"): plus_offer(it) for it in d if it.get("lidlPlus")}
        out = []
        for it in d:
            kf = (it.get("keyfacts") or {}).get("description") or ""
            lis = [re.sub(r"<[^>]+>", "", x).strip() for x in re.findall(r"<li[^>]*>(.*?)</li>", kf, re.S)]
            out.append(lidl_price(it, lis, plus.get(it.get("fullTitle"), (0, 0))))
        rows.append(("lidl", d, out))
    d = load("migros_raw.json")
    if d:
        rows.append(("migros", d, [migros_price(p) for p in d]))
    d = load("aldi_raw.json")
    if d:
        rows.append(("aldi", d, [aldi_price(p) for p in d]))
    d = load("landi_raw.json")
    if d:
        rows.append(("landi", d, [preise.price_entry("landi", x.get("price"), promo=bool(x.get("topAngebot")),
                                                      label="Top Angebot",
                                                      size_ml=preise.parse_pack((x.get("props") or {}).get("Flaschengrösse", ""))[1])
                                  for x in d]))
    for name, raw, out in rows:
        ok = [e for e in out if e]
        promo = [e for e in ok if e["isPromo"]]
        sizes = sum(1 for e in ok if e["sizeMl"])
        print(f"{name:<7} {len(raw):4d} roh, {len(ok):4d} mit Preis, {len(promo):3d} Aktion, "
              f"{sizes:4d} mit Inhalt, min {min((e['price'] for e in ok), default=0):6.2f}, "
              f"max {max((e['price'] for e in ok), default=0):7.2f}")
        for e in promo[:3]:
            print(f"        Aktion: {e['price']:.2f} statt {e['regularPrice']:.2f} «{e['promoLabel']}» "
                  f"{e['promoFrom'] or ''}–{e['promoUntil'] or ''}")


if len(sys.argv) > 1:
    raw_report(sys.argv[1])

if failures:
    print("FEHLER:")
    for f in failures:
        print("  " + f)
    sys.exit(1)
print("Alle Prüfungen bestanden.")
