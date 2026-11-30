#!/usr/bin/env bash
# =============================================================================
# Pruebas de config/autostart.sh (procesos del usuario que arrancan con el contenedor).
#
#   bash tests/autostart.test.sh
#
# Sin Docker ni root: el script se ejecuta contra una carpeta autostart.d temporal.
# El arranque real (entrypoint.sh como root -> autostart.sh como ai) está en tests/entrypoint.test.sh.
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/config/autostart.sh"
TMP="$(mktemp -d)"
trap 'pkill -f "$TMP/" 2>/dev/null; rm -rf "$TMP"' EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

# sandbox: carpeta autostart.d y log propios por prueba; deja $D, $LOG y $CALLS listos
sandbox() {
  SB="$TMP/$1"; D="$SB/autostart.d"; LOG="$SB/autostart.log"; CALLS="$SB/calls"
  mkdir -p "$D"; : > "$CALLS"
  export AIWS_AUTOSTART_DIR="$D" AIWS_AUTOSTART_LOG="$LOG" AIWS_AUTOSTART_TIMEOUT="${2:-5}"
}
# add <nombre> [cuerpo]: script ejecutable que anota "nombre acción" en $CALLS
add() {
  printf '#!/usr/bin/env bash\necho "%s $1" >> "%s"\n%s\n' "$1" "$CALLS" "${2:-}" > "$D/$1"
  chmod +x "$D/$1"
}
autostart() { bash "$SCRIPT" "$@"; }

t_rejects_unknown_action() {
  sandbox args
  autostart restart >/dev/null 2>&1; assert_eq "acción desconocida" 2 "$?"
  autostart >/dev/null 2>&1; assert_eq "sin acción" 2 "$?"
}

t_missing_folder_is_a_no_op() {
  sandbox none; rmdir "$D"
  assert_ok "sin carpeta no falla" autostart start
  [[ ! -e "$LOG" ]] && ok || nok "sin carpeta no debía crear el log"
}

t_start_runs_by_name_and_stop_in_reverse() {
  sandbox order
  add 20-b; add 10-a; add 30-c
  autostart start >/dev/null && autostart stop >/dev/null
  assert_eq "orden" "10-a start
20-b start
30-c start
30-c stop
20-b stop
10-a stop" "$(cat "$CALLS")"
}

t_skips_non_executables_folders_and_broken_links() {
  sandbox skip
  add 10-ok
  echo 'echo nope >> /dev/null' > "$D/20-not-exec"
  mkdir "$D/30-folder"
  ln -s "$SB/does-not-exist" "$D/40-broken" 2>/dev/null || true
  assert_ok "termina bien" autostart start
  assert_eq "solo el ejecutable" "10-ok start" "$(cat "$CALLS")"
}

t_follows_symlinks_to_project_scripts() {   # el caso de uso: ln -s /workspace/proyecto/scripts/x.sh autostart.d/
  sandbox link
  mkdir -p "$SB/project"
  printf '#!/usr/bin/env bash\necho "loop $1" >> "%s"\n' "$CALLS" > "$SB/project/live_loop.sh"
  chmod +x "$SB/project/live_loop.sh"
  ln -s "$SB/project/live_loop.sh" "$D/10-live-loop" 2>/dev/null || { echo "    (sin symlinks en este sistema: se omite)"; return 0; }
  [[ -L "$D/10-live-loop" ]] || { echo "    (sin symlinks reales en este sistema: se omite)"; return 0; }
  autostart start >/dev/null
  assert_eq "corre el destino del enlace" "loop start" "$(cat "$CALLS")"
}

t_a_failing_script_does_not_stop_the_others() {
  sandbox fail
  add 10-bad 'echo "boom" >&2; exit 3'; add 20-good
  local out rc; out="$(autostart start)"; rc=$?
  assert_eq "código de salida con un fallo" 1 "$rc"
  assert_eq "el siguiente corre igual" "10-bad start
20-good start" "$(cat "$CALLS")"
  assert_has "avisa en la salida" "$out" "10-bad start falló (código 3)"
  assert_has "la salida del script va al log" "$(cat "$LOG")" "boom"
}

t_a_hanging_script_is_killed() {   # ignora TERM: timeout lo mata con KILL a los 5 s extra
  sandbox hang 1
  add 10-hang 'trap "" TERM; sleep 60'; add 20-after
  local start=$SECONDS out
  out="$(autostart start)"
  (( SECONDS - start < 15 )) && ok || nok "tardó $((SECONDS - start)) s con un script colgado"
  assert_has "avisa del límite" "$out" "superó 1 s"
  assert_has "el siguiente corre igual" "$(cat "$CALLS")" "20-after start"
}

t_background_child_does_not_block() {   # start que deja un proceso en segundo plano con la salida heredada
  sandbox bg
  add 10-daemon '( sleep 30 & ) ; echo "lanzado"'
  local start=$SECONDS out
  out="$(autostart start)"
  (( SECONDS - start < 5 )) && ok || nok "el proceso en segundo plano bloqueó $((SECONDS - start)) s"
  assert_has "ok" "$out" "10-daemon start: ok"
}

t_log_is_rotated() {
  sandbox rotate
  add 10-a
  head -c 1100000 /dev/zero | tr '\0' x > "$LOG"
  autostart start >/dev/null
  assert_file "log anterior conservado" "$LOG.1"
  local n; n="$(wc -c < "$LOG" | tr -d ' ')"
  (( n < 10000 )) && ok || nok "el log nuevo debía empezar vacío (tiene $n bytes)"
}

for t in t_rejects_unknown_action t_missing_folder_is_a_no_op t_start_runs_by_name_and_stop_in_reverse \
         t_skips_non_executables_folders_and_broken_links t_follows_symlinks_to_project_scripts \
         t_a_failing_script_does_not_stop_the_others t_a_hanging_script_is_killed \
         t_background_child_does_not_block t_log_is_rotated; do
  run "$t"
done

p="$(wc -l < "$PASSES" | tr -d ' ')"; f="$(wc -l < "$FAILS" | tr -d ' ')"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
