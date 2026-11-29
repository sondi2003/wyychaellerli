#!/bin/bash
# Holt 1 Land gemaess Warteschlange (Queue) und die Flaschenbilder.
#
# Aenderungen gegenueber der ersten Fassung:
#  - Zeitlimits fuer alle curl-Aufrufe (ein haengender Lauf hielt sonst den Lock fuer immer)
#  - Gesamtabschluss: Ist ein Land bis zum Ende geholt, steht es in durchlauf.txt und wird
#    uebersprungen. Sind alle Laender durch, fragt das Skript nichts mehr an (Status
#    "abgeschlossen") und beginnt erst nach NEW_CYCLE_DAYS Tagen von vorn.
#  - Notbremse MAX_PAGE, falls die Quelle am Ende keine leere Seite liefert
#  - Ein Fehler mitten im Lauf zaehlt jetzt fuer die Pause (vorher nur ein Lauf ganz ohne Seite)
#  - Neue Laender in COUNTRIES kommen von selbst in die Warteschlange
#  - 29.11.2026: 10 statt 4 Seiten je Lauf. Dafuer pausiert eine Sperrantwort (403/429) sofort
#    fuer PAUSE_HOURS, nicht erst nach MAX_FAILS Fehlern: Wer gebremst wird, fragt nicht am
#    naechsten Tag wieder an. Andere Fehler (Netz, Zeitlimit, kaputtes JSON) zaehlen wie bisher.
#
# Wichtig: Jeder Lauf loescht zuerst die Seitendateien des vorherigen. Zwischen zwei Laeufen
# muss deshalb der Import in n8n gelaufen sein, sonst gehen die Seiten verloren (die Merkliste
# steht trotzdem weiter). Also nicht mehrmals taeglich starten, ohne den Import mitzuziehen.

DIR="${DIR:-/opt/vivino-daten}"
LOCKFILE="${LOCKFILE:-/var/lock/vivino-holen.lock}"
PAGES_PER_RUN=10
MAX_PAGE=300            # Notbremse: nach dieser Seite gilt ein Land als durch
MAX_FAILS=3
PAUSE_HOURS=72
NEW_CYCLE_DAYS=30       # so lange ruht alles, wenn alle Laender durch sind
CURL_CONNECT=15         # Sekunden bis die Verbindung steht
CURL_PAGE=60            # Sekunden je Seite
CURL_IMAGE=30           # Sekunden je Bild
COUNTRIES="ch de fr it es pt at us ar cl au za nz gr rs"
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
STATE="$DIR/rotation.txt"
DONE="$DIR/fertig.txt"
FAILS="$DIR/fehler-in-folge.txt"
PAUSE="$DIR/pause-bis.txt"
QUEUE="$DIR/queue.txt"
CYCLE="$DIR/durchlauf.txt"
STATUS="$DIR/status.json"

# Nur ein Lauf gleichzeitig
exec 9>"$LOCKFILE"
flock -n 9 || { echo "Laeuft bereits"; exit 0; }

mkdir -p "$DIR/bilder"
touch "$STATE" "$DONE" "$FAILS" "$PAUSE" "$QUEUE"
# durchlauf.txt nur anlegen, nie anfassen: ihr Aenderungsdatum zeigt, wann der letzte Durchgang endete
[ -e "$CYCLE" ] || : > "$CYCLE"

FAILCOUNT=$(cat "$FAILS"); FAILCOUNT=${FAILCOUNT:-0}

write_status() {   # Status, Land, Seiten, Meldung
  jq -n --arg zeit "$(date -Iseconds)" --arg status "$1" --arg land "$2" --argjson seiten "$3" \
    --arg meldung "$4" --argjson fails "$FAILCOUNT" \
    '{zeit:$zeit, status:$status, land:$land, seiten:$seiten, fehlerInFolge:$fails, meldung:$meldung}' > "$STATUS.tmp" \
    && mv "$STATUS.tmp" "$STATUS"
  chown 1000:1000 "$STATUS"; chmod 644 "$STATUS"
}

# Pause nach mehreren Fehlern in Folge
PAUSE_UNTIL=$(cat "$PAUSE"); PAUSE_UNTIL=${PAUSE_UNTIL:-0}
if [ "$PAUSE_UNTIL" -gt 0 ]; then
  if [ "$(date +%s)" -lt "$PAUSE_UNTIL" ]; then
    rm -f "$DIR"/vivino-page-*.json
    write_status pausiert "-" 0 "Pause bis $(date -d @$PAUSE_UNTIL '+%d.%m.%Y %H:%M') nach einer Sperrantwort oder $MAX_FAILS Fehlern in Folge"
    exit 0
  fi
  echo 0 > "$PAUSE"; echo 0 > "$FAILS"; FAILCOUNT=0
fi

# Alles durch? Dann nichts mehr anfragen; nach NEW_CYCLE_DAYS Tagen beginnt ein neuer Durchgang.
ALL_DONE=1
for c in $COUNTRIES; do
  grep -qx "$c" "$CYCLE" || { ALL_DONE=0; break; }
done
if [ "$ALL_DONE" -eq 1 ]; then
  if [ -n "$(find "$CYCLE" -mtime +"$NEW_CYCLE_DAYS" 2>/dev/null)" ]; then
    : > "$CYCLE"
    echo "Neuer Durchgang nach $NEW_CYCLE_DAYS Tagen"
  else
    rm -f "$DIR"/vivino-page-*.json
    write_status abgeschlossen "-" 0 "Alle Laender durchlaufen; neuer Durchgang fruehestens $NEW_CYCLE_DAYS Tage nach dem letzten Land"
    echo "Abgeschlossen: alle Laender durchlaufen"
    exit 0
  fi
fi

# 1. Warteschlange: fehlende Laender ergaenzen, dann das naechste offene Land nehmen und hinten anstellen
for c in $COUNTRIES; do
  grep -qx "$c" "$QUEUE" || echo "$c" >> "$QUEUE"
done

CC=""
for _ in $(seq 1 "$(wc -l < "$QUEUE")"); do
  CAND=$(head -n 1 "$QUEUE")
  sed -i '1d' "$QUEUE"
  [ -z "$CAND" ] && continue
  case " $COUNTRIES " in *" $CAND "*) ;; *) continue ;; esac   # Land nicht mehr in COUNTRIES: weglassen
  echo "$CAND" >> "$QUEUE"
  grep -qx "$CAND" "$CYCLE" && continue                          # in diesem Durchgang schon durch
  CC="$CAND"
  break
done

if [ -z "$CC" ]; then
  # Sollte nach der Pruefung oben nicht vorkommen; lieber melden als ins Leere laufen.
  write_status fehler "-" 0 "Kein offenes Land in der Warteschlange gefunden"
  exit 1
fi

START=$(awk -v c="$CC" '$1==c {print $2}' "$STATE")
START=${START:-1}
echo "Starte Land: $CC ab Seite $START"

# 2. Seiten holen
rm -f "$DIR"/vivino-page-*.json
fetched=0; ended=0; msg=""; blocked=0
for i in $(seq 0 $((PAGES_PER_RUN-1))); do
  p=$((START+i))

  if [ "$p" -gt "$MAX_PAGE" ]; then
    ended=1
    echo "Notbremse: $CC hat Seite $MAX_PAGE erreicht, gilt als durch"
    break
  fi

  URL="https://www.vivino.com/api/explore/explore?country_codes[]=$CC&wine_type_ids[]=1&wine_type_ids[]=2&wine_type_ids[]=3&wine_type_ids[]=4&wine_type_ids[]=7&currency_code=CHF&order_by=ratings_average&order=desc&page=$p"
  TMP="$DIR/vivino-page-$((i+1)).tmp"

  HTTP_CODE=$(curl -s -g --connect-timeout "$CURL_CONNECT" --max-time "$CURL_PAGE" \
    -o "$TMP" -w "%{http_code}" "$URL" -H "User-Agent: $UA" -H "Accept: application/json")
  CURL_EXIT=$?

  if [ $CURL_EXIT -ne 0 ]; then
    rm -f "$TMP"
    if [ $CURL_EXIT -eq 28 ]; then
      msg="Zeitueberschreitung (${CURL_PAGE}s) auf Seite $p"
    else
      msg="Netzwerkfehler curl $CURL_EXIT auf Seite $p"
    fi
    break
  fi

  if [ "$HTTP_CODE" -ne 200 ] 2>/dev/null; then
    rm -f "$TMP"
    case "$HTTP_CODE" in
      403) msg="HTTP 403 Forbidden auf Seite $p (Blockade)"; blocked=1 ;;
      429) msg="HTTP 429 Too Many Requests auf Seite $p (Rate Limit)"; blocked=1 ;;
      *)   msg="HTTP $HTTP_CODE auf Seite $p" ;;
    esac
    break
  fi

  if ! jq empty "$TMP" 2>/dev/null; then
    FIRST_LINE=$(head -n 1 "$TMP" | cut -c 1-80)
    rm -f "$TMP"
    msg="Ungueltiges JSON auf Seite $p (Anfang: '$FIRST_LINE')"
    break
  fi

  n=$(jq '.explore_vintage.matches | length' "$TMP" 2>/dev/null)
  if [ -z "$n" ]; then
    rm -f "$TMP"
    msg="matches-Feld fehlt auf Seite $p"
    break
  fi

  if [ "$n" -eq 0 ]; then
    rm -f "$TMP"
    ended=1
    echo "Ende von $CC erreicht bei Seite $p"
    break
  fi

  mv "$TMP" "$DIR/vivino-page-$((i+1)).json"
  fetched=$((fetched+1))
  sleep $(( 3 + RANDOM % 4 ))
done

# 2b. Duplikate entfernen (anhand fertig.txt)
for f in "$DIR"/vivino-page-*.json; do
  [ -f "$f" ] || continue
  jq --slurpfile done <(jq -R 'tonumber? // empty' "$DONE") '
    .explore_vintage.matches |= map(select(.vintage.id as $id | ($done | index($id)) == null))
  ' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done

# 3. Merkliste und Durchgang aktualisieren
if [ "$ended" -eq 1 ]; then NEXT=1; elif [ "$fetched" -gt 0 ]; then NEXT=$((START+fetched)); else NEXT=""; fi
if [ -n "$NEXT" ]; then
  grep -v "^$CC " "$STATE" > "$STATE.tmp"; echo "$CC $NEXT" >> "$STATE.tmp"; mv "$STATE.tmp" "$STATE"
fi
if [ "$ended" -eq 1 ]; then
  grep -qx "$CC" "$CYCLE" || echo "$CC" >> "$CYCLE"
fi

# 4. Fehlerzaehler: jeder Lauf mit Fehlermeldung zaehlt, auch wenn vorher Seiten gelangen
if [ -n "$msg" ]; then
  FAILCOUNT=$((FAILCOUNT+1)); echo "$FAILCOUNT" > "$FAILS"
  if [ "$blocked" -eq 1 ]; then
    # Sperrantwort: sofort pausieren, nicht erst nach MAX_FAILS Laeufen.
    echo $(( $(date +%s) + PAUSE_HOURS*3600 )) > "$PAUSE"
    msg="$msg (Sperrantwort: Pause fuer ${PAUSE_HOURS}h aktiviert)"
  elif [ "$FAILCOUNT" -ge "$MAX_FAILS" ]; then
    echo $(( $(date +%s) + PAUSE_HOURS*3600 )) > "$PAUSE"
    msg="$msg (Pause fuer ${PAUSE_HOURS}h aktiviert)"
  fi
fi
if [ "$fetched" -eq 0 ] && [ "$ended" -eq 0 ]; then
  write_status fehler "$CC" 0 "$msg"
  chown -R 1000:1000 "$DIR"
  exit 1
fi
if [ -z "$msg" ]; then echo 0 > "$FAILS"; FAILCOUNT=0; fi

# 5. Bilder holen
jq -r '.explore_vintage.matches[] | [.vintage.id, (.vintage.image.variations.bottle_medium // .vintage.image.variations.large // .vintage.image.variations.medium // .vintage.image.location // "")] | @tsv' "$DIR"/vivino-page-*.json 2>/dev/null | while IFS=$'\t' read -r id url; do
  [ -z "$url" ] && continue
  grep -qx "$id" "$DONE" && continue
  ls "$DIR/bilder/$id".* >/dev/null 2>&1 && continue
  ext="${url##*.}"
  f="$DIR/bilder/$id.$ext"
  curl -s -f --connect-timeout "$CURL_CONNECT" --max-time "$CURL_IMAGE" -o "$f.tmp" "https:$url" -H "User-Agent: $UA" && mv "$f.tmp" "$f" || rm -f "$f.tmp"
  sleep $(( 1 + RANDOM % 2 ))
done

# 6. Fehlende Bilder zaehlen und Status schreiben
MISSING=0
while read -r id; do
  grep -qx "$id" "$DONE" && continue
  ls "$DIR/bilder/$id".* >/dev/null 2>&1 || MISSING=$((MISSING+1))
done < <(jq -r '.explore_vintage.matches[].vintage.id' "$DIR"/vivino-page-*.json 2>/dev/null)

COUNTRY_TOTAL=$(echo $COUNTRIES | wc -w | tr -d ' ')
COUNTRY_DONE=0
for c in $COUNTRIES; do grep -qx "$c" "$CYCLE" && COUNTRY_DONE=$((COUNTRY_DONE+1)); done

info="$fetched Seiten geholt ($CC), $MISSING Bilder fehlen, Laender durch: $COUNTRY_DONE/$COUNTRY_TOTAL"
[ -n "$msg" ] && info="$info; $msg"
if [ "$ended" -eq 1 ]; then
  if [ "$COUNTRY_DONE" -ge "$COUNTRY_TOTAL" ]; then
    info="$info; Land durchlaufen, alle Laender durch"
  else
    info="$info; Land durchlaufen"
  fi
fi
write_status ok "$CC" "$fetched" "$info"

# 7. Rechte fuer n8n
chown -R 1000:1000 "$DIR"
chmod -R u+rwX,go+rX "$DIR"
echo "Fertig: $info"
