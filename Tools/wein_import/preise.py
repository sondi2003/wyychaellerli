"""Preise der Händler: gemeinsame Bausteine für alle Abruf-Skripte und merge_catalog.py.

Konzept: Docs/Preisalarm.md. Jedes fetch_*.py hängt an seine Katalogeinträge ein Feld
«price» (siehe price_entry) und, wenn der Wein schon im Katalog steht, «catalogMatch»
(Datensatzname, Produzent, Name, Jahrgang des bestehenden Eintrags). merge_catalog.py
ordnet daraus jedem Preis den Katalogeintrag zu und schreibt cloudkit_prices_ready.json.

Ein Preis hängt am **Datensatznamen** des Katalogeintrags (wineKey), nicht an einem neu
gerechneten Schlüssel: Die App findet Katalogeinträge über ihren Datensatznamen, und der
weicht bei Händler-Einträgen vom App-Schlüssel ab (Katalog-Betrieb.md, «Bekannte
Abweichungen»). Der Gruppenschlüssel ohne Jahrgang (wineGroup) wird dagegen aus Produzent
und Name gerechnet, genau wie die App ihn aus einem Katalogeintrag rechnen wird.

Ohne Abhängigkeiten ausserhalb der Standardbibliothek; mit test_preise.py prüfbar.
"""
from __future__ import annotations

import hashlib
import json
import re
import unicodedata
from datetime import datetime, timezone

# Höchstens so viele Preisänderungen je Eintrag im Verlauf.
HISTORY_LIMIT = 26
# Ein verschwundener Preis bleibt so lange mit available = 0 stehen, dann fällt er weg.
VANISHED_DAYS = 60


# ---------- Schlüssel ----------

def norm(value: str) -> str:
    """Wie DuplicateFinder.normalized in der App: ohne Akzente, klein, ss für ß, nur Buchstaben und Ziffern."""
    text = unicodedata.normalize("NFD", value or "")
    text = "".join(ch for ch in text if unicodedata.category(ch) != "Mn").lower().replace("ß", "ss")
    return "".join(ch for ch in text if ch.isalnum())


def catalog_key(producer: str, name: str, vintage: int) -> str:
    """Wie CatalogKey.make in der App (ohne Strichcode)."""
    basis = "_".join([norm(producer), norm(name), str(max(0, int(vintage or 0)))])
    return "wine_" + hashlib.md5(basis.encode("utf-8")).hexdigest()


def group_key(producer: str, name: str) -> str:
    """Derselbe Wein über alle Jahrgänge: wie catalog_key, aber ohne Jahrgang.

    Die App rechnet denselben Wert aus Produzent und Name eines Katalogeintrags
    (Docs/Preisalarm.md, 4.2). Wer die Regel ändert, ändert beide Seiten."""
    basis = "_".join([norm(producer), norm(name)])
    return "grp_" + hashlib.md5(basis.encode("utf-8")).hexdigest()


def price_record_name(wine_key: str, retailer: str) -> str:
    return f"{wine_key}__{retailer}"


def catalog_match(ck_wine: dict | None) -> dict | None:
    """Der bestehende Katalogeintrag aus cloudkit_weine.json, auf das Nötige gekürzt."""
    if not ck_wine or not ck_wine.get("recordName"):
        return None
    return {
        "recordName": ck_wine["recordName"],
        "producer": ck_wine.get("producer") or "",
        "name": ck_wine.get("name") or "",
        "vintage": int(ck_wine.get("vintage") or 0),
    }


# ---------- Zahlen und Gebinde ----------

def to_float(value) -> float:
    """«CHF 3.99», «7.95», «13,50», 4.5 -> float; Unlesbares -> 0."""
    if value is None or isinstance(value, bool):
        return 0.0
    if isinstance(value, (int, float)):
        return float(value)
    m = re.search(r"\d+(?:[.,]\d+)?", str(value).replace("’", "").replace("'", ""))
    return float(m.group(0).replace(",", ".")) if m else 0.0


def parse_pack(text: str) -> tuple:
    """Anzahl Flaschen und Inhalt je Flasche in ml aus Angaben wie «75 cl», «6 × 75 cl»,
    «à 6 x 75 cl», «Pro 0,75 l», «750 ml», «1.5 l», «3 l». Unbekannt -> (1, 0)."""
    t = (text or "").lower().replace("×", "x")
    count = 1
    m_count = re.search(r"(\d+)\s*x\s*\d", t)
    if m_count:
        count = int(m_count.group(1))
    m = re.search(r"(\d+(?:[.,]\d+)?)\s*(ml|cl|dl|lt\.?|liter|l)\b", t)
    if not m:
        return count, 0
    amount = float(m.group(1).replace(",", "."))
    unit = m.group(2)
    factor = {"ml": 1, "cl": 10, "dl": 100}.get(unit, 1000)
    return count, int(round(amount * factor))


# ---------- Ein Preis ----------

def price_entry(retailer: str, price, *, regular=0, member=0, promo=False, label="",
                promo_from=None, promo_until=None, size_ml=0, url="") -> dict | None:
    """Ein Preis je Flasche, wie er im Katalogeintrag unter «price» steht.

    - price, regular, member: Franken je Flasche. regular nur, wenn der Händler einen
      Normal- oder Streichpreis nennt und er höher ist; member = Preis nur für Kundenkarte.
    - promo: der Händler bezeichnet es selbst als Aktion (Rabatt, «Top Angebot»).
      Ein Streichpreis allein ist keine Aktion; ob er deutlich genug ist, entscheidet die App.
    - promo_from / promo_until: ISO-Datum (JJJJ-MM-TT), nur wenn der Händler es nennt.
    Ohne gültigen Preis -> None."""
    p = round(to_float(price), 2)
    if p <= 0:
        return None
    r = round(to_float(regular), 2)
    m = round(to_float(member), 2)
    return {
        "retailer": retailer,
        "price": p,
        "regularPrice": r if r > p else 0.0,
        "memberPrice": m if 0 < m < p else 0.0,
        "isPromo": 1 if promo else 0,
        "promoLabel": (label or "").strip() if promo else "",
        "promoFrom": promo_from if promo else None,
        "promoUntil": promo_until if promo else None,
        "sizeMl": int(size_ml or 0),
        "productURL": url or "",
    }


def iso_date_from_unix(seconds) -> str | None:
    """Unix-Zeit (Sekunden) -> Datum (JJJJ-MM-TT) in Schweizer Zeit.

    Händler L nennt Beginn und Ende einer Aktion als 00:00 und 23:59:59 Ortszeit. In UTC
    fiele der Beginn auf den Vortag; deshalb zählt der Tag in Europe/Zurich."""
    if not seconds:
        return None
    try:
        from zoneinfo import ZoneInfo
        return datetime.fromtimestamp(int(seconds), ZoneInfo("Europe/Zurich")).date().isoformat()
    except Exception:
        return datetime.fromtimestamp(int(seconds), timezone.utc).date().isoformat()


def prefer(a: dict | None, b: dict | None) -> dict | None:
    """Zwei Preise desselben Händlers für denselben Katalogeintrag (z. B. 75 cl und 50 cl):
    die Standardflasche gewinnt, sonst der kleinere Literpreis."""
    if not a:
        return b
    if not b:
        return a
    a_std, b_std = a.get("sizeMl") == 750, b.get("sizeMl") == 750
    if a_std != b_std:
        return a if a_std else b

    def per_litre(e):
        return e["price"] / e["sizeMl"] * 1000 if e.get("sizeMl") else e["price"]
    return a if per_litre(a) <= per_litre(b) else b


# ---------- Seitendaten einer Nuxt-Seite (Händler D) ----------

_NUXT_WRAPPERS = {"Reactive", "ShallowReactive", "Ref", "ShallowRef", "EmptyRef", "EmptyShallowRef"}


def nuxt_payload(page: str) -> list | None:
    """Das Feld aus <script id="__NUXT_DATA__">: eine flache Liste, in der Objekte über
    Indizes aufeinander verweisen (Format «devalue»)."""
    m = re.search(r'<script[^>]*id="__NUXT_DATA__"[^>]*>(.*?)</script>', page or "", re.S)
    if not m:
        return None
    try:
        data = json.loads(m.group(1))
    except Exception:
        return None
    return data if isinstance(data, list) else None


def nuxt_resolve(payload: list, index: int, depth: int = 0):
    """Löst den Wert an index samt aller Verweise auf (Tiefe begrenzt)."""
    if depth > 40 or not (0 <= index < len(payload)):
        return None
    value = payload[index]
    if isinstance(value, list):
        if value and isinstance(value[0], str) and value[0] in _NUXT_WRAPPERS:
            return nuxt_resolve(payload, value[1], depth + 1) if len(value) > 1 and isinstance(value[1], int) else None
        if value and isinstance(value[0], str) and value[0] in {"Set", "Map", "Date", "BigInt", "RegExp", "null", "undefined", "NaN"}:
            return None
        return [nuxt_resolve(payload, v, depth + 1) if isinstance(v, int) and not isinstance(v, bool) else v for v in value]
    if isinstance(value, dict):
        return {k: (nuxt_resolve(payload, v, depth + 1) if isinstance(v, int) and not isinstance(v, bool) else v)
                for k, v in value.items()}
    return value


def nuxt_find(payload: list, *keys: str) -> dict | None:
    """Das erste Objekt, das alle keys trägt, aufgelöst."""
    for i, value in enumerate(payload):
        if isinstance(value, dict) and all(k in value for k in keys):
            resolved = nuxt_resolve(payload, i)
            if isinstance(resolved, dict):
                return resolved
    return None


# ---------- Verlauf und verschwundene Preise ----------

def build_records(current: dict, state: dict, today: str, now_iso: str,
                  active_retailers: set | None = None) -> tuple:
    """Aus den heutigen Preisen (Datensatzname -> Eintrag mit wineKey/wineGroup/…) und dem
    gespeicherten Stand die Datensätze für CloudKit und den neuen Stand.

    - Verlauf: ein Wert je Preisänderung (Datum, Preis), höchstens HISTORY_LIMIT.
    - Fehlt ein Preis heute, der gestern da war: available = 0, Verlauf bleibt.
      Nach VANISHED_DAYS ohne Preis fällt er ganz weg.
    - active_retailers: Händler, deren Abruf heute geklappt hat. Preise anderer Händler
      bleiben unverändert im Stand und werden nicht geschrieben; ein ausgefallener Abruf
      lässt so keine Preise verschwinden. None heisst: alle Händler gelten als abgerufen."""
    records, new_state = [], {}
    for rname, entry in current.items():
        old = state.get(rname) or {}
        history = list(old.get("history") or [])
        if not history or history[-1][1] != entry["price"]:
            history.append([today, entry["price"]])
        history = history[-HISTORY_LIMIT:]
        record = dict(entry, recordName=rname, available=1, fetchedAt=now_iso,
                      historyDates=[d for d, _ in history], historyPrices=[p for _, p in history])
        records.append(record)
        new_state[rname] = {"history": history, "record": {k: v for k, v in record.items()
                                                           if k not in ("historyDates", "historyPrices")},
                            "lastSeen": today}
    for rname, old in state.items():
        if rname in current:
            continue
        retailer = (old.get("record") or {}).get("retailer")
        if active_retailers is not None and retailer not in active_retailers:
            new_state[rname] = old
            continue
        last_seen = old.get("lastSeen") or today
        try:
            gone_days = (datetime.fromisoformat(today) - datetime.fromisoformat(last_seen)).days
        except ValueError:
            gone_days = 0
        if gone_days > VANISHED_DAYS:
            continue
        if (old.get("record") or {}).get("available") == 0:
            new_state[rname] = old  # schon als verschwunden geschrieben
            continue
        history = old.get("history") or []
        record = dict(old.get("record") or {}, recordName=rname, available=0, isPromo=0, promoLabel="",
                      promoFrom=None, promoUntil=None, fetchedAt=now_iso,
                      historyDates=[d for d, _ in history], historyPrices=[p for _, p in history])
        records.append(record)
        new_state[rname] = dict(old, record={k: v for k, v in record.items()
                                             if k not in ("historyDates", "historyPrices")})
    return records, new_state
