#!/usr/bin/env bash
# =============================================================================
# Pruebas de scripts/smoke-in-image.sh (lo que corre dentro de la imagen en .github/workflows/latest.yml) y de
# las reglas del workflow diario que construye la imagen con las últimas versiones.
#
#   bash tests/smoke.test.sh
#
# Sin Docker y sin red: herramientas falsas en el PATH. Cada una falla si su nombre está en FAKE_BROKEN.
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SMOKE="$ROOT/scripts/smoke-in-image.sh"
WF="$ROOT/.github/workflows/latest.yml"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

# sandbox <tools...>: a PATH with only these fake tools (plus the shell basics), a tools.lock and a browsers.lock
sandbox() {
  SB="$(mktemp -d "$TMP/sb.XXXXXX")"; mkdir -p "$SB/bin"
  local t
  for t in "$@"; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s/calls"\n[[ " ${FAKE_BROKEN:-} " == *" %s "* ]] && { echo "%s roto" >&2; exit 1; }\necho "%s 1.0.0"\n' \
      "$t" "$SB" "$t" "$t" "$t" > "$SB/bin/$t"
    chmod +x "$SB/bin/$t"
  done
  for t in bash env grep cut sed cat timeout mktemp rm; do ln -sf "$(command -v "$t")" "$SB/bin/$t"; done
  printf '# bin|pkg|ver\nclaude|@anthropic-ai/claude-code|2.1.296\npi|@earendil-works/pi-coding-agent|1.6.0\n' > "$SB/tools.lock"
  echo chromium > "$SB/browsers.lock"
  : > "$SB/calls"
}
smoke() {
  PATH="$SB/bin" AIWS_TOOLS_LOCK="$SB/tools.lock" AIWS_BROWSERS_LOCK="$SB/browsers.lock" \
    SMOKE_REQUIRED="node git herdr" bash "$SMOKE" > "$SB/out" 2>&1
}
ALL=(node git herdr ws-tools claude pi playwright-cli)

t_passes_when_everything_works() {
  sandbox "${ALL[@]}"
  smoke; assert_eq "sale bien" 0 "$?"
  grep -q '^ws-tools sync' "$SB/calls" && ok || nok "debe correr ws-tools sync: $(cat "$SB/calls")"
  grep -q '^claude --version' "$SB/calls" && ok || nok "debe probar claude --version"
  grep -q '^pi --version' "$SB/calls" && ok || nok "debe probar pi --version"
  grep -q '^node ' "$SB/calls" && ok || nok "debe abrir Chromium con la librería playwright"
  grep -q '^playwright-cli open ' "$SB/calls" && ok || nok "debe abrir Chromium con playwright-cli"
}

t_missing_required_tool_fails() {
  sandbox node git ws-tools claude pi playwright-cli
  smoke; assert_eq "falla" 1 "$?"
  assert_has "nombra la que falta" "$(cat "$SB/out")" "FALTA: herdr"
}

t_failed_sync_fails() {
  sandbox "${ALL[@]}"
  FAKE_BROKEN=ws-tools smoke; assert_eq "falla" 1 "$?"
}

t_broken_agent_cli_fails() {   # la versión nueva instala pero no arranca
  sandbox "${ALL[@]}"
  FAKE_BROKEN=pi smoke; assert_eq "falla" 1 "$?"
  assert_has "nombra la rota" "$(cat "$SB/out")" "FALLA: pi --version"
}

t_chromium_that_does_not_launch_fails() {
  sandbox "${ALL[@]}"
  FAKE_BROKEN=node smoke; assert_eq "falla con la librería" 1 "$?"
  sandbox "${ALL[@]}"
  FAKE_BROKEN=playwright-cli smoke; assert_eq "falla con playwright-cli" 1 "$?"
}

t_without_browsers_lock_skips_chromium() {   # INSTALL_PLAYWRIGHT_BROWSERS=false
  sandbox node git herdr ws-tools claude pi
  rm -f "$SB/browsers.lock"
  smoke; assert_eq "sale bien" 0 "$?"
  ! grep -q '^playwright-cli' "$SB/calls" && ok || nok "no debe abrir Chromium"
}

t_workflow_runs_daily_against_the_latest_versions() {
  [[ -f "$WF" ]] || { nok "falta $WF"; return; }
  grep -qE "cron: '[0-9]+ [0-9]+ \* \* \*'" "$WF" && ok || nok "debe correr todos los días"
  grep -q 'workflow_dispatch:' "$WF" && ok || nok "debe poder lanzarse a mano"
  grep -qE 'scripts/update-pins.sh --report [^ ]+ latest all' "$WF" && ok || nok "debe pasar las versiones a las últimas (dejando el informe que aplica el job pins)"
  grep -q 'scripts/smoke-in-image.sh' "$WF" && ok || nok "debe correr el smoke dentro de la imagen"
  grep -q 'no-cache: true' "$WF" && ok || nok "debe construir sin caché (lo que se prueba es lo de hoy)"
  local flag
  for flag in INSTALL_OPENCODE INSTALL_AGY INSTALL_MSSQL_TOOLS; do
    grep -q "$flag=true" "$WF" && ok || nok "debe construir con $flag=true (los componentes apagados también se rompen)"
  done
}

t_workflow_reports_through_one_issue() {
  [[ -f "$WF" ]] || { nok "falta $WF"; return; }
  sed -n '/^permissions:/,/^[a-z]/p' "$WF" | grep -q 'contents: read' && ok || nok "permisos por defecto: solo lectura"
  sed -n '/^permissions:/,/^[a-z]/p' "$WF" | grep -q 'write' && nok "el workflow no debe dar escritura a todo" || ok
  grep -q 'issues: write' "$WF" && ok || nok "el job necesita issues: write para avisar"
  grep -q "if: failure()" "$WF" && ok || nok "el issue se abre solo si falla"
  grep -q 'gh issue close' "$WF" && ok || nok "debe cerrar el issue cuando vuelve a pasar"
  grep -qE 'uses: actions/checkout@[0-9a-f]{40}' "$WF" && ok || nok "actions/checkout fijado por SHA"
  grep -qE 'uses: docker/build-push-action@[0-9a-f]{40}' "$WF" && ok || nok "docker/build-push-action fijado por SHA"
  ! grep -qE 'push: true|docker/login-action' "$WF" && ok || nok "la imagen de prueba nunca se publica"
}

for t in t_passes_when_everything_works t_missing_required_tool_fails t_failed_sync_fails t_broken_agent_cli_fails \
         t_chromium_that_does_not_launch_fails t_without_browsers_lock_skips_chromium \
         t_workflow_runs_daily_against_the_latest_versions t_workflow_reports_through_one_issue; do
  run "$t"
done

p="$(wc -l < "$PASSES" | tr -d ' ')"; f="$(wc -l < "$FAILS" | tr -d ' ')"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
