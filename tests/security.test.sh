#!/usr/bin/env bash
# =============================================================================
# Pruebas de la configuración del escaneo de seguridad (Hadolint + Trivy) en CI.
#
#   bash tests/security.test.sh
#
# Estáticas (sin Docker ni red): comprueban que las herramientas estén fijadas,
# que el escaneo corra también por calendario y que cada excepción tenga motivo.
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CI="$ROOT/.github/workflows/ci.yml"
LATEST="$ROOT/.github/workflows/latest.yml"
HADOLINT_CFG="$ROOT/.hadolint.yaml"
TRIVY_IGNORE="$ROOT/.trivyignore"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

t_ci_runs_on_a_schedule() {
  grep -qE '^  schedule:' "$CI" && ok || nok "ci.yml no tiene 'schedule:'"
  grep -qE "^    - cron: '[0-9*/, -]+ [0-9*/, -]+ [0-9*/, -]+ [0-9*/, -]+ [0-9*/, -]+'" "$CI" && ok || nok "ci.yml no tiene un cron válido"
}

t_has_a_security_job() {
  grep -qE '^  security:' "$CI" && ok || nok "falta el job 'security'"
}

t_scanners_are_pinned_not_latest() {
  grep -qE 'hadolint/hadolint:v[0-9]+\.[0-9]+\.[0-9]+' "$CI" && ok || nok "hadolint no está fijado a una versión"
  grep -qE 'aquasec/trivy:[0-9]+\.[0-9]+\.[0-9]+' "$CI" && ok || nok "trivy no está fijado a una versión"
  if grep -qE '(hadolint|trivy):latest' "$CI"; then nok "no se debe usar :latest"; else ok; fi
}

t_repo_scan_blocks_only_actionable_findings() {
  local body; body="$(<"$CI")"
  assert_has "trivy fs" "$body" "trivy:"
  grep -qE 'fs .*--ignore-unfixed|--ignore-unfixed .*fs ' "$CI" && ok || nok "el escaneo del repo debe usar --ignore-unfixed"
  grep -qE -- '--exit-code 1' "$CI" && ok || nok "el escaneo del repo debe fallar el CI (--exit-code 1)"
  grep -qE -- '--failure-threshold error' "$CI" && ok || nok "hadolint debe fallar solo en errores"
}

t_image_is_scanned_after_build() {
  grep -qE 'image .*ai-workspace:ci' "$CI" && ok || nok "falta el escaneo de la imagen ai-workspace:ci"
}

t_image_scan_blocks_critical_and_reports_high() {
  grep -qE 'image .*--severity CRITICAL .*--ignore-unfixed .*--exit-code 1 .*ai-workspace:ci|image .*--severity CRITICAL .*--exit-code 1 .*--ignore-unfixed .*ai-workspace:ci' "$CI" && ok || nok "el escaneo de imagen debe bloquear CRITICAL con corrección"
  grep -qE 'image .*--severity HIGH .*--exit-code 0 .*ai-workspace:ci' "$CI" && ok || nok "los HIGH de la imagen deben informarse sin bloquear"
}

t_heavy_jobs_follow_changed_files() {   # build y landing se saltan si el cambio no los toca; lint y security corren siempre
  local body; body="$(<"$CI")"
  assert_has "job changes" "$body" "bash scripts/ci-changes.sh"
  # Una corrida de main cancelada o fallida no debe dejar sin publicar la imagen de su contexto
  assert_has "main construye si falta la imagen" "$body" 'docker manifest inspect "ghcr.io/heratok/ai-workspace:$tag"'
  assert_has "build filtrado" "$body" "if: needs.changes.outputs.image == 'true'"
  assert_has "landing filtrado" "$body" "if: needs.changes.outputs.landing == 'true'"
  grep -qE '^  changes:' "$CI" && ok || nok "falta el job 'changes'"
  awk '/^  (lint|security):/{j=1} /^  [a-z]+:/ && !/^  (lint|security):/{j=0} j && /needs\.changes/' "$CI" | grep -q . && nok "lint y security no deben depender de changes" || ok
}

t_image_scans_share_trivy_cache() {   # sin caché compartida, cada escaneo vuelve a bajar la base de vulnerabilidades (~1 min)
  local n; n="$(grep -cE 'trivy-cache:/root/\.cache/trivy .*image .*ai-workspace:ci' "$CI" || true)"
  (( n == 2 )) && ok || nok "los dos escaneos de la imagen deben montar el volumen trivy-cache (encontrados: $n)"
}

t_image_is_published_only_from_main() {   # los servidores descargan esta imagen: solo la que pasó build y solo desde main
  local job; job="$(sed -n '/^  publish:/,/^  [a-z]*:$/p' "$CI" | sed '$d')"
  [[ -n "$job" ]] && ok || { nok "falta el job 'publish'"; return 0; }
  assert_has "después de build y security" "$job" "needs: [build, security]"
  assert_has "solo main, nunca un PR" "$job" "if: github.ref == 'refs/heads/main' && github.event_name != 'pull_request'"
  assert_has "permiso propio" "$job" "packages: write"
  assert_has "tag del contexto" "$job" "bash scripts/image-tag.sh"
  assert_has "ghcr" "$job" "ghcr.io/heratok/ai-workspace:\${{ steps.tag.outputs.tag }}"
  assert_has "latest" "$job" "ghcr.io/heratok/ai-workspace:latest"
  assert_has "solo amd64" "$job" "platforms: linux/amd64"
  assert_has "reusa la caché del build" "$job" "cache-from: type=gha"
  grep -qE 'uses: docker/login-action@[0-9a-f]{40}' "$CI" && ok || nok "docker/login-action debe ir fijado por SHA"
  # packages: write en otro sitio daría permiso de escritura a pasos que corren código de los PR
  [[ "$(grep -c 'packages: write' "$CI")" == 1 ]] && ok || nok "packages: write debe aparecer solo en el job publish"
  sed -n '/^permissions:/,/^[a-z]/p' "$CI" | grep -q 'packages' && nok "el workflow no debe dar permisos de packages a todos los jobs" || ok
}

# ------------------------------------------------- latest: PR automático con las versiones nuevas
latest_job() {   # latest_job [nombre]: bloque YAML de ese job de latest.yml (sin las claves de primer nivel)
  awk -v h="  ${1:-pins}:" '$0 == h { on = 1; next } on && /^  [a-z][a-z0-9-]*:/ { on = 0 } on' "$LATEST"
}

run_blocks() {   # run_blocks <archivo>: contenido de cada bloque "run:" (de una línea o multilínea)
  awk '
    inb && /^[[:space:]]*$/ { next }
    inb { match($0, /^[[:space:]]*/); if (RLENGTH <= ind) inb = 0 }
    !inb && /^[[:space:]]*(- )?run: \|/ { ind = index($0, "run:") - 1; inb = 1; next }
    !inb && /^[[:space:]]*(- )?run:/ { print; next }
    inb { print }
  ' "$1"
}

t_latest_bumps_the_pins_only_after_a_green_smoke() {
  local job; job="$(latest_job)"
  [[ -n "$job" ]] && ok || { nok "latest.yml no tiene un job 'pins'"; return 0; }
  assert_has "depende del smoke" "$job" "needs: smoke"
  assert_has "solo si el smoke pasó" "$job" "if: needs.smoke.result == 'success'"
  assert_has "sin cambios no hace nada" "$job" '[[ ! -s "$RUNNER_TEMP/pins.tsv" ]]'
  assert_has "rama fija" "$job" 'PR_BRANCH: bot/pin-bump'
  assert_has "rama forzada en cada corrida" "$job" 'git checkout -B "$PR_BRANCH"'
  assert_has "se fuerza el push" "$job" 'git push --force origin'
  assert_has "actualiza el PR ya abierto" "$job" 'gh pr edit "$n"'
  assert_has "crea el PR solo si no hay uno abierto" "$job" "gh pr create --base main --head"
  assert_has "mensaje de commit convencional" "$job" 'chore(pins)'
}

t_latest_pins_job_applies_the_smoke_report() {   # el PR no puede llevar una versión que el smoke no construyó
  local job smoke; job="$(latest_job pins)"; smoke="$(latest_job smoke)"
  [[ -n "$job" && -n "$smoke" ]] && ok || { nok "latest.yml no tiene los jobs 'smoke' y 'pins'"; return 0; }
  assert_has "el smoke resuelve las versiones y deja el informe" "$smoke" 'bash scripts/update-pins.sh --report "$RUNNER_TEMP/pins.tsv" latest all'
  assert_has "el smoke publica el informe como artefacto" "$smoke" "uses: actions/upload-artifact@"
  assert_has "nombre del artefacto" "$smoke" "name: pins-report"
  assert_has "retención corta" "$smoke" "retention-days: 1"
  assert_has "el pins baja ese artefacto" "$job" "uses: actions/download-artifact@"
  assert_has "el mismo artefacto" "$job" "name: pins-report"
  assert_has "aplica las versiones del informe" "$job" 'bash scripts/update-pins.sh apply "$RUNNER_TEMP/pins.tsv"'
  assert_lacks "el pins no vuelve a calcular la última" "$job" "latest all"
  assert_lacks "el pins no genera el informe (lo recibe del smoke)" "$job" "--report"
  assert_lacks "el pins no resuelve versiones por su cuenta" "$job" "update-pins.sh latest"
}

t_latest_artifact_actions_are_pinned_by_full_sha() {
  assert_eq "upload-artifact fijada por SHA, con la versión en el comentario" "1" \
    "$(grep -cE 'uses: actions/upload-artifact@[0-9a-f]{40} # v[0-9]' "$LATEST" || true)"
  assert_eq "download-artifact fijada por SHA, con la versión en el comentario" "1" \
    "$(grep -cE 'uses: actions/download-artifact@[0-9a-f]{40} # v[0-9]' "$LATEST" || true)"
}

t_latest_has_no_expressions_inside_run_blocks() {   # una expresión en un run: es el vector clásico de inyección de script
  local bad; bad="$(run_blocks "$LATEST" | grep -nE '\$\{\{' || true)"
  [[ -z "$bad" ]] && ok || nok "expresión \${{ }} dentro de un run: (pásala por 'env:'): $bad"
}

t_latest_cannot_be_triggered_by_untrusted_input() {   # solo el reloj y a mano: nunca eventos de PR, issues o comentarios
  local on t; on="$(awk '/^on:/{f=1;next} f && /^[a-z]/{f=0} f' "$LATEST")"
  [[ -n "$on" ]] && ok || { nok "latest.yml no tiene un bloque 'on:'"; return 0; }
  assert_has "calendario" "$on" "schedule:"
  assert_has "a mano" "$on" "workflow_dispatch:"
  for t in pull_request pull_request_target issue_comment issues workflow_run repository_dispatch; do
    assert_lacks "sin el disparador $t" "$on" "$t"
  done
  grep -qE '^[[:space:]]+push:' "$LATEST" && nok "latest.yml no debe dispararse con push" || ok
}

t_latest_pushes_the_fixed_branch_only_once() {
  assert_eq "un solo git push" "1" "$(grep -cE '^[[:space:]]*git push' "$LATEST" || true)"
  assert_has "refspec explícito a la rama fija" "$(<"$LATEST")" 'git push --force origin "HEAD:refs/heads/$PR_BRANCH"'
  assert_has "rama fija" "$(<"$LATEST")" "PR_BRANCH: bot/pin-bump"
}

t_latest_write_permissions_live_only_in_the_bump_job() {
  local job; job="$(latest_job)"
  [[ -n "$job" ]] && ok || { nok "latest.yml no tiene un job 'pins'"; return 0; }
  assert_has "contents: write en el job" "$job" "contents: write"
  assert_has "pull-requests: write en el job" "$job" "pull-requests: write"
  # permisos de escritura repartidos por el workflow: cualquier otro job podría modificar código sin querer
  assert_eq "contents: write una sola vez" "1" "$(grep -c 'contents: write' "$LATEST")"
  assert_eq "pull-requests: write una sola vez" "1" "$(grep -c 'pull-requests: write' "$LATEST")"
  local smoke; smoke="$(latest_job smoke)"
  assert_has "el smoke sigue leyendo el repo" "$smoke" "contents: read"
  assert_has "el smoke sigue avisando por issue" "$smoke" "issues: write"
  assert_lacks "el smoke no escribe código" "$smoke" "contents: write"
  assert_lacks "el smoke no abre PRs" "$smoke" "pull-requests"
  sed -n '/^permissions:/,/^[a-z]/p' "$LATEST" | grep -q 'write' && nok "el workflow no debe dar escritura a todos los jobs" || ok
}

t_latest_bump_uses_the_bot_token_and_explains_the_fallback() {
  local job; job="$(latest_job)"
  [[ -n "$job" ]] && ok || { nok "latest.yml no tiene un job 'pins'"; return 0; }
  assert_has "token del bot" "$job" 'secrets.PINS_BOT_TOKEN'
  assert_has "sustituto: el token del repo" "$job" 'secrets.PINS_BOT_TOKEN || github.token'
  assert_eq "el checkout usa ese token (el push entra como el bot)" "1" \
    "$(grep -c 'token: ${{ secrets.PINS_BOT_TOKEN || github.token }}' "$LATEST")"
  assert_has "gh se autentica igual" "$job" 'GH_TOKEN: ${{ secrets.PINS_BOT_TOKEN || github.token }}'
  assert_has "el cuerpo avisa que con el sustituto el CI va a mano" "$job" "a mano"
  assert_lacks "sin acciones de terceros para el PR" "$(cat "$LATEST")" "create-pull-request"
  assert_lacks "sin acciones de terceros para el PR" "$(cat "$LATEST")" "peter-evans"
}

t_latest_actions_are_pinned_by_full_sha() {
  local uses bad
  uses="$(grep -c 'uses: ' "$LATEST" || true)"
  (( uses > 0 )) && ok || { nok "latest.yml no usa ninguna acción"; return 0; }
  bad="$(grep -E 'uses: ' "$LATEST" | grep -vE 'uses: (actions|docker)/[a-z-]+@[0-9a-f]{40} # v[0-9]' || true)"
  assert_eq "todas las acciones fijadas por SHA completo y con su versión en el comentario" "" "$bad"
}

t_ci_step_names_are_valid_yaml() {      # "name: texto: otro" sin comillas rompe el YAML (actionlint: mapping values are not allowed)
  local bad; bad="$(grep -nE '^      - name: [^"'"'"'].*: ' "$CI" || true)"
  [[ -z "$bad" ]] && ok || nok "nombre de paso con ': ' sin comillas: $bad"
}

t_every_test_script_is_shellchecked() {   # un script que ShellCheck no revisa puede esconder errores de shell
  local f n d line; line="$(grep -E 'koalaman/shellcheck' "$CI")"
  for f in "$ROOT"/tests/*.test.sh "$ROOT"/tests/run-all.sh "$ROOT"/tests/helpers/*.sh "$ROOT"/scripts/*.sh "$ROOT"/lib/*.sh; do
    [[ -f "$f" ]] || continue
    d="$(basename "$(dirname "$f")")"; n="$d/$(basename "$f")"
    [[ "$line" == *"$n"* || "$line" == *"$d/*.test.sh"* || "$line" == *"$d/*.sh"* ]] && ok || nok "$n no está en la lista de ShellCheck de ci.yml"
  done
}

t_every_test_script_runs_in_ci() {   # un test que ningún paso del CI ejecuta no protege nada
  local f n
  for f in "$ROOT"/tests/*.test.sh; do
    n="$(basename "$f")"
    grep -qE "run: bash tests/$n" "$CI" && ok || nok "tests/$n no se ejecuta en el CI (falta un paso 'run: bash tests/$n' en ci.yml)"
  done
}

t_hadolint_config_documents_every_ignore() {
  [[ -f "$HADOLINT_CFG" ]] || { nok "falta .hadolint.yaml"; return 0; }
  local line n=0
  while IFS= read -r line; do
    n=$((n + 1))
    [[ "$line" == *"#"* ]] && ok || nok "regla ignorada sin motivo: $line"
  done < <(grep -E '^[[:space:]]+- (DL|SC)[0-9]+' "$HADOLINT_CFG")
  (( n > 0 )) && ok || nok ".hadolint.yaml no ignora nada (¿se midió el baseline?)"
}

t_trivyignore_documents_every_ignore() {
  [[ -f "$TRIVY_IGNORE" ]] || { nok "falta .trivyignore"; return 0; }
  local prev="" line n=0
  while IFS= read -r line; do
    if [[ -n "$line" && "$line" != \#* ]]; then
      n=$((n + 1))
      [[ "$prev" == \#* ]] && ok || nok "excepción sin comentario con el motivo justo encima: $line"
    fi
    prev="$line"
  done < "$TRIVY_IGNORE"
  (( n > 0 )) && ok || nok ".trivyignore no acepta nada (DS-0002 está medido y es intencional)"
}

t_ci_cancels_superseded_runs() {   # two pushes to the same ref should not both burn a 60 min build
  grep -qE '^concurrency:' "$CI" && ok || nok "ci.yml no tiene un bloque 'concurrency:' de nivel superior"
  grep -qE '^  group: ci-\$\{\{ github\.ref \}\}' "$CI" && ok || nok "concurrency debe agrupar por 'ci-\${{ github.ref }}'"
  grep -qE '^  cancel-in-progress: true' "$CI" && ok || nok "concurrency debe tener 'cancel-in-progress: true'"
}

t_every_step_has_a_timeout() {   # a hung suite must not burn the whole job
  local steps timeouts
  steps="$(grep -cE '^      - (name|uses):' "$CI")"
  timeouts="$(grep -cE '^        timeout-minutes: [0-9]+' "$CI")"
  [[ "$steps" -gt 0 && "$steps" == "$timeouts" ]] && ok || nok "pasos: $steps, pasos con timeout-minutes: $timeouts (cada paso necesita el suyo)"
}

t_build_uses_layer_cache() {
  grep -qE 'uses: docker/setup-buildx-action@[0-9a-f]{40}' "$CI" && ok || nok "falta docker/setup-buildx-action fijado por SHA"
  grep -qE 'uses: docker/build-push-action@[0-9a-f]{40}' "$CI" && ok || nok "falta docker/build-push-action fijado por SHA"
  grep -qE 'cache-from: type=gha' "$CI" && ok || nok "el build debe leer la caché de GitHub (cache-from: type=gha)"
  grep -qE 'cache-to: type=gha' "$CI" && ok || nok "el build debe guardar la caché de GitHub (cache-to: type=gha)"
  grep -qE "no-cache: \\$\\{\\{ github\\.event_name == 'schedule' \\}\\}" "$CI" && ok || nok "sin caché solo en la corrida del lunes (no-cache: \${{ github.event_name == 'schedule' }})"
  grep -qE 'load: true' "$CI" && ok || nok "la imagen debe quedar cargada en Docker para los pasos siguientes (load: true)"
  grep -qE 'tags: ai-workspace:ci' "$CI" && ok || nok "la imagen debe llamarse ai-workspace:ci"
}

t_tool_images_pinned_by_digest() {   # a tag can be moved; a digest cannot
  local img
  for img in koalaman/shellcheck hadolint/hadolint aquasec/trivy; do
    if grep -E "$img:" "$CI" | grep -vqE "$img:[^ ]+@sha256:[0-9a-f]{64}"; then
      nok "$img debe ir fijado por digest (tag@sha256:...) en todos sus usos"
    else ok; fi
  done
}

t_landing_is_built_and_audited() {
  grep -qE '^  landing:' "$CI" && ok || nok "falta el job 'landing'"
  grep -qE 'working-directory: landing' "$CI" && ok || nok "el job landing debe trabajar en landing/"
  grep -qE 'run: npm ci' "$CI" && ok || nok "landing debe instalar con 'npm ci'"
  grep -qE 'run: npm run build' "$CI" && ok || nok "landing debe compilar con 'npm run build'"
  grep -qE 'run: npm audit --audit-level=high' "$CI" && ok || nok "landing debe pasar 'npm audit --audit-level=high'"
}

t_dependabot_watches_landing_npm() {
  local dep="$ROOT/.github/dependabot.yml" block
  block="$(awk '/package-ecosystem: npm/{f=1} f&&/package-ecosystem:/&&!/npm/{f=0} f' "$dep")"
  [[ -n "$block" ]] && ok || { nok "dependabot.yml no tiene una entrada npm"; return 0; }
  assert_has "directorio npm" "$block" "directory: /landing"
  assert_has "grupos npm" "$block" "groups:"
}

t_tests_share_one_assert_helper() {   # a fix to an assert must not need 16 copies
  local f n
  [[ -f "$ROOT/tests/helpers/asserts.sh" ]] && ok || { nok "falta tests/helpers/asserts.sh"; return 0; }
  for f in "$ROOT"/tests/*.test.sh; do
    n="$(basename "$f")"
    grep -qE '^source "\$ROOT/tests/helpers/asserts\.sh"' "$f" && ok || nok "$n no carga tests/helpers/asserts.sh"
    if grep -qE '^(ok|nok|run|assert_(eq|has|lacks|ok|fail|match|file))\(\)' "$f"; then nok "$n redefine asserts del helper"; else ok; fi
  done
}

t_run_all_fails_when_any_test_fails() {
  local runner="$ROOT/tests/run-all.sh" d="$TMP/suite" out rc
  [[ -f "$runner" ]] || { nok "falta tests/run-all.sh"; return 0; }
  mkdir -p "$d"
  printf '#!/usr/bin/env bash\necho bien\n' > "$d/a.test.sh"
  printf '#!/usr/bin/env bash\necho mal; exit 1\n' > "$d/b.test.sh"
  out="$(AIWS_TESTS_DIR="$d" bash "$runner" 2>&1)"; rc=$?
  assert_eq "run-all con un test roto: código" "1" "$rc"
  assert_has "run-all nombra el test roto" "$out" "b.test.sh"
  rm "$d/b.test.sh"
  out="$(AIWS_TESTS_DIR="$d" bash "$runner" 2>&1)"; rc=$?
  assert_eq "run-all con todo en verde: código" "0" "$rc"
  assert_has "run-all cuenta los tests" "$out" "1 ok, 0 fallidos"
}

for t in t_ci_runs_on_a_schedule t_has_a_security_job t_scanners_are_pinned_not_latest \
         t_tests_share_one_assert_helper t_run_all_fails_when_any_test_fails \
         t_ci_cancels_superseded_runs t_every_step_has_a_timeout t_build_uses_layer_cache \
         t_tool_images_pinned_by_digest t_landing_is_built_and_audited t_dependabot_watches_landing_npm \
         t_repo_scan_blocks_only_actionable_findings t_image_is_scanned_after_build \
         t_image_scan_blocks_critical_and_reports_high t_image_scans_share_trivy_cache t_heavy_jobs_follow_changed_files t_image_is_published_only_from_main t_ci_step_names_are_valid_yaml t_every_test_script_is_shellchecked t_every_test_script_runs_in_ci t_hadolint_config_documents_every_ignore t_trivyignore_documents_every_ignore \
         t_latest_bumps_the_pins_only_after_a_green_smoke t_latest_write_permissions_live_only_in_the_bump_job \
         t_latest_bump_uses_the_bot_token_and_explains_the_fallback t_latest_actions_are_pinned_by_full_sha \
         t_latest_pins_job_applies_the_smoke_report t_latest_artifact_actions_are_pinned_by_full_sha \
         t_latest_has_no_expressions_inside_run_blocks t_latest_cannot_be_triggered_by_untrusted_input \
         t_latest_pushes_the_fixed_branch_only_once; do
  run "$t"
done

p="$(wc -l < "$PASSES")"; f="$(wc -l < "$FAILS")"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
