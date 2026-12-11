#!/usr/bin/env bash
# =============================================================================
# Pruebas de config/ws-tools (instala las CLIs de agentes fijadas en tools.lock en ~/.npm-global).
#
#   bash tests/ws-tools.test.sh
#
# Sin Docker, sin red y sin root: un npm falso (AIWS_NPM) escribe el package.json que dejaría npm.
# El arranque real (entrypoint.sh -> ws-tools sync como ai) está en tests/entrypoint.test.sh.
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/config/ws-tools"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

# npm falso: "install -g ... --prefix P paquete@versión" -> P/lib/node_modules/paquete/package.json.
# Anota cada paquete@versión en $CALLS; falla con el paquete de FAKE_NPM_FAIL.
cat > "$TMP/npm" <<'EOF'
#!/usr/bin/env bash
prefix=""; spec=""
while (( $# )); do
  case "$1" in
    --prefix) prefix="$2"; shift 2 ;;
    -*|install) shift ;;
    *) spec="$1"; shift ;;
  esac
done
echo "$spec" >> "$CALLS"
pkg="${spec%@*}"; ver="${spec##*@}"
[[ "$pkg" == "${FAKE_NPM_FAIL:-}" ]] && { echo "npm ERR! network" >&2; exit 1; }
[[ "$ver" == latest ]] && ver=9.9.9
mkdir -p "$prefix/lib/node_modules/$pkg"
printf '{"name":"%s","version":"%s"}\n' "$pkg" "$ver" > "$prefix/lib/node_modules/$pkg/package.json"
launcher "$prefix" "$pkg"
EOF
chmod +x "$TMP/npm"

# Fake playwright / node: record the call and drop a browser directory where PLAYWRIGHT_BROWSERS_PATH points.
# They fail when FAKE_PW_FAIL=1.
cat > "$TMP/playwright" <<'EOF'
#!/usr/bin/env bash
echo "playwright $*" >> "$CALLS"
[[ "${FAKE_PW_FAIL:-}" == 1 ]] && { echo "download failed" >&2; exit 1; }
mkdir -p "$PLAYWRIGHT_BROWSERS_PATH/chromium_headless_shell-1"
EOF
cat > "$TMP/node" <<'EOF'
#!/usr/bin/env bash
echo "node ${1#"$AIWS_NODE_MODULES"/} ${*:2}" >> "$CALLS"
[[ "${FAKE_PW_FAIL:-}" == 1 ]] && exit 1
mkdir -p "$PLAYWRIGHT_BROWSERS_PATH/chromium-1"
EOF
chmod +x "$TMP/playwright" "$TMP/node"

# sandbox <nombre> <líneas del lock...>: home, prefijo, lock y log propios por prueba
sandbox() {
  SB="$TMP/$1"; shift
  export HOME="$SB/home" NPM_CONFIG_PREFIX="$SB/home/.npm-global" AIWS_NPM="$TMP/npm"
  export AIWS_TOOLS_LOCK="$SB/tools.lock" CALLS="$SB/calls" AIWS_TOOLS_LOCK_WAIT=2
  export AIWS_BROWSERS_LOCK="$SB/browsers.lock" AIWS_PLAYWRIGHT="$TMP/playwright" AIWS_NODE="$TMP/node" AIWS_NODE_MODULES="$SB/node_modules"
  unset PLAYWRIGHT_BROWSERS_PATH
  LOG="$HOME/.config/ai-workspace/tools-sync.log"
  mkdir -p "$HOME"; : > "$CALLS"
  { echo "# bin|paquete|versión"; printf '%s\n' "$@"; } > "$AIWS_TOOLS_LOCK"
}
# launcher <prefijo> <paquete>: el ejecutable que npm deja en <prefijo>/bin (nombre de la CLI según el lock)
launcher() { local b; b="$(awk -F'|' -v p="$2" '$2 == p { print $1 }' "$AIWS_TOOLS_LOCK")"; [[ -n "$b" ]] || return 0; mkdir -p "$1/bin"; : > "$1/bin/$b"; }
export -f launcher
# installed <paquete> <versión>: simula una instalación previa (de la imagen anterior o del usuario)
installed() {
  mkdir -p "$NPM_CONFIG_PREFIX/lib/node_modules/$1"
  launcher "$NPM_CONFIG_PREFIX" "$1"
  printf '{"version":"%s"}\n' "$2" > "$NPM_CONFIG_PREFIX/lib/node_modules/$1/package.json"
}
version_of() { sed -n 's/.*"version":"\([^"]*\)".*/\1/p' "$NPM_CONFIG_PREFIX/lib/node_modules/$1/package.json"; }
ws_tools() { bash "$SCRIPT" "$@"; }

t_rejects_unknown_action() {
  sandbox args "claude|@anthropic-ai/claude-code|2.1.296"
  ws_tools reinstall >/dev/null 2>&1; assert_eq "acción desconocida" 2 "$?"
  ws_tools >/dev/null 2>&1; assert_eq "sin acción" 2 "$?"
}

t_missing_lock_is_a_no_op() {
  sandbox nolock; rm -f "$AIWS_TOOLS_LOCK"
  assert_ok "sin tools.lock no falla" ws_tools sync
  assert_eq "no llama a npm" "" "$(cat "$CALLS")"
}

t_installs_missing_tools_at_the_pinned_version() {
  sandbox missing "claude|@anthropic-ai/claude-code|2.1.296" "pi|@earendil-works/pi-coding-agent|1.6.0"
  assert_ok "sync" ws_tools sync
  assert_eq "llamadas" "@anthropic-ai/claude-code@2.1.296
@earendil-works/pi-coding-agent@1.6.0" "$(cat "$CALLS")"
  assert_eq "versión de claude" 2.1.296 "$(version_of @anthropic-ai/claude-code)"
  grep -q "claude 2.1.296 instalado" "$LOG" && ok || nok "el log no registra la instalación"
}

t_up_to_date_tools_are_not_reinstalled() {
  sandbox same "claude|@anthropic-ai/claude-code|2.1.296"
  installed @anthropic-ai/claude-code 2.1.296
  assert_ok "sync" ws_tools sync
  assert_eq "no llama a npm" "" "$(cat "$CALLS")"
}

t_older_tools_are_upgraded_to_the_pin() {
  sandbox older "pi|@earendil-works/pi-coding-agent|1.6.0"
  installed @earendil-works/pi-coding-agent 1.5.9
  assert_ok "sync" ws_tools sync
  assert_eq "versión" 1.6.0 "$(version_of @earendil-works/pi-coding-agent)"
}

t_newer_user_version_is_kept() {   # "pi update" / "claude update" del usuario no se deshacen al reiniciar
  sandbox newer "pi|@earendil-works/pi-coding-agent|1.6.0" "claude|@anthropic-ai/claude-code|2.1.296"
  installed @earendil-works/pi-coding-agent 1.10.0
  installed @anthropic-ai/claude-code 2.1.296-rc.1
  assert_ok "sync" ws_tools sync
  assert_eq "pi se conserva" 1.10.0 "$(version_of @earendil-works/pi-coding-agent)"
  assert_eq "solo la prerelease anterior se actualiza" "@anthropic-ai/claude-code@2.1.296" "$(cat "$CALLS")"
}

t_newer_prerelease_pin_upgrades_older_prerelease() {   # 1.6.0-rc.1 < 1.6.0-rc.2 < 1.6.0
  sandbox prerelease "pi|@earendil-works/pi-coding-agent|1.6.0-rc.2"
  installed @earendil-works/pi-coding-agent 1.6.0-rc.1
  assert_ok "sync" ws_tools sync
  assert_eq "versión" 1.6.0-rc.2 "$(version_of @earendil-works/pi-coding-agent)"
}

t_entrypoint_newer_orders_prereleases() {   # entrypoint.sh 4a lleva su propia copia de newer() dentro de bash -c
  local fn; fn="$(sed -n '/^    newer() {/,/^    }$/p' "$ROOT/entrypoint.sh")"
  [[ -n "$fn" ]] || { nok "no se encontró newer() en entrypoint.sh"; return; }
  eval "$fn"
  local c
  for c in "1.6.0-rc.2 1.6.0-rc.1 0" "1.6.0-rc.1 1.6.0-rc.2 1" "1.6.0 1.6.0-rc.2 0" "1.6.0-rc.2 1.6.0 1" \
           "1.10.0 1.9.0 0" "1.9.0 1.10.0 1" "1.6.0 1.6.0 1" "1.6.0-rc.1 1.6.0-rc.1 1"; do
    set -- $c
    newer "$1" "$2"; assert_eq "newer $1 $2" "$3" "$?"
  done
}

t_missing_launcher_is_reinstalled() {   # el paquete está pero ~/.npm-global/bin/<cli> se borró
  sandbox launcher "claude|@anthropic-ai/claude-code|2.1.296"
  installed @anthropic-ai/claude-code 2.1.296
  rm -f "$NPM_CONFIG_PREFIX/bin/claude"
  assert_has "status la marca rota" "$(ws_tools status)" "rota"
  assert_ok "sync" ws_tools sync
  assert_eq "reinstala" "@anthropic-ai/claude-code@2.1.296" "$(cat "$CALLS")"
}

t_broken_install_is_reinstalled() {   # una instalación cortada (sin package.json legible) no se queda rota para siempre
  sandbox broken "claude|@anthropic-ai/claude-code|2.1.296"
  mkdir -p "$NPM_CONFIG_PREFIX/lib/node_modules/@anthropic-ai/claude-code"
  echo 'no es json' > "$NPM_CONFIG_PREFIX/lib/node_modules/@anthropic-ai/claude-code/package.json"
  assert_ok "sync" ws_tools sync
  assert_eq "versión" 2.1.296 "$(version_of @anthropic-ai/claude-code)"
}

t_latest_pin_only_installs_when_missing() {
  sandbox latest "claude|@anthropic-ai/claude-code|latest" "pi|@earendil-works/pi-coding-agent|"
  installed @anthropic-ai/claude-code 2.0.0
  assert_ok "sync" ws_tools sync
  assert_eq "solo pi (vacío = latest)" "@earendil-works/pi-coding-agent@latest" "$(cat "$CALLS")"
}

t_one_failure_does_not_stop_the_others() {
  sandbox fail "claude|@anthropic-ai/claude-code|2.1.296" "pi|@earendil-works/pi-coding-agent|1.6.0"
  FAKE_NPM_FAIL=@anthropic-ai/claude-code ws_tools sync >/dev/null 2>&1
  assert_eq "sale con error" 1 "$?"
  assert_eq "pi se instala igual" 1.6.0 "$(version_of @earendil-works/pi-coding-agent)"
  grep -q "claude: falló" "$LOG" && ok || nok "el log no registra el fallo"
}

t_rejects_malformed_lock_lines() {   # el lock lo genera el Dockerfile: una línea rara no se pasa a npm
  sandbox bad "claude|@anthropic-ai/claude-code|2.1.296; rm -rf ~" "x|--registry=http://evil|1.0.0" "pi|@earendil-works/pi-coding-agent|1.6.0"
  ws_tools sync >/dev/null 2>&1
  assert_eq "sale con error" 1 "$?"
  assert_eq "solo la línea válida" "@earendil-works/pi-coding-agent@1.6.0" "$(cat "$CALLS")"
}

t_status_lists_each_tool_state() {
  sandbox status "claude|@anthropic-ai/claude-code|2.1.296" "pi|@earendil-works/pi-coding-agent|1.6.0" "opencode|opencode-ai|1.19.0"
  installed @anthropic-ai/claude-code 2.1.296
  installed @earendil-works/pi-coding-agent 1.7.0
  out="$(ws_tools status)"; assert_eq "status sale bien" 0 "$?"
  grep -qE '^claude +2\.1\.296 +2\.1\.296 +al día' <<< "$out" && ok || nok "claude: $out"
  grep -qE '^pi +1\.6\.0 +1\.7\.0 +más nueva \(se conserva\)' <<< "$out" && ok || nok "pi: $out"
  grep -qE '^opencode +1\.19\.0 +- +falta' <<< "$out" && ok || nok "opencode: $out"
  assert_eq "status no instala" "" "$(cat "$CALLS")"
}

t_concurrent_sync_waits_for_the_lock() {   # el sync del arranque y uno manual no instalan a la vez
  sandbox lock "pi|@earendil-works/pi-coding-agent|1.6.0"
  mkdir -p "$HOME/.cache"
  ( exec 9>"$HOME/.cache/ws-tools.lock"; flock 9; sleep 4 ) &
  sleep 0.5
  AIWS_TOOLS_LOCK_WAIT=1 ws_tools sync >/dev/null 2>&1
  assert_eq "sin el lock sale con error" 1 "$?"
  assert_eq "no llama a npm" "" "$(cat "$CALLS")"
  wait
}

# browsers <names...>: enable browser downloads and install the playwright-core of playwright-cli and playwright-mcp
browsers() {
  printf '%s\n' "$@" > "$AIWS_BROWSERS_LOCK"
  local p; for p in cli mcp; do
    mkdir -p "$AIWS_NODE_MODULES/@playwright/$p/node_modules/playwright-core"; : > "$AIWS_NODE_MODULES/@playwright/$p/node_modules/playwright-core/cli.js"
  done
}

t_browsers_are_downloaded_to_the_user_cache() {   # Chromium lives in ~/.cache/ms-playwright (user volume), not in the image
  sandbox browsers "pi|@earendil-works/pi-coding-agent|1.6.0"
  browsers chromium
  assert_ok "sync" ws_tools sync
  assert_eq "llamadas" "@earendil-works/pi-coding-agent@1.6.0
playwright install --only-shell chromium
node @playwright/cli/node_modules/playwright-core/cli.js install --no-shell chromium
node @playwright/mcp/node_modules/playwright-core/cli.js install --no-shell chromium" "$(cat "$CALLS")"
  [[ -d "$HOME/.cache/ms-playwright/chromium_headless_shell-1" && -d "$HOME/.cache/ms-playwright/chromium-1" ]] && ok || nok "los navegadores no quedaron en ~/.cache/ms-playwright"
  grep -q "navegadores: chromium listo" "$LOG" && ok || nok "el log no registra los navegadores"
}

t_without_browsers_lock_no_browser_is_downloaded() {   # INSTALL_PLAYWRIGHT_BROWSERS=false
  sandbox nobrowsers "pi|@earendil-works/pi-coding-agent|1.6.0"
  assert_ok "sync" ws_tools sync
  assert_eq "solo npm" "@earendil-works/pi-coding-agent@1.6.0" "$(cat "$CALLS")"
}

t_browser_download_failure_is_logged() {   # sin red: se reintenta en el próximo arranque, las CLIs se instalan igual
  sandbox pwfail "pi|@earendil-works/pi-coding-agent|1.6.0"
  browsers chromium
  FAKE_PW_FAIL=1 ws_tools sync >/dev/null 2>&1
  assert_eq "sale con error" 1 "$?"
  assert_eq "pi se instala igual" 1.6.0 "$(version_of @earendil-works/pi-coding-agent)"
  grep -q "navegadores: falló la descarga de chromium" "$LOG" && ok || nok "el log no registra el fallo"
}

t_rejects_malformed_browser_names() {
  sandbox pwbad
  browsers "chromium --force" chromium
  ws_tools sync >/dev/null 2>&1
  assert_eq "sale con error" 1 "$?"
  assert_eq "solo el nombre válido" 3 "$(grep -c ' chromium$' "$CALLS")"
}

t_status_lists_downloaded_browsers() {
  sandbox pwstatus
  browsers chromium
  assert_has "faltan" "$(ws_tools status)" "navegadores: faltan (ws-tools sync)"
  mkdir -p "$HOME/.cache/ms-playwright/__dirlock" "$HOME/.cache/ms-playwright/daemon" "$HOME/.cache/ms-playwright/b"
  assert_has "el lock de Playwright y los directorios de playwright-cli no cuentan" "$(ws_tools status)" "navegadores: faltan (ws-tools sync)"
  mkdir -p "$HOME/.cache/ms-playwright/chromium-1247"
  assert_has "listos" "$(ws_tools status)" "navegadores: chromium-1247 "
}

for t in t_browsers_are_downloaded_to_the_user_cache t_without_browsers_lock_no_browser_is_downloaded \
         t_browser_download_failure_is_logged t_rejects_malformed_browser_names t_status_lists_downloaded_browsers \
         t_rejects_unknown_action t_missing_lock_is_a_no_op t_installs_missing_tools_at_the_pinned_version \
         t_up_to_date_tools_are_not_reinstalled t_older_tools_are_upgraded_to_the_pin t_newer_user_version_is_kept \
         t_newer_prerelease_pin_upgrades_older_prerelease t_entrypoint_newer_orders_prereleases t_missing_launcher_is_reinstalled \
         t_broken_install_is_reinstalled t_latest_pin_only_installs_when_missing t_one_failure_does_not_stop_the_others \
         t_rejects_malformed_lock_lines t_status_lists_each_tool_state t_concurrent_sync_waits_for_the_lock; do
  run "$t"
done

p="$(wc -l < "$PASSES" | tr -d ' ')"; f="$(wc -l < "$FAILS" | tr -d ' ')"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
