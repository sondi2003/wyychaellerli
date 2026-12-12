#!/bin/bash
# Schickt alle Skripte (*.py) aus diesem Ordner auf den Server, sonst nichts.
#
# Aufruf auf dem Mac, aus dem Repo:   Tools/wein_import/auf_server.sh
#
# - Nur *.py: Daten- und Merkdateien (volg_bekannt.json, preise_stand.json,
#   weinmeister_strichcodes.json, Entscheide, Export) gehören dem Server und werden nie
#   überschrieben. Auch .venv, Schlüssel (*.pem) und Protokolle bleiben, wo sie sind.
# - Löscht auf dem Server nichts.
# - Zeigt zuerst, welche Skripte sich ändern, und fragt nach. Danach prüft es auf dem
#   Server, dass alle Skripte übersetzen.
#
# Anderer Server oder Ordner:  WEIN_SERVER=root@anderer-host WEIN_ORDNER=/pfad auf_server.sh
set -euo pipefail

SERVER="${WEIN_SERVER:-root@sn01docker}"
ORDNER="${WEIN_ORDNER:-/root/wein_import}"
HIER="$(cd "$(dirname "$0")" && pwd)"

# Nur Dateien auf oberster Ebene, die auf .py enden; alles andere (auch Unterordner) bleibt weg.
FILTER=(--include='*.py' --exclude='*')

echo "Vergleiche mit $SERVER:$ORDNER ..."
AENDERUNGEN=$(rsync -rtcn --out-format='%n' "${FILTER[@]}" "$HIER/" "$SERVER:$ORDNER/" | grep '\.py$' || true)

if [ -z "$AENDERUNGEN" ]; then
    echo "Alles schon aktuell, nichts zu tun."
    exit 0
fi

echo
echo "Diese Skripte werden auf den Server kopiert:"
echo "$AENDERUNGEN" | sed 's/^/  /'
echo
read -r -p "Kopieren? [j/N] " ANTWORT
if [ "$ANTWORT" != "j" ] && [ "$ANTWORT" != "J" ]; then
    echo "Abgebrochen, nichts kopiert."
    exit 1
fi

rsync -rtc "${FILTER[@]}" "$HIER/" "$SERVER:$ORDNER/"
echo "Kopiert."

echo "Prüfe auf dem Server ..."
ssh "$SERVER" "cd '$ORDNER' && .venv/bin/python -m py_compile *.py && echo 'Alle Skripte übersetzen fehlerfrei.'"
