# Katalog-Felder: Soll-Liste der App

Stand 10.12.2026. Verbindliche Liste, welche Felder der öffentlichen Datenbank die App liest und wofür. Sie ist der Massstab für die Händler-Skripte (`Tools/wein_import`) und die n8n-Workflows (`Docs/n8n-*.json`): Was hier als **Pflicht** steht, muss der Import liefern; was die App nicht liest, braucht er nicht zu schreiben, ausser für den Import selbst.

Quelle im Code: `CatalogStore.wineKeys`, `CatalogStore.priceKeys`, `CatalogStore.catalogWine(_:)`, `CatalogStore.catalogPrice(_:)`, dazu die Bilder über `CatalogStore.images`. Wer dort ein Feld hinzufügt oder entfernt, pflegt diese Liste mit.

Stufen:
- **Pflicht**: Ohne das Feld fehlt eine Funktion oder ein Wein ist nicht auffindbar.
- **Wichtig**: Die Funktion läuft, zeigt aber weniger oder rechnet ungenauer.
- **Intern**: Die App zeigt es nicht, braucht es aber für Abgleich, Schutz oder Verwaltung.
- **Ungenutzt**: Der Import schreibt es, die App liest es nicht.

## 1. `CatalogWine` (ein Eintrag je Wein und Jahrgang)

| Feld | Typ | Stufe | Leer heisst | Wofür die App es braucht |
|---|---|---|---|---|
| Datensatzname | – | Pflicht | – | Schlüssel `wine_<md5>` aus Produzent, Name, Jahrgang (`CatalogKey.make`), seltener `ean_…`. Daran hängen Preise (`CatalogPrice.wineKey`), das Verzeichnis (`CatalogDirectory.byKey`) und der Abgleich im Keller (`Wine.catalogSeen`). |
| `name` | String | Pflicht | – | Anzeige überall, Suche, Doppelerkennung, Schlüssel, Gruppenschlüssel der Preise. |
| `producer` | String | Pflicht | unbekannt | Wie `name`. Fehlt er, zählt der Eintrag als lückenhaft, die Doppelerkennung wird unsicherer und die Preise hängen an einer schwächeren Gruppe. |
| `vintage` | Int64 | Pflicht | 0 = ohne Jahrgang | Teil des Schlüssels; Jahrgangsfilter, Strichcode-Abgleich (Jahrgang entscheidet), „andere Jahrgänge“ in der Karte „Preise“. 0 zählt als lückenhaft. |
| `typeRaw` | String | Pflicht | unbekannt | Weinart: Filter, Symbol, Farbe, Statistik, Vorbelegung im Formular. Nur die Rohwerte aus `WineType`: `red`, `white`, `sparkling`, `rose`, `mulled`. Ein anderer Wert gilt als unbekannt. |
| `country` | String | Pflicht | unbekannt | Flagge, Länderfilter (Keller über ISO-Code, Katalogverwaltung über den Text), Herkunftskarte, Statistik. Deutsch schreiben („Frankreich“), sonst steht das Land in der Katalogverwaltung doppelt. |
| `region` | String | Wichtig | unbekannt | Anzeige, Herkunftskarte (Stecknadel; ohne Region nur das Land), Suche, Vorbelegung. |
| `grape` | String | Wichtig | unbekannt | Anzeige, Suche, Vorbelegung, Berater (über den Kellerwein). Fehlt sie, zählt der Eintrag als lückenhaft. |
| `alcoholPercent` | Double | Wichtig | 0 = unbekannt | Anzeige, Alkoholfilter im Keller (über den Kellerwein), Vorbelegung. |
| `foodPairings` | Liste String | Wichtig | nicht bekannt | Filter „Passt zu“ für Kellerweine ohne eigene Angabe, Vorbelegung. Deutsche kurze Begriffe, die `PairingCategory.keywords` treffen (Test `importTermsMatch`). |
| `gtins` | Liste String | Wichtig | kein Strichcode | Strichcode-Scan und Abgleich beim Etikett-Scan. Suchmerkmal, nie Schlüssel. Nur echte EAN-8/13 des Händlers. |
| `searchTokens` | Liste String | Pflicht | nicht auffindbar | Die Suche in CloudKit (`searchTokens CONTAINS`). Muss nach derselben Regel entstehen wie `CatalogKey.tokens` (klein, ohne Akzente, ab 3 Zeichen, ohne Füllwörter, keine reinen Zahlen). Die App liest das Feld nicht zurück, ein Eintrag ohne findet sie aber über die Suche nicht. |
| `image` | Asset | Wichtig | Platzhalter | Etikett vorne: Liste, Detailseite, Übernahme in den Keller. |
| `backImage` | Asset | Wichtig | keine Rückseite | Rückseite auf der Katalog-Detailseite. |
| `source` | String | Intern | wie „Import“ | Herkunftsfilter in „Katalog verwalten“ (`CatalogOrigin`): `nutzer`, `admin`, Händlerkürzel mit Komma (`migros,denner`), `haendler`. Nie angezeigt. |
| `sourceID` | String | Intern | – | Artikelnummer beim Händler. Die App reicht es nur durch; die Skripte erkennen daran bekannte Weine. |
| `adminEdited` | Int64 | Intern | 0 | 1 = von Hand bearbeitet. Der Import fasst solche Einträge nicht an. Die App setzt es beim Sichern im Admin-Bereich. |

## 2. `CatalogPrice` (ein Datensatz je Wein und Händler)

Feldbeschreibung und Schreibweg stehen in [Preisalarm.md](Preisalarm.md), 2.4 und 2.5. Hier nur, was die App davon braucht.

| Feld | Stufe | Wofür die App es braucht |
|---|---|---|
| Datensatzname `<wineKey>__<Händler>` | Intern | Ein Datensatz je Wein und Händler, wird überschrieben. |
| `wineKey` | Pflicht | Genauer Jahrgang in der Karte „Preise“; muss ein echter Datensatzname aus `CatalogWine` sein. |
| `wineGroup` | Pflicht | Abfrage der Karte und des Preisalarms (`wineGroup ==` / `IN`), Jahrgang egal. Regel `CatalogKey.group` = `preise.group_key`. |
| `retailer` | Pflicht | Händlername (`Retailer.displayName`), Händlerfilter, „Meine Händler“. Nur die Kürzel aus `Retailer.all`. |
| `price` | Pflicht | Flaschenpreis in Franken; Anzeige, „ab“-Preis, alle Regeln. |
| `fetchedAt` | Pflicht | Stand unten in der Karte; Preise älter als acht Tage melden nie (`PriceAlarmRules`). Ohne das Feld meldet ein Preis gar nichts. |
| `available` | Pflicht | 0 = nicht mehr im Sortiment (grau, „wieder erhältlich“). Fehlt das Feld, gilt der Preis als erhältlich. |
| `isPromo` | Wichtig | Aktion: Akzentfarbe, Mitteilung, Seite „Angebote“. |
| `regularPrice` | Wichtig | Durchgestrichener Preis und Ersparnis, nur bei Aktion. |
| `promoLabel` | Wichtig | Text „Aktion −25 %“ oder eigene Bezeichnung des Händlers. |
| `promoUntil` | Wichtig | „bis Mo., 14.12.“; nach dem Datum gilt der Preis als gewöhnlich, die Aktion meldet nicht mehr. |
| `sizeMl` | Wichtig | Preis je 75 cl, „1 l · 11.93 je 75 cl“; 0 gilt als 75 cl. |
| `memberPrice` | Wichtig | Graue Zeile „Mit Kundenkarte …“, nie Anlass einer Meldung. |
| `productURL` | Wichtig | Tipp auf die Zeile öffnet den Onlineshop; ohne gültige `http`-Adresse kein Sprung. |
| `promoFrom` | Ungenutzt | Gelesen, aber nirgends angezeigt oder verwendet. |
| `historyPrices`, `historyDates` | Ungenutzt | Werden geschrieben, aber nicht in `priceKeys` abgefragt. Den üblichen Preis rechnet jedes iPhone aus eigenen Beobachtungen (Weg A, Preisalarm.md 4.1). |

## 3. Offene Fragen aus der Soll-Liste

1. **Verlauf vom Server nutzen?** Ein neuer Tester hat kein Gedächtnis auf dem Gerät. „Deutlich günstiger als sonst“ greift bei ihm erst nach einigen Wochenläufen, obwohl der Server den Verlauf längst hat. Liest die App `historyPrices`/`historyDates`, wirkt die Regel ab dem ersten Tag.
2. **`promoFrom`**: anzeigen („ab Do.“) oder nicht mehr schreiben?
3. **Glühwein**: Die App kennt `mulled`, das Denner-Skript überspringt Glühwein. Bewusst so?
4. **Ländernamen**: Liefern alle Skripte deutsche Namen? Gemischte Schreibweisen trennen ein Land in der Katalogverwaltung.
5. **Suchwörter**: Rechnen Workflow und App `searchTokens` gleich? Abweichungen machen Weine über die Suche unauffindbar.

## 4. Ist-Stand (Export Production 10.12.2026, Preise vom 9.12.)

Grundlage: `cloudkit_weine.json` (9492 Einträge) und `cloudkit_prices_geschrieben.json` (1426 Preise), lokal in `Tools/wein_import/` (nicht im Repo). Der Export enthält weder `searchTokens` noch Bilder; die lassen sich daraus nicht messen. `barcode` im Export = zusammengefügte `gtins`.

### 4.1 Füllgrad `CatalogWine` je Herkunft

| Feld | Quelle (7431) | Denner (877) | Händler-Import (709) | Migros (323) | Aldi (76) | Lidl (33) |
|---|---|---|---|---|---|---|
| `producer` | 100 % | **15 %** | **0 %** | 96 % | 58 % | 76 % |
| `vintage` | 99 % | 70 % | 52 % | 59 % | **0 %** | **3 %** |
| `typeRaw` | 98 % | 100 % | 100 % | 87 % | 100 % | 100 % |
| `grape` | 70 % | 77 % | 94 % | **0 %** | 74 % | 9 % |
| `region` | 100 % | 96 % | 96 % | 94 % | 50 % | 61 % |
| `country` | 100 % | 100 % | 100 % | 99 % | 72 % | 82 % |
| `alcoholPercent` | **0 %** | 5 % | 37 % | 0 % | 89 % | 0 % |
| `foodPairings` | 12 % | 78 % | 95 % | 0 % | 74 % | 0 % |
| `gtins` | 0 % | 18 % | 26 % | 100 % | 8 % | 15 % |

Dazu 30 Einträge aus Nutzervorschlägen, 10 aus der Verwaltung, 40 mit `adminEdited = 1`.

Auffällig:
- **Weinart leer** bei 165 Einträgen (App zeigt „unbekannt“): 123 aus der Quelle, 42 aus Migros. `mulled` nur 2-mal.
- **Länder uneinheitlich**: „United States“ 96, „USA“ 41 neben „Vereinigte Staaten“ 473; „Argentina“ 96 neben „Argentinien“; „Europa“ 35; „Verschiedene Länder“ zweimal geschrieben (einmal mit geschütztem Leerzeichen); 29 leer. Englische Namen stammen aus der Quelle, „USA“ und „Europa“ aus Denner, Migros, Aldi und dem Händler-Import. Der Prod-Knoten im n8n vereinheitlicht keine Länder; nur der Dev-Knoten tut es.
- **Datensatzname ≠ `CatalogKey.make`** bei allen Einträgen aus den Händlerskripten (Denner 877, Migros 323, Aldi 76, Lidl 33) und 104 aus der Quelle. Die Preise hängen trotzdem richtig, weil `wineKey` den Datensatznamen übernimmt. Wer aber einen Kellerwein über seinen Schlüssel sucht, findet diese Einträge nicht.

### 4.2 `CatalogPrice` je Händler

| Händler | Preise | im Katalog | Aktion | `regularPrice` bei Aktion | `promoUntil` | Verlauf > 1 Tag |
|---|---|---|---|---|---|---|
| Denner | 721 | 721 | 30 | 30 | **0** | 0 |
| Migros | 478 | 478 | 84 | 84 | **0** | 0 |
| LANDI | 117 | **0** | 30 | **0** | 0 | 0 |
| Aldi | 76 | 76 | 0 | – | – | 0 |
| Lidl | 34 | 34 | 21 | 21 | 21 | 0 |

- **LANDI-Preise ohne Wein**: Die 117 LANDI-Weine stehen in `cloudkit_new_wines_ready.json` vom 8.12., sind aber noch nicht im Katalog. Ihre Preise zeigen auf Datensätze, die es nicht gibt, und erscheinen deshalb nirgends. Ursache: Der Lauf vom 8.12. wurde von Hand gestartet und die Preise am 9.12. geschrieben; der Import neuer Weine läuft aber nur im Wochenlauf um 04:00. Im normalen Ablauf (Weine 04:00, Preise 05:30) tritt das nicht auf.
- **Aktionen ohne Enddatum** bei Denner und Migros: Die App kann „bis …“ nicht zeigen und hält die Aktion bis zum nächsten Lauf für gültig.
- **LANDI-Aktionen ohne Normalpreis**: kein durchgestrichener Preis, keine Ersparnis.
- `memberPrice` kommt fast nie (1-mal Lidl); `productURL`, `sizeMl`, `available`, `fetchedAt` sind überall gesetzt.
- Der Verlauf hat erst einen Tag; die Werte zu Frage 1 lassen sich erst nach weiteren Läufen beurteilen.
- 156 Denner- und 352 Einträge des Händler-Imports haben diese Woche keinen Preis (nicht mehr im Sortiment oder nicht zugeordnet).

### 4.3 Zeitpunkt der Aktionen

Die meisten Händler schalten neue Aktionen **am Donnerstag** auf. Die Lidl-Daten bestätigen das: alle 21 Aktionen laufen Donnerstag bis Mittwoch. **Entscheid 10.12.2026 (Richard): Alles läuft nur noch am Donnerstag**, in derselben Reihenfolge wie bisher am Sonntag: Abruf 03:00 (Server-Cron), Import neuer Weine 04:00, Preise 05:30; der Katalog-Export läuft weiter täglich um 03:30. Damit stimmen Preisalarm und „Angebote“ am Tag, an dem die Aktionen starten.

### 4.4 Laufender n8n-Workflow (Fassung vom 10.12., nicht im Repo)

Richard hat den laufenden Workflow in einer anderen Sitzung gezeigt und entschieden, ihn **nicht** im Repo abzulegen. Geprüft gegen die Soll-Liste:

- **Auslöser** (seit 12.12.2026, „Eine Kette ab 03:30“, Version `cf811f3c`): nur noch „Taeglich 03:30“; donnerstags laufen Import und Preise in derselben Kette danach. Vorher (10.12., „Version 87987eab“): Import „Jeden Donnerstag 04:00“, Preise „Donnerstag 05:30“.
- **Suchwörter**: Der Prod-Knoten bildet `searchTokens` aus Produzent und Name mit denselben Regeln wie `CatalogKey.tokens` (Frage 5 für neue Einträge erledigt). Nur der einmalige Import vom 6.12. hatte den Produzenten weggelassen.
- **Weinart**: `normalizeTypeRaw` leert alles ausser den fünf App-Werten, also auch `dessert`.
- **Länder**: Bis 10.12. keine Vereinheitlichung im Prod-Knoten (siehe 4.1). Seit 10.12. steht im Prod-Knoten die Funktion `normalizeCountry` (Workflow „Wein_Katalog_export“, veröffentlicht als „Version 282b4171“; erster Lauf Donnerstag 17.12., 04:00): Namen in jeder gängigen Weinsprache und Formen wie „Italien/Venetien“ oder „Schweiz 2022“ werden zum deutschen Namen, wie ihn die App zeigt. Die USA heissen **„USA“** (so zeigt es `CountryFlag.displayName`, so schreiben es die Händlerskripte). „Europa“ und „Verschiedene Länder“ bleiben, nur die Schreibweise wird einheitlich; Unbekanntes bleibt unverändert. Wirkt auf neue Einträge und auf bestehende ohne `adminEdited`, die der Lauf ohnehin anfasst. Die übrigen bestehenden Einträge wurden am 10.12.2026 einmalig mit `Tools/wein_import/laender_bereinigen.js` bereinigt (gleiche Regel, nur `country`, ohne `adminEdited`): 671 Einträge in Production, 0 Fehler (473 × „Vereinigte Staaten“ und 96 × „United States“ → „USA“, 96 × „Argentina“ → „Argentinien“, 6 × „Verschiedene Länder“ mit geschütztem Leerzeichen). Ein zweiter Trockenlauf fand nichts mehr. Das Protokoll mit den alten Werten liegt lokal in `Tools/wein_import/laender_bereinigt_2026-12-10T17-59-55-874Z.json` (nicht im Repo).
- **Bestehende Einträge** ergänzt er nur bei `grape`, `alcoholPercent`, `foodPairings`, `gtins` und Bild, und nur ohne `adminEdited`. Produzent, Jahrgang, Region und Land werden nie nachgetragen.
- **Datensatzname** übernimmt er aus `merge_catalog.py`; die Abweichung von `CatalogKey.make` entsteht dort.
- **Preise**: `forceReplace` je Wein und Händler, `promoFrom`/`promoUntil` nur, wenn die Datei sie liefert; der Verlauf wird mitgeschrieben. Keine Wiederholung bei Drosselung, und Fehler lösen keine Telegram-Meldung aus (Befund der n8n-Sitzung).

## 5. Testlauf der ganzen Kette (10.12.2026, Donnerstag, von Hand)

Reihenfolge: Länderbereinigung (4.4), Katalog-Export, `run_all.py`, Import neuer Weine, Preise, Abschluss-Export. Alle Schritte ohne Fehler, Telegram-Meldung angekommen.

| Schritt | Ergebnis |
|---|---|
| Export vorher | 9492 Einträge, 688 mit Strichcode |
| `run_all.py` | `status.json` ok, keine Warnungen; 123 neue Weine (LANDI 116, Migros 7), 0 Code-Ergänzungen, 1436 Preise |
| Import (Prod) | 123 angelegt, alle mit Bild, 0 Fehler, 44 s |
| Preise | 1436 geschrieben, 0 ungültig, 0 Fehler; 7 erstmals „nicht mehr erhältlich“ (Migros 2, Lidl 4, LANDI 1) |
| Export nachher | 9615 Einträge |

Befunde:
- **Länder einheitlich**: nur noch deutsche Namen, „USA“ 613, „Argentinien“ 713; übrig sind „Europa“ 35, „Verschiedene Länder“ 13 und 29 leere.
- **Aktionen am Donnerstag**: Migros 102 (8.12.: 84), Lidl 18 (alle Donnerstag bis Mittwoch 16.12.), LANDI 29, Denner 20, Aldi 0. Bei allen ausser Lidl weiterhin kein `promoUntil`; bei LANDI weiterhin kein Normalpreis.
- **Preise ohne Wein**: nur noch 1 (LANDI, ein alkoholfreier Schaumwein aus den offenen Fällen). Die Meldung „ohne Katalogeintrag 58“ in `run_all.py` zählt vor dem Import; danach hängen die Preise der neuen Weine richtig.
- **LANDI-Qualität**: 116 neue Einträge ohne Produzent und ohne Jahrgang (die Quelle liefert beides nicht), Region nur bei 68; Weinart, Land, Rebsorte, Speisen fast vollständig. 58 LANDI-Weine warten in `landi_duplikate_vorschau.html` auf einen Entscheid.
- **Verlauf**: `preise_stand.json` schreibt nur Preisänderungen; zwischen 8.12. und 10.12. haben sich 64 Preise geändert.

- **Volg** (neu seit 10.12.): `fetch_volg.py` lief am 10.12. auf dem Server einzeln, 9 Aktionsweine, alle neu, Aktion 30.11. bis 2.1.27. Merge, Import und Preise erst mit dem Wochenlauf am **Donnerstag 17.12.** Danach prüfen: 9 Volg-Weine im Katalog, 9 Volg-Preise mit `promoUntil` 2027-01-02, „ohne Katalogeintrag“ 0. Am ersten Lauf im Januar prüfen: die Dezember-Weine stehen mit Normalpreis da, nicht als „nicht mehr erhältlich“.
- **Rutishauser-DiVino** (neu seit 10.12.): `fetch_divino.py` lokal getestet: 523 Weine, alle neu für den Katalog (nur wenige echte Doppelte zu bestehenden Einträgen, z. B. Miraval Studio Rosé 2025, Maître de Chais Fendant 2024, Château Montrose 2022), 490 Preise nach Zusammenlegen der Flaschengrössen, 24 Aktionen. Füllgrad: Produzent, Rebsorte, Alkohol, Bild fast immer; Jahrgang 78 %, Region 71 %; Strichcode und Speisen nie.
- **DiVino auf dem Server** (10.12.): `fetch_divino.py` einzeln gelaufen, gleiches Ergebnis wie lokal (523 Weine, alle neu, 521 Preise, 26 Aktionen). Kommt mit dem Wochenlauf am **Donnerstag 17.12.** in den Katalog. Danach prüfen: rund 520 neue DiVino-Weine, rund 490 DiVino-Preise, „ohne Katalogeintrag“ 0; Stichprobe in der App, dass Preis und Name „DiVino“ erscheinen (Name erst mit dem nächsten TestFlight-Build).
- **Zweiter Lauf von Hand am Abend (10.12.)**, mit Volg und DiVino: `run_all.py` ok ohne Warnungen; 532 neue Weine (DiVino 523, Volg 9), keine Doppelten der übrigen Händler, 0 Code-Ergänzungen; Preise 1928 geschrieben, 0 ungültig, 0 Fehler (Migros 484, Denner 723, Aldi 76, Lidl 30, LANDI 116, Volg 9, DiVino 490); Export danach 10'147 Einträge, 704 mit Strichcode. Damit sind die Prüfpunkte für den 17.12. zu Volg und DiVino schon erfüllt; am 17.12. nur noch prüfen, dass der automatische Lauf dieselben Händler ohne Warnung durchzieht und keine neuen DiVino-Weine doppelt anlegt.
- **Weinmeister** (neu seit 12.12., Kürzel `weinmeister`): `fetch_weinmeister.py` liest das ganze Sortiment über die Shopify-Schnittstelle (`/collections/alle-weine/products.json`, 1'671 Produkte). Lokal getestet am 12.12.: 1'403 Weine (74 ausgelassen: Süsswein, Spirituosen, Alkoholfreies), 1'397 neu für den Katalog, 1'401 Preise nach Zusammenlegen der Flaschengrössen (75, 150, 37.5 cl). Produzent, Jahrgang, Rebsorten, Land, Region und Alkohol aus den Tags des Shops. Strichcodes einzeln über `/products/<handle>.js`, gebremst (1 s Pause, bei 429 bis 2 Min. warten), höchstens 2'500 je Lauf; gemerkt in `weinmeister_strichcodes.json` (**nie löschen**, sonst dauert der nächste Lauf wieder rund eine halbe Stunde). Hauseigene Codes (13 Stellen, beginnen mit 2) bleiben draussen. Ein Streichpreis geht als `regularPrice` mit, nicht als Aktion. Die 52 Weine mit gleichem Namen und Jahrgang wie ein Katalogeintrag sind andere Produzenten (z. B. „Riesling 2024“) und gelten zu Recht als neu.
- **Schuler** (neu seit 12.12., Kürzel `schuler`): `fetch_schuler.py` liest die Produktseiten aus der Sitemap (595 Seiten, rund 6 Minuten) und deren strukturierte Daten; Jahrgang, Herkunft und Speisen aus dem Seitentext. Lokal getestet am 12.12.: 340 Weine, alle Seiten geladen, 237 ausgelassen (Zubehör, Pakete, Dessertwein, Spirituosen). Kein Produzent und keine Strichcodes, deshalb wie LANDI über **`dedupe_schuler.py`** mit Vorschau `schuler_duplikate_vorschau.html` und Entscheiden in `schuler_entscheide.json`: 320 neu, 38 unsicher (z. B. Château Mouton Rothschild gegen den gleichen Eintrag im Katalog). Preis je Flasche: Ein «AggregateOffer» mit `lowPrice` gilt erst für ganze Kartons (Mengenrabatt), gezählt wird `highPrice` = Preis für eine Flasche; Aktionen im eigentlichen Sinn gibt es bei Schuler kaum. «Kanton Wallis» wird zu «Wallis» wie im Katalog. Füllgrad: Alkohol, Speisen, Bild, Preis 100 %, Rebsorte 98 %, Region 94 %, Jahrgang 85 %.
- **Duplikat-Abgleich ohne Produzent** (12.12.): Die Regeln aus `dedupe_landi.py` stehen jetzt in `dedupe.py`; `dedupe_landi.py` und `dedupe_schuler.py` rufen sie nur auf. Für LANDI am 12.12. nachgerechnet: Ergebnis, Status und Vorschau Byte für Byte gleich wie vorher. Neu für beide: Kennen beide Seiten den Jahrgang und weicht er ab, ist es kein Kandidat (bei LANDI ohne Wirkung, LANDI nennt keinen). Schuler vergleicht mit dem Katalog und den neuen Weinen aller übrigen Händler, LANDI wie bisher mit Migros, Denner, ALDI und Lidl.
- **Auf den Server** (Stand 12.12., kopiert und mit Prüfsummen bestätigt; künftig mit `Tools/wein_import/auf_server.sh`): `run_all.py`, `merge_catalog.py`, `fetch_weinmeister.py`, `fetch_schuler.py`, `dedupe.py`, `dedupe_landi.py`, `dedupe_schuler.py`. Erster Lauf mit beiden: Donnerstag 17.12.; Weinmeister braucht dann für die Strichcodes rund eine halbe Stunde mehr. Danach prüfen: rund 1'400 neue Weinmeister-Weine, rund 1'400 Weinmeister-Preise, „ohne Katalogeintrag“ 0; Schuler rund 320 neue Weine, „ohne Katalogeintrag“ gleich der Zahl der offenen Fälle; die Schuler-Vorschau entscheiden. In der App erscheinen die Namen „Weinmeister“ und „Schuler“ mit dem nächsten TestFlight-Build.
