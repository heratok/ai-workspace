#!/usr/bin/env bash
# Procesos propios del usuario que viven con el contenedor: cada ejecutable de
# ~/.config/ai-workspace/autostart.d recibe "start" al arrancar y "stop" al apagar.
#
#   autostart.sh start|stop
#
# entrypoint.sh lo ejecuta SIEMPRE como el usuario "ai" (nunca como root): los scripts y los enlaces
# simbólicos de autostart.d son asunto del usuario. Un script roto no puede colgar el arranque ni el
# apagado: cada llamada tiene su límite de tiempo (y KILL después) y su salida va a un archivo, no a una
# tubería que un proceso hijo en segundo plano pueda dejar abierta. Orden: por nombre al arrancar, inverso
# al apagar (usa prefijos 10-, 20-...).
# Se pueden sobrescribir (pruebas): AIWS_AUTOSTART_DIR, AIWS_AUTOSTART_LOG, AIWS_AUTOSTART_TIMEOUT (segundos).
set -uo pipefail

action="${1:-}"
[[ "$action" == start || "$action" == stop ]] || { echo "uso: autostart.sh start|stop" >&2; exit 2; }

DIR="${AIWS_AUTOSTART_DIR:-$HOME/.config/ai-workspace/autostart.d}"
LOG="${AIWS_AUTOSTART_LOG:-$HOME/.config/ai-workspace/autostart.log}"
LIMIT="${AIWS_AUTOSTART_TIMEOUT:-20}"
MAX_LOG_BYTES=1048576

[[ -d "$DIR" ]] || exit 0
# Mismo entorno que una sesión SSH (PATH con ~/.local/bin, ~/.npm-global, mise...)
# shellcheck source=/dev/null
[[ -r /etc/ai-workspace/env.sh ]] && . /etc/ai-workspace/env.sh

mkdir -p "$(dirname "$LOG")"
if [[ -f "$LOG" ]] && (( $(stat -c %s "$LOG" 2>/dev/null || echo 0) > MAX_LOG_BYTES )); then
  mv -f "$LOG" "$LOG.1"
fi

scripts=()
for f in "$DIR"/*; do
  [[ -f "$f" && -x "$f" ]] || continue       # omite carpetas, no ejecutables y enlaces rotos
  scripts+=("$f")
done
(( ${#scripts[@]} )) || exit 0
if [[ "$action" == stop ]]; then
  reversed=()
  for ((i = ${#scripts[@]} - 1; i >= 0; i--)); do reversed+=("${scripts[i]}"); done
  scripts=("${reversed[@]}")
fi

failed=0
cd "$HOME" || exit 1
for f in "${scripts[@]}"; do
  name="$(basename "$f")"
  echo "[$(date -Is)] $name $action" >>"$LOG"
  # En un subshell: el aviso "Killed" de bash cuando timeout mata al script no ensucia el log del contenedor
  ( timeout -k 5 "$LIMIT" "$f" "$action" </dev/null >>"$LOG" 2>&1 ) 2>/dev/null
  rc=$?
  if (( rc == 0 )); then
    echo "[autostart] $name $action: ok"
  else
    if (( rc == 124 || rc == 137 )); then why="superó ${LIMIT} s"; else why="código $rc"; fi
    echo "[$(date -Is)] $name $action FALLÓ ($why)" >>"$LOG"
    echo "[autostart] AVISO: $name $action falló ($why); detalle en $LOG"
    failed=1
  fi
done
exit "$failed"
