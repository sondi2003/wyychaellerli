# Preisalarm – Konzept (Entwurf, 8.12.2026)

Dieses Papier hält fest, wie ein Preisalarm in Wyychällerli aussehen soll. Gebaut sind bis 8.12.2026 der Abruf der Preise (2.3–2.5) und der Abschnitt „Preise“ auf den Detailseiten (5); Beobachten und Mitteilungen fehlen noch.

**Ziel:** Der Nutzer wählt Weine aus, die er beobachten will. Ist einer davon bei einem Händler in Aktion oder unter einem gewählten Preis, meldet sich die App mit einer Mitteilung, etwa „Aktion bei <Händler>: Humagne Rouge, 12.90 statt 16.90 Fr., bis Montag“.

**Grundentscheide (Richard, 8.12.2026):**
- Die Preise kommen über den eigenen Abruf, wie heute das Sortiment (`Tools/wein_import`).
- **Lokale Mitteilungen genügen.** Es gibt keinen Push-Server und keine CloudKit-Abos. Die App prüft selbst und meldet sich selbst.
- Gewicht liegt auf einer durchdachten Logik dafür, was beobachtet wird und wann eine Meldung kommt.
- **Alle Abruf-Skripte liefern künftig den Preis** (Richard, 8.12.2026), nicht nur das eine, das ihn heute schon speichert.
- **Eine eigene Rubrik „Preisalarm“ in den Einstellungen**, einstellbar je Wein. Beobachten lassen sich Weine aus dem eigenen Keller **und** aus dem Katalog.
- **Alles lässt sich ganz abschalten** (Richard, 8.12.2026): Die Rubrik „Preisalarm“ bekommt einen Hauptschalter. Aus heisst: keine Prüfung, keine Mitteilungen, keine Preisabfragen und **auch kein Abschnitt „Preise“** auf den Detailseiten. Vorgabe ist an; wer keine Preise sehen will, sieht nirgends welche.
- **Der Abschnitt „Preise“ ist eingeklappt** (Richard, 8.12.2026): Standard ist eine Zeile mit dem günstigsten Angebot, die volle Liste nur nach Aufklappen.
- **Händlernamen sind in der App sichtbar** (Richard, 8.12.2026): im Abschnitt „Preise“, in der Rubrik „Preisalarm“ und in den Mitteilungen. Code, Bezeichner und Doku bleiben neutral („Händler“, Kürzel wie im Feld `source`); den angezeigten Namen liefert eine Zuordnung Kürzel → Name an einer einzigen Stelle.

Rahmen: Die App bleibt privat (TestFlight, siehe Plattformen-und-Release.md). Preise der Händler sind Fremddaten wie das Sortiment. Ohne App Store gibt es keine In-App-Käufe, „Abo“ heisst hier nur „Meldungen abonnieren“.

---

## 1. Überblick

```
Server (täglich)            CloudKit, öffentlich        Gerät
fetch_*.py  ── Preise ──▶   CatalogPrice  ◀── lesen ──  Hintergrundprüfung
merge/prices.py             (je Wein × Händler)         ├─ Beobachtungen (Core Data, privat)
n8n schreibt                                            ├─ Vergleich mit zuletzt Gemeldetem
                                                        └─ lokale Mitteilung
```

- Der Server weiss nicht, wer was beobachtet. **Die Beobachtungsliste verlässt das Gerät nie**, nur über die private iCloud-Synchronisation des Kellers.
- Das Gerät fragt nur die Preise der beobachteten Weine ab. Das sind wenige Datensätze, schnell und ohne Kosten.

---

## 2. Preisdaten

### 2.1 Was die Händler liefern (geprüft am 8.12.2026)

Grundlage: die Rohdateien aller fünf Skripte vom 8.12.2026 (`*_raw.json`, von Richard vom Server), dazu je eine Produktseite der beiden Händler, deren Skript nur Teile der Seite speichert. Die Händler stehen hier als Buchstaben, damit die Doku neutral bleibt; welcher gemeint ist, zeigt der Name des Skripts in `Tools/wein_import`.

| Händler | Preis | Aktion erkennbar | Normalpreis | Gültig bis | Gebinde | Heute im Skript |
|---|---|---|---|---|---|---|
| Händler L (84 Einträge) | `price.price` | `price.discount` (Text „-25%“, Prozent), 31 mit Rabatt | `price.oldPrice` / `discount.deletedPrice` | **ja**: `storeStartDate`/`storeEndDate` (Unix-Zeit), bei 61 von 84 | im Titel | nicht gespeichert |
| Händler M (498) | `offer.price.effectiveValue` | `offer.promotionPrice` und Abzeichen `PERCENTAGE_PROMOTION` („20%“), 87 Aktionen | `offer.price` (Text „statt“) | **nein** | `offer.quantity` („75 cl“, „6 × 75 cl“), `price.multiplier`; Preis gilt fürs ganze Gebinde | geladen, verworfen |
| Händler A (95) | `price.amountRelevant` in Rappen | nur indirekt: `price.wasPriceDisplay` bei 29 | `wasPriceDisplay` (Text „CHF 3.99“) | **nein**; `onSaleDate` ist „verfügbar ab“ | `sellingSize` („750 ml“) | nicht gespeichert |
| Händler D (756) | Seitendaten `priceSingleUnit.raw` (Flasche); JSON-LD `offers.price` ist der Kartonpreis (6 Flaschen) und fehlt auf Aktionsseiten | ja: `priceSingleUnit.insteadPrice` und `percentage` (Beispiel: 5.95 statt 7.95, 25 %) | `insteadPrice.raw` | **nein**: `promotionFrom`/`promotionTo` gibt es, sie waren aber auch bei der Aktion leer | „à 6 x 75 cl“, `box_item_count` | nicht gespeichert |
| Händler LA (188) | JSON-LD `offers.price` | ja, als Kennzeichen „Top Angebot“: `<span class="product-metadata is-top-angebot">`, Preisbild mit `ta=True`, Zusatz „nur solange Vorrat“ | **nein** | nein („solange Vorrat“) | `Flaschengrösse` | Preis gespeichert (`price`, `priceDate`), Kennzeichen nicht |

Folgerungen:

- **Alle fünf liefern einen Preis.** Für „Aktion“ genügen die Händlerangaben bei L, M und D. LA kennzeichnet „Top Angebot“, nennt aber keinen Normalpreis; A nennt nur Streichpreise. Bei beiden hilft der Preisverlauf (2.4): Die App vergleicht mit dem üblichen Preis.
- **Ein Enddatum gibt es nur bei L.** Bei M, A und D heisst es in der Meldung „Aktion, laut Onlineshop am <Datum>“ statt „bis …“. Der tägliche Lauf merkt, wann eine Aktion verschwindet.
- **Gebinde vereinheitlichen.** M nennt Preise fürs Gebinde (6 × 75 cl), D im JSON-LD den Kartonpreis. Gespeichert wird immer der **Preis je Flasche** und `sizeMl`; die App rechnet bei anderen Grössen auf 75 cl um.
- **Kleine Preissenkungen sind keine Aktion.** Bei A sind die Streichpreise meist dauerhafte Senkungen um wenige Rappen (3.99 → 3.89). Deshalb gilt die Schwelle (3.2) auch hier. Gemeldet wird nur, was mindestens 15 % unter dem Normalpreis liegt oder vom Händler als Aktion bezeichnet wird **und** über der Schwelle liegt.
- **Mitgliederpreise.** L hat zusätzlich einen Preis nur für Inhaber seiner Kundenkarte (`lidlPlus`). Vorschlag: nicht melden, aber im Abschnitt „Preise“ als Zusatz zeigen.
- **„Top Angebot“ bei LA** (geprüft am 8.12.2026, Radio Boka Tempranillo, 4.95): Oft ist das ein Sonderposten, also ein Wein, der nur kurz und solange Vorrat im Sortiment ist. Es gibt dann keinen früheren Preis zum Vergleich. Vorschlag: `isPromo = 1` setzen, ohne Normalpreis. Die Meldung lautet „Top Angebot bei <Händler>, solange Vorrat“ statt „x % günstiger“. Für die Bedingung `promo` zählt das Kennzeichen allein.
- **Kein Wein.** In den Daten von L stehen auch Bier und Whisky. Die Skripte filtern das für den Katalog schon; für Preise gilt derselbe Filter.
- **D liest heute nur das JSON-LD.** Für Flaschenpreis und Aktion braucht das Skript die Seitendaten (`<script id="__NUXT_DATA__">`, ein JSON-Feld, in dem Objekte über Indizes aufeinander verweisen; aufzulösen wie `devalue`). Gesucht wird das Objekt mit `priceSingleUnit`. Geprüft am 8.12.2026 an einer Seite mit und einer ohne Aktion (Aktion: Moscato d'Asti, 5.95 statt 7.95 je Flasche, 25 %, `netPrice` 5.50 ohne Mehrwertsteuer). Auf der Aktionsseite fehlt das JSON-LD-Angebot ganz: Ein Skript, das nur das JSON-LD liest, verliert genau die Aktionen.
- **D zeigt auf jeder Produktseite empfohlene Weine** in einem reicheren Format: `price` (Karton), `standardPrice`, `unit_price` (Flasche), `discount_percent`, `has_discount`, **`promo_current_week`** und **`promo_next_week`**, `box_item_count`, `content_size`. Die Wochenkennzeichen wären für „ab nächster Woche in Aktion“ wertvoll. Sie stehen aber nur bei den Empfehlungen, nicht beim Wein der Seite. Woher die Seite sie lädt (eine Such-Schnittstelle), ist nicht gefunden; sie werden schon in die Seite eingebettet ausgeliefert.
- **Händler M führt auch Weine mit dem Abzeichen von D** (158 Einträge). Der Preis gilt dann für M, nicht für D.

### 2.2 Onlineshop und Laden

Gelesen werden Onlineshops. Preise und Aktionen im Laden können abweichen, etwa bei Aktionen nur im Laden oder regionalen Preisen. Die App sagt deshalb immer „laut Onlineshop“ und nennt den Stand.

### 2.3 Wann abrufen

- Aktionen wechseln wöchentlich, aber nicht bei allen Händlern am selben Tag. Ein Abruf nur am Sonntag sieht eine Aktion ab Donnerstag erst drei Tage später, eine Aktion von Dienstag bis Montag fast gar nicht.
- **Deshalb ein eigener täglicher Preislauf**, getrennt vom Sortiment am Sonntag:
  - Er holt nur Preise, keine Bilder und keine neuen Weine.
  - Er ist leicht und schnell.
  - Er läuft früh morgens, damit die Mitteilung am Vormittag kommen kann.
- Der Sonntagslauf bleibt, wie er ist.
- **Stand 8.12.2026:** Die Preise kommen bereits aus dem Sonntagslauf (`merge_catalog.py` schreibt `cloudkit_prices_ready.json`). Der tägliche Lauf fehlt noch. Einfachste Variante: `run_all.py` per Cron täglich um 04:00 statt nur sonntags; der Workflow „Preise in CloudKit“ (2.5) läuft ohnehin täglich um 05:30 und tut nichts, wenn keine neue Preisdatei da ist. Der Sortimentsimport bleibt am Sonntag; die Ready-Dateien für neue Weine werden an den übrigen Tagen nur neu geschrieben. Dauert der Abruf länger als 90 Minuten, kommen die Preise erst am Folgetag. Bis dahin sind Preise bis zu sieben Tage alt, und Regel 1 aus 4.3 (höchstens 48 Stunden) lässt keine Meldung durch. Für Schritt 2 (Preise anzeigen) reicht der Sonntag.

### 2.4 Datensatz `CatalogPrice` (öffentliche Datenbank)

Ein Datensatz je Wein und Händler. Er wird überschrieben, nicht angehängt.

| Feld | Typ | Inhalt |
|---|---|---|
| Datensatzname | – | `<wineKey>__<Händlerkürzel>` |
| `wineKey` | String, abfragbar | Datensatzname des Katalogeintrags (`CatalogWine`) |
| `wineGroup` | String, abfragbar | Schlüssel **ohne Jahrgang** (siehe 4.2) |
| `retailer` | String | Kürzel des Händlers, wie `source` |
| `price` | Double | aktueller Preis in Franken, Flasche |
| `regularPrice` | Double | Normalpreis, wenn der Händler ihn nennt, sonst 0 |
| `memberPrice` | Double | Preis nur mit Kundenkarte, sonst 0; nie Anlass für eine Meldung |
| `isPromo` | Int64 | 1 = Aktion laut Händler |
| `promoLabel` | String | Bezeichnung des Händlers („-20%“, „Top Angebot“, „4+2 gratis“) |
| `promoFrom`, `promoUntil` | Date | Beginn und Ende der Aktion, wenn bekannt |
| `sizeMl` | Int64 | Inhalt der Flasche in ml, für den Literpreis; Preise gelten je Flasche, auch bei Kartons |
| `productURL` | String | Produktseite im Onlineshop |
| `available` | Int64 | 0 = nicht mehr im Sortiment |
| `historyPrices`, `historyDates` | Liste Double, Liste Date | Preisverlauf, höchstens 26 Werte |
| `fetchedAt` | Date | Zeitpunkt des Abrufs |

- Der kurze Verlauf erlaubt „günstiger als sonst“ auch bei Händlern, die keine Aktion kennzeichnen. Massstab ist der übliche Preis der letzten acht Wochen.
- Nicht mehr im Sortiment: `available = 0`, nicht löschen. So erkennt die App „wieder erhältlich“.
- Neue Felder und Indizes: in Development anlegen, für Production „Deploy Schema Changes“ (Daten-und-Freigabe.md).
- **Zuordnung über den Datensatznamen, nicht über einen neu gerechneten Schlüssel.** Die Händler-Skripte rechnen ihre Datensatznamen anders als `CatalogKey.make` (Katalog-Betrieb.md, „Bekannte Abweichungen“, Punkt 1). Die App findet Katalogeinträge aber über ihren Datensatznamen (`CatalogDirectory.byKey`). Deshalb hängt jeder Preis am echten Datensatznamen: Steht der Wein schon im Katalog, nimmt das Skript ihn aus `cloudkit_weine.json` (`catalogMatch`; Export über `Docs/n8n-katalog-export.json`, muss vor `run_all.py` laufen); ist er neu, nimmt `merge_catalog.py` den Eintrag, in dem er aufgeht (auch nach dem Zusammenführen über Strichcodes). Die Abweichung der Schlüssel bleibt ein eigenes Thema (Doppelte), ist aber keine Voraussetzung mehr.
- **Ohne Ziel kein Preis:** LANDI-Weine, die in `dedupe_landi.py` als „gleich“ entschieden wurden, nennen ihr Gegenstück nicht. Bei genau einem Kandidaten nimmt das Skript diesen, bei mehreren bleibt der Preis weg; `merge_catalog.py` zählt solche Fälle („ohne Katalogeintrag“).
- **Ablauf in den Skripten:** Jedes `fetch_*.py` hängt an seine Einträge `price` und `catalogMatch` (Bausteine in `Tools/wein_import/preise.py`, Prüfung mit `test_preise.py`). `merge_catalog.py` entfernt beide Felder aus der Datei für neue Weine und schreibt `cloudkit_prices_ready.json`. Den Verlauf führt es in `preise_stand.json` (nie löschen). Fällt ein Händler aus, bleiben seine Preise unverändert stehen, statt zu verschwinden. Ein verschwundener Preis wird einmal mit `available = 0` geschrieben.

### 2.5 Schema in CloudKit und n8n-Workflow

**Workflow `Docs/n8n-preise.json` („Preise in CloudKit“, seit 8.12.2026):**
- Von Hand oder täglich um 05:30 (Zeitzone Europe/Zurich); importiert ist er inaktiv.
- Ein Code-Knoten. Oben stehen `ZIEL` (Vorgabe `development`), `TROCKENLAUF` (Vorgabe `true`: nur lesen und berichten) und die beiden Schlüssel-IDs (`KEY_ID_DEV`, `KEY_ID_PROD`; im Repo Platzhalter). Den privaten Schlüssel liest er wie die übrigen Workflows aus `/home/node/wein_import/ck-dev.pem` bzw. `ck-prod.pem`; nötig ist `NODE_FUNCTION_ALLOW_BUILTIN=crypto,fs`.
- Bricht ab, wenn `status.json` einen Fehler meldet. Liest `cloudkit_prices_ready.json`, prüft jeden Datensatz (Name = `<wineKey>__<Händler>`, `wineKey` in der Form `wine_…` oder `ean_…`, Gruppenschlüssel, Preis > 0) und schreibt in Blöcken zu 200 mit `forceReplace`: Der Datensatz wird ganz ersetzt, ein fehlendes Feld (z. B. kein Aktionsende) ist danach leer.
- Daten: Preise als `DOUBLE`, Kennzeichen und Inhalt als `INT64`, Tage ohne Uhrzeit (Aktion, Verlauf) als Zeitpunkt 12:00 UTC, damit der Tag in Europa nicht kippt; `fetchedAt` als genauer Zeitpunkt. Die Typen stehen ausdrücklich in der Anfrage, sonst legte CloudKit beim ersten Schreiben einen glatten Preis wie 10.0 als `INT64` an.
- Nach einem fehlerfreien Lauf wird die Datei in `cloudkit_prices_geschrieben.json` umbenannt; bei Fehlern bleibt sie liegen und der nächste Lauf schreibt sie nochmals. Ergebnis als Bericht im Knoten (je Händler Preise, Aktionen, nicht mehr erhältlich; Fehlerbeispiele). Telegram ist nicht angehängt.
- Geprüft am 8.12.2026 nur mit Testdaten und nachgebildeter CloudKit-Antwort, noch nicht gegen CloudKit.


- **Development:** Typ und Felder **von Hand** in der Konsole anlegen (Record Types → +), Namen und Typen wie in 2.4: Strings `wineKey`, `wineGroup`, `retailer`, `promoLabel`, `productURL`; Double `price`, `regularPrice`, `memberPrice`; Int(64) `isPromo`, `sizeMl`, `available`; Date/Time `promoFrom`, `promoUntil`, `fetchedAt`; Listen `historyDates` (Date/Time) und `historyPrices` (Double). Schreiben mit dem Server-Schlüssel legt **kein** Schema an, auch nicht in Development: Am 8.12.2026 kamen alle 1426 Datensätze mit „NOT_FOUND could not find record_type with name 'CatalogPrice'“ zurück. Danach:
  - Indizes: `wineKey` und `wineGroup` abfragbar (QUERYABLE), `recordName` abfragbar wie bei `CatalogWine`;
  - Indizes im Fenster „Add Index“: Record Type `CatalogPrice`, Name frei (am einfachsten wie das Feld), Type QUERYABLE, Field das Feld;
  - Rechte wie bei `CatalogWine`; `_icloud` braucht **Create**, sonst kommt „ACCESS_DENIED CREATE operation not permitted“ (der Server-Schlüssel schreibt in dieser Rolle);
  - Typen genau prüfen: `historyPrices` war zuerst als Date/Time-Liste angelegt, das gab „expected type TIMESTAMP_LIST“. Ein Feldtyp lässt sich nicht ändern, nur löschen und neu anlegen (in Development, vor dem ersten Deploy).
  - Stand 8.12.2026: erster Schreiblauf nach Development mit 1426 Preisen, 0 Fehler.
- **Production:** „Deploy Schema Changes“ im Dashboard. Das hängt nicht an einer App-Version; alte App-Versionen kennen den Typ nicht und lassen ihn einfach liegen.
- **Reihenfolge:** Preisdatei nach Development schreiben → Debug-Build der App gegen Development → Schema nach Production → erster Import nach Production (nur mit ausdrücklicher Freigabe) → TestFlight-Build.

---

## 3. Was der Nutzer beobachtet

### 3.1 Wo man einen Wein beobachtet

| Ort | Auslöser |
|---|---|
| Detailseite eines Kellerweins | Knopf „Preis beobachten“ |
| Detailseite eines Katalogweins (Statistik, Suche, Länderblatt) | derselbe Knopf, auch ohne Flasche im Keller |
| Letzte Flasche getrunken | Die bestehende Frage „Ins Archiv?“ bekommt den Zusatz „Nachkaufen? Preis beobachten“ |
| Wenig Bestand | optional später: Vorschlag ab einer Flasche, nie automatisch |

Beobachten geht nur bei Weinen, die im Katalog stehen, denn nur sie haben Preise. Ein Kellerwein findet seinen Katalogeintrag wie heute: zuerst über den Strichcode, sonst über den Schlüssel aus Produzent, Name und Jahrgang. Ohne Eintrag erscheint der Knopf nicht. Kein toter Knopf.

### 3.2 Einstellungen je Wein

Ein kleines Blatt mit vernünftigen Vorgaben, sodass ein Tipp auf „Beobachten“ genügt:

| Einstellung | Vorgabe | Wahl |
|---|---|---|
| Jahrgang | **jeder Jahrgang** | nur dieser Jahrgang |
| Melden bei | **Aktion oder deutlich günstiger als sonst** | unter einem Preis (Franken) · wieder erhältlich |
| Händler | **alle** | Auswahl (siehe „Meine Händler“) |
| Dauer | **bis ich aufhöre** | 3 Monate · bis zur ersten Meldung |

„Deutlich günstiger als sonst“ heisst: mindestens 15 % unter dem üblichen Preis der letzten acht Wochen. Die Schwelle steht in einer Konstante, mit Test.

### 3.3 Rubrik „Preisalarm“ in den Einstellungen

Die Rubrik ist der Ort, an dem alle Beobachtungen zusammenlaufen. Die Knöpfe auf den Detailseiten sind nur Abkürzungen dorthin.

- Hauptschalter „Preisalarm“: aus = keine Prüfung, keine Abfragen, keine Mitteilungen und kein Abschnitt „Preise“ auf den Detailseiten (siehe Grundentscheide)
- **Beobachtete Weine** in zwei Gruppen:
  - **Aus meinem Keller:** Weine mit Flaschen oder im Archiv;
  - **Aus dem Katalog:** Weine, die man nicht im Keller hat, etwa einen Wein, den man bei Freunden getrunken hat.

  Jede Zeile zeigt den günstigsten aktuellen Preis und ein Kennzeichen „Aktion“. Ein Tipp öffnet die Einstellungen des Weins (3.2). Wischen entfernt den Wein.
- **„Wein hinzufügen“**: öffnet eine Auswahl mit zwei Reitern:
  - „Mein Keller“: nur Weine mit Katalogeintrag, die anderen ausgegraut mit Hinweis;
  - „Katalog“: die bestehende Katalogsuche (`CatalogSearch`).
- **„Ganzen Keller beobachten“**: Schalter, Vorgabe aus. Er beobachtet jeden Kellerwein mit Katalogeintrag mit den Vorgaben aus 3.2. Einzelne Weine lassen sich weiter anpassen oder ausnehmen. Neue Weine kommen von selbst dazu. Damit das nicht zur Flut wird, gelten die Sammelmeldung (4.4) und „Meine Händler“.
- **Meine Händler:** wo man überhaupt einkauft; gilt als Vorgabe für neue Beobachtungen
- Uhrzeit „frühestens ab“ (Vorgabe 8 Uhr), nachts keine Meldung

### 3.4 Datenmodell auf dem Gerät

Neue Core-Data-Entität `PriceWatch` (privat, mit CloudKit synchronisiert, also auf allen Geräten gleich):

| Attribut | Typ | Standard |
|---|---|---|
| `id` | UUID | – |
| `wineKey` | String | "" |
| `wineGroup` | String | "" |
| `name` | String | "" (für die Anzeige, falls der Katalog fehlt) |
| `anyVintage` | Bool | true |
| `conditionRaw` | String | "promo" (`promo`, `below`, `available`) |
| `maxPrice` | Double | 0 |
| `retailers` | String | "" (leer = alle, sonst Kürzel mit Komma) |
| `expiresAt` | Date | optional |
| `excluded` | Bool | false (nur bei „Ganzen Keller beobachten“: diesen Wein ausnehmen) |
| `createdAt` | Date | – |

Alle Attribute mit Standardwert (CloudKit-Pflicht). Eine neue Entität braucht keine Migration bestehender Daten, aber ein Schema-Deploy.

Was schon gemeldet wurde, gehört **nicht** in die Synchronisation, sondern je Gerät in `UserDefaults`. Sonst meldet ein Gerät nichts, weil das andere schon gemeldet hat, das der Nutzer gerade nicht in der Hand hält.

---

## 4. Wann eine Meldung kommt

### 4.1 Prüfung

- **Hintergrund:** `BGAppRefreshTask`, einmal am Tag angefragt, frühestens nach dem Preislauf. iOS entscheidet selbst, wann. Bei regelmässig genutzten Apps ist das meist täglich, garantiert ist es nicht.
- **Beim Öffnen der App:** dieselbe Prüfung, höchstens alle sechs Stunden. So geht nichts verloren, wenn der Hintergrund ausfällt.
- Abfrage: `CatalogPrice` mit `wineGroup IN <beobachtete Gruppen>`, bei Bedarf in Paketen.

### 4.2 Jahrgang

Händler führen oft einen anderen Jahrgang als den im Keller, oder gar keinen. Die Vorgabe ist deshalb „jeder Jahrgang“. Dafür trägt jeder Preis einen Gruppenschlüssel ohne Jahrgang: `"grp_" + md5(norm(Produzent) + "_" + norm(Name))`, mit derselben Normalisierung wie `CatalogKey.make` (ohne Akzente, klein, ss für ß, nur Buchstaben und Ziffern). Das Skript rechnet ihn aus dem Katalogeintrag, an dem der Preis hängt (`preise.group_key`); die App rechnet ihn genauso aus ihrem Katalogeintrag. Wer die Regel ändert, ändert beide Seiten. Die Meldung nennt dann den Jahrgang des Angebots: „Humagne Rouge 2025 (dein Keller: 2024)“.

### 4.3 Regeln

Eine Meldung entsteht für eine Beobachtung und einen Händler, wenn alles gilt:

1. Der Preis ist neuer als `fetchedAt` vor höchstens 48 Stunden. Alte Daten melden nie.
2. Die Bedingung trifft zu:
   - `promo`: `isPromo = 1`, oder der Preis liegt mindestens 15 % unter dem üblichen Preis;
   - `below`: der Preis liegt unter `maxPrice`;
   - `available`: vorher `available = 0`, jetzt 1.
3. Der Händler ist erlaubt (Beobachtung oder „Meine Händler“).
4. **Noch nicht gemeldet:** Die Signatur aus Wein, Händler, Preis und Aktionsende steht nicht in der Liste der gemeldeten. Dieselbe Aktion meldet sich nur einmal, ein weiterer Preissturz in derselben Aktion wieder.
5. Die Beobachtung ist nicht abgelaufen.

### 4.4 Zusammenfassen statt Flut

- Ein Treffer ergibt eine Mitteilung mit Wein, Händler, Preis, Normalpreis und Enddatum.
- Ab drei Treffern in einer Prüfung ergibt es eine Sammelmitteilung: „3 beobachtete Weine sind in Aktion“. Ein Tipp öffnet die Liste.
- Höchstens eine Sammelmitteilung pro Tag.
- Mitteilungen erst ab der eingestellten Uhrzeit. Wird früher geprüft, wird die Meldung auf diese Zeit gelegt.

### 4.5 Tipp auf die Mitteilung

Der Tipp öffnet die Detailseite des Weins mit dem Abschnitt „Preise“. Das läuft über den bestehenden `NotificationRouter`, mit eigenem Ziel. Wie dort gilt: Während der Party oder des Startbildschirms öffnet nichts, der gesperrte Keller bleibt gesperrt.

---

## 5. Oberfläche

- **Abschnitt „Preise“** auf den Detailseiten von Keller- und Katalogwein (gebaut 8.12.2026, eingeklappt mit „ab“-Preis; `CatalogPriceCard`, Modell `CatalogPrice`, Tests `CatalogPriceTests`):
  - Platz: Katalogseite nach „In deinem Keller“, Kellerseite nach der Bewertung. Ohne Preis keine Karte.
  - **eingeklappt** (Vorgabe, bei jedem Öffnen der Seite): nur „Preise“, rechts „ab 12.95“ und ein Pfeil. Der „ab“-Preis ist der tiefste erhältliche Flaschenpreis, 75 cl vor anderen Grössen; ist er eine Aktion, steht er in der Akzentfarbe. Ist nichts mehr erhältlich: „nicht mehr erhältlich“. Ein Tipp auf die Kopfzeile klappt auf und zu (Test `collapsedSummaryUsesTheCheapestBottle`);
  - **aufgeklappt** darunter je Händler eine Zeile; die günstigste oben, verglichen über den Preis je 75 cl; nicht mehr erhältliche grau zuunterst;
  - Aktion: Preis in der Akzentfarbe, alter Preis durchgestrichen, Kennzeichen „Aktion −25 % bis Mo., 14.12.“ (ein eigener Name des Händlers wie „Top Angebot“ steht ohne „Aktion“); nach dem Enddatum gilt der Preis als gewöhnlicher;
  - andere Grösse: „1 l · 11.93 je 75 cl“; Kundenkartenpreis als graue Zeile;
  - unten „Laut Onlineshops, Stand heute 5:30. Im Laden kann der Preis abweichen.“; ein Tipp auf die Zeile öffnet den Onlineshop. Die Karte schneidet nicht zu (`.clipped()` kappte den Schatten an den Ecken);
  - **Abfrage über `wineGroup`** (`CatalogKey.group`, Test gegen Werte aus `preise.py`): Hat der Jahrgang keinen Preis, zeigt die Karte andere Jahrgänge desselben Weins, je Händler den günstigsten, mit Hinweis. Die Läden führen oft nur den aktuellen Jahrgang;
  - Kellerwein: Der Katalogeintrag kommt aus `CatalogCenter.lookup` (Strichcode, Schlüssel, Suchwort), wie bei der Karte „Gemeinsamer Katalog“;
  - Laden über `.loadsCatalogPrices(_:into:)` an der Seite, nicht in der Karte: Ein leerer Platzhalter für die `.task` gab im `VStack` eine doppelte Lücke;
  - Preise in Schweizer Schreibweise in jeder App-Sprache („12.90“), kaufmännisch gerundet; Händlernamen nur in `Retailer.displayName`;
  - Vorführung im Simulator: `SIMCTL_CHILD_CATALOG_DEMO_PRICES=1` liefert für jeden Katalogwein vier erfundene Preise (nur DEBUG);
  - darunter später der Knopf „Preis beobachten“ oder „Wird beobachtet“ (Schritt 3).
- **Einstellungen → „Preisalarm“** wie in 3.3.
- Mitteilungen erst nach dem ersten Tipp auf „Beobachten“ erfragen, nicht beim Start. So ist es heute schon bei den Vorschlägen.
- Vor dem Bau eine Vorschau der drei Stellen: Abschnitt „Preise“, Blatt „Beobachten“, Liste in den Einstellungen.

---

## 6. Offene Entscheide

1. ~~Händlernamen in der App~~ – entschieden: sichtbar (siehe Grundentscheide).
2. **Beobachtung über Jahrgänge.** Ist die Vorgabe „jeder Jahrgang“ richtig?
3. **Schwelle „deutlich günstiger“.** 15 % unter dem Preis der letzten acht Wochen?
4. ~~Preise auch ohne Beobachtung zeigen~~ – entschieden 8.12.2026: für jeden Katalogwein, damit sich prüfen lässt, ob die Daten taugen.

---

## 7. Reihenfolge

| Schritt | Inhalt | Ergebnis |
|---|---|---|
| 1a | ~~Preisfelder in die Skripte, Preisdatei~~ – erledigt 8.12.2026 (2.4) | `cloudkit_prices_ready.json` |
| 1b | ~~n8n-Workflow für `CatalogPrice`~~ – gebaut 8.12.2026 (2.5); offen: erster Lauf in Development, Indizes, Deploy, täglicher Cron für `run_all.py` | Preise im Katalog |
| 2 | ~~Abschnitt „Preise“ auf den Detailseiten~~ – gebaut 8.12.2026 (5) | sichtbar, ob die Daten taugen |
| 3 | `PriceWatch`, Blatt „Beobachten“, Rubrik „Preisalarm“ mit Keller und Katalog | Beobachten ohne Meldung |
| 4 | Prüfung (Hintergrund und beim Öffnen), Regeln, lokale Mitteilungen, Sprung zum Wein | Preisalarm |
| 5 | Zusatz bei der letzten Flasche, „Ganzen Keller beobachten“, Sammelmitteilung, Feinschliff | Komfort |

Tests, die das Konzept festhalten sollen (Swift Testing, wie die übrigen):
- Regeln aus 4.3: alte Daten melden nie, dieselbe Aktion meldet nur einmal, Händlerfilter, Ablauf;
- Schwelle aus 3.2;
- Gruppenschlüssel ohne Jahrgang;
- Zusammenfassen ab drei Treffern.

**Nicht testbar im Simulator:** der Hintergrundlauf zu echter Zeit. Er lässt sich im Debugger mit `_simulateLaunchForTaskWithIdentifier` anstossen. Die Mitteilung selbst erscheint auch im Simulator.
