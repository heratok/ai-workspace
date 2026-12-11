#!/usr/bin/env bash
# =============================================================================
# Pruebas de versiones fijadas (builds reproducibles).
#
#   bash tests/pins.test.sh
#
# Sin red ni Docker: son comprobaciones estáticas de Dockerfile, compose,
# env.example y dependabot. Evitan que vuelva a colarse un "latest" implícito.
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOCKERFILE="$ROOT/Dockerfile"
COMPOSE="$ROOT/docker-compose.yml"
ENVEX="$ROOT/env.example"
DEPENDABOT="$ROOT/.github/dependabot.yml"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

# ARG de Dockerfile -> valor por defecto
default_of() { sed -n -E "s/^ARG $1=\"?([^\" ]*)\"?.*/\1/p" "$DOCKERFILE" | head -n1; }

PIN_ARGS=(CLAUDE_CODE_VERSION PI_VERSION OPENCODE_VERSION PNPM_VERSION PLAYWRIGHT_VERSION PLAYWRIGHT_CLI_VERSION PLAYWRIGHT_MCP_VERSION UV_VERSION MISE_VERSION HERDR_VERSION GENTLE_AI_VERSION DOPPLER_VERSION)
SHA_TOOLS=(HERDR MISE GENTLE_AI DOPPLER)   # binarios verificados con un SHA256 fijado en el repo por arquitectura
SHA_ARGS=(); for p in "${SHA_TOOLS[@]}"; do SHA_ARGS+=("${p}_SHA256_AMD64" "${p}_SHA256_ARM64"); done
ALL_PINS=("${PIN_ARGS[@]}" "${SHA_ARGS[@]}")

t_every_pin_arg_has_a_concrete_default() {
  local a v
  for a in "${PIN_ARGS[@]}"; do
    v="$(default_of "$a")"
    assert_match "default de $a" "$v" '^v?[0-9]+\.[0-9]+\.[0-9]+$'
  done
}

# Docker invalida la caché de TODOS los RUN posteriores a un ARG que cambia: cada ARG (después del FROM)
# se declara justo antes del RUN que lo usa, sin un RUN en medio que se reconstruya por nada.
t_args_are_declared_right_before_their_first_run() {
  local out
  # Por cada RUN (con sus líneas de continuación): los ARG pendientes que usa quedan resueltos; los que no usa
  # quedan "saltados". Se informa un ARG saltado que algún RUN posterior sí usa (ARG solo de entorno, como
  # DEBIAN_FRONTEND, nunca se cita y no cuenta).
  out="$(awk '
    function uses(a) { return index(body, "$" a) || index(body, "${" a) }
    /^FROM / { staged = 1; next }
    staged && /^ARG [A-Z_0-9]+=/ { name = $2; sub(/=.*/, "", name); pending[name] = 1; next }
    staged && /^RUN / { inrun = 1; body = ""; runline = NR }
    inrun {
      body = body "\n" $0
      if ($0 ~ /\\$/) next
      inrun = 0
      for (a in pending) {
        if (uses(a)) { if (a in skipped) print a " (RUN de la línea " skipped[a] " antes de su primer uso)"; delete pending[a] }
        else if (!(a in skipped)) skipped[a] = runline
      }
    }
  ' "$DOCKERFILE")"
  assert_eq "ARG con un RUN que no lo usa antes de su primer uso" "" "$out"
}

t_npm_packages_are_installed_with_explicit_versions() {
  local body; body="$(<"$DOCKERFILE")"
  assert_has "claude"   "$body" 'claude|@anthropic-ai/claude-code|${CLAUDE_CODE_VERSION:-latest}'
  assert_has "pi"       "$body" 'pi|@earendil-works/pi-coding-agent|${PI_VERSION:-latest}'
  assert_has "opencode" "$body" 'opencode|opencode-ai|${OPENCODE_VERSION:-latest}'
  assert_has "pnpm"     "$body" 'pnpm@${PNPM_VERSION:-latest}'
  assert_has "playwright" "$body" 'playwright@${PLAYWRIGHT_VERSION:-latest}'
  assert_has "pw cli"   "$body" '@playwright/cli@${PLAYWRIGHT_CLI_VERSION:-latest}'
  assert_has "pw mcp"   "$body" '@playwright/mcp@${PLAYWRIGHT_MCP_VERSION:-latest}'
}

t_uv_and_mise_are_pinned() {
  local body; body="$(<"$DOCKERFILE")"
  # Docker no expande variables en "COPY --from=": uv va como etapa propia (FROM acepta ARG global)
  assert_has "uv"   "$body" 'FROM ghcr.io/astral-sh/uv:${UV_VERSION} AS uv'
  assert_has "uv copy" "$body" 'COPY --from=uv /uv /uvx /usr/local/bin/'
  assert_has "mise" "$body" 'jdx/mise/releases/download/${v}/mise-${v}-linux-'
  if grep -q 'astral-sh/uv:latest' "$DOCKERFILE"; then nok "uv sigue en :latest"; else ok; fi
}

t_compose_forwards_every_pin() {
  local a
  for a in "${ALL_PINS[@]}"; do
    grep -qE "^[[:space:]]+$a: \\\$\{$a:-" "$COMPOSE" && ok || nok "compose no reenvía $a"
  done
}

t_compose_defaults_match_dockerfile() {
  local a d c
  for a in "${ALL_PINS[@]}"; do
    d="$(default_of "$a")"
    c="$(sed -n -E "s/^[[:space:]]+$a: \\\$\{$a:-([^}]*)\}.*/\1/p" "$COMPOSE" | head -n1)"
    [[ "$c" == "$d" ]] && ok || nok "$a: compose='$c' Dockerfile='$d'"
  done
}

# La imagen de GHCR se construye con los ARG del Dockerfile; setup.sh la usa si el .env coincide con los
# valores por defecto del compose. Si ambos difieren, un servidor "por defecto" bajaría otra imagen.
t_every_build_arg_default_matches_dockerfile() {
  local line a c d n=0
  while IFS= read -r line; do
    [[ "$line" =~ ^[[:space:]]+([A-Z0-9_]+):\ \$\{([A-Z0-9_]+):-([^}]*)\} ]] || continue
    a="${BASH_REMATCH[1]}"; c="${BASH_REMATCH[3]}"; n=$((n + 1))
    [[ "${BASH_REMATCH[2]}" == "$a" ]] || { nok "$a se reenvía desde otra variable (${BASH_REMATCH[2]})"; continue; }
    grep -qE "^ARG $a=" "$DOCKERFILE" || { nok "$a no tiene ARG con valor por defecto en el Dockerfile"; continue; }
    d="$(default_of "$a")"
    [[ "$c" == "$d" ]] && ok || nok "$a: compose='$c' Dockerfile='$d'"
  done < <(sed -n '/^  ai-workspace:/,/^    image:/p' "$COMPOSE")
  (( n >= 30 )) && ok || nok "se esperaban al menos 30 argumentos de build en el compose (encontrados: $n)"
}

t_env_example_documents_every_pin() {
  local a
  for a in "${ALL_PINS[@]}"; do
    grep -qE "^#? ?$a=" "$ENVEX" && ok || nok "env.example no documenta $a"
  done
}

t_tailscale_tag_is_not_stable() {
  local tag; tag="$(sed -n -E 's/^(# )?TS_IMAGE_TAG=(.*)/\2/p' "$ENVEX" | head -n1)"
  assert_match "TS_IMAGE_TAG en env.example" "$tag" '^v[0-9]+\.[0-9]+\.[0-9]+$'
  grep -qE 'TS_IMAGE_TAG:-v[0-9]+\.[0-9]+\.[0-9]+' "$COMPOSE" && ok || nok "compose no usa un tag fijo de tailscale por defecto"
}

t_dependabot_watches_docker_and_compose() {
  local body; body="$(<"$DEPENDABOT")"
  assert_has "docker"         "$body" 'package-ecosystem: docker'
  assert_has "docker-compose" "$body" 'package-ecosystem: docker-compose'
}

t_herdr_and_gentle_ai_checksums_are_pinned() {
  local a v
  for a in "${SHA_ARGS[@]}"; do
    v="$(default_of "$a")"
    assert_match "sha de $a" "$v" '^[0-9a-f]{64}$'
  done
}

t_herdr_and_gentle_ai_are_not_installed_with_live_scripts() {
  local body; body="$(<"$DOCKERFILE")"
  # ni el script de herdr.dev ni el de la rama main de gentle-ai: se ejecutaban en vivo y siempre traían la última
  if grep -qE 'herdr\.dev/install\.sh' <<< "$body"; then nok "Herdr no debe instalarse con herdr.dev/install.sh"; else ok; fi
  if grep -qE 'gentle-ai/main/scripts/install\.sh' <<< "$body"; then nok "Gentle AI no debe instalarse con el script de la rama main"; else ok; fi
  assert_has "binario de herdr" "$body" 'herdrdev/herdr/releases/download/v${HERDR_VERSION}/herdr-linux-'
  assert_has "checksum de herdr" "$body" 'HERDR_SHA256_AMD64'
  assert_has "archivo de gentle-ai" "$body" 'Gentleman-Programming/gentle-ai/releases/download/v${GENTLE_AI_VERSION}'
  assert_has "checksum de gentle-ai" "$body" 'GENTLE_AI_SHA256_AMD64'
  [[ "$(grep -cE 'sha256sum -c' <<< "$body")" -ge 5 ]] && ok || nok "debe verificarse con sha256sum -c: node, mise, herdr, gentle-ai y doppler (mínimo 5 usos)"
}

t_mise_is_not_installed_with_a_live_script() {   # antes: curl https://mise.run | sh, sin checksum
  local body; body="$(<"$DOCKERFILE")"
  if grep -qE 'mise\.run' <<< "$body"; then nok "mise no debe instalarse con el script de mise.run"; else ok; fi
  if grep -qE '\|[[:space:]]*([A-Z_]+=[^ ]+[[:space:]]+)*(ba|z)?sh([[:space:]]|$)' <<< "$(grep -vE '^[[:space:]]*#' "$DOCKERFILE" | grep -vE 'antigravity|fetch-script')"; then
    nok "ningún instalador descargado se ejecuta con | sh (salvo agy, que no se fija)"; else ok; fi
}

# Cada binario de release se verifica contra los SHA256 fijados de SU arquitectura, en el mismo RUN que lo baja
run_of() {   # run_of <ARG>: cuerpo del primer RUN que usa ${ARG} (o ${ARG#...})
  awk -v a="\${$1" '/^RUN / { inrun = 1; body = "" } inrun { body = body "\n" $0; if ($0 ~ /\\$/) next; inrun = 0; if (index(body, a)) { print body; exit } }' "$DOCKERFILE"
}
t_each_release_binary_is_checked_against_its_pinned_sha_per_arch() {
  local p run
  for p in "${SHA_TOOLS[@]}"; do
    run="$(run_of "${p}_VERSION")"
    [[ -n "$run" ]] || { nok "no hay RUN que use \${${p}_VERSION}"; continue; }
    assert_has "$p: amd64 usa su sha" "$run" "amd64) "
    assert_has "$p: sha amd64" "$run" "sha=\"\${${p}_SHA256_AMD64}\""
    assert_has "$p: sha arm64" "$run" "sha=\"\${${p}_SHA256_ARM64}\""
    assert_has "$p: arquitectura no soportada falla" "$run" 'arquitectura no soportada"; exit 1'
    assert_has "$p: se verifica" "$run" '"${sha}  '
    assert_has "$p: con sha256sum -c" "$run" '| sha256sum -c -'
  done
}

t_doppler_is_installed_from_its_pinned_release_not_apt() {
  local body; body="$(<"$DOCKERFILE")"
  if grep -qE 'packages.doppler.com' <<< "$body"; then nok "Doppler no debe instalarse desde su repo apt (sin versión)"; else ok; fi
  assert_has "doppler por release" "$body" 'DopplerHQ/cli/releases/download/${DOPPLER_VERSION}'
  assert_has "checksum de doppler" "$body" 'DOPPLER_SHA256_AMD64'
}

t_agy_always_installs_the_latest() {   # decisión: agy no se fija (Google no lista versiones ni da URLs predecibles)
  local body; body="$(<"$DOCKERFILE")"
  assert_has "instalador de agy" "$body" 'antigravity.google/cli/install.sh'
  if grep -qE 'ARG AGY_' <<< "$body"; then nok "agy no debe tener ARG de versión: siempre instala la última"; else ok; fi
}

t_image_label_lists_every_pinned_tool() {   # `./setup.sh tools` lee esta etiqueta para mostrar lo que hay REALMENTE en la imagen
  local body id; body="$(<"$DOCKERFILE")"
  assert_has "etiqueta" "$body" 'LABEL org.ai-workspace.versions='
  for id in claude-code pi opencode pnpm playwright playwright-cli playwright-mcp uv mise herdr gentle-ai doppler; do
    grep -qE "org\.ai-workspace\.versions=.*[\",]${id}=\\$\{[A-Z_]+_VERSION\}" <<< "$body" && ok || nok "la etiqueta de versiones no incluye $id"
  done
}

t_env_example_pins_are_commented_out() {
  # setup.sh crea el .env COPIANDO env.example y "upgrade" le agrega las claves que falten: si las versiones fijadas
  # estuvieran activas, cada servidor las congelaría para siempre y nunca recibiría los cambios del repo.
  # Van comentadas (solo documentan el valor por defecto); "./setup.sh tools" escribe un valor real cuando eliges uno.
  local a
  for a in "${ALL_PINS[@]}" TS_IMAGE_TAG; do
    if grep -qE "^$a=" "$ENVEX"; then nok "$a está activa en env.example: se copiaría al .env y congelaría el servidor (debe ir comentada: '# $a=...')"; else ok; fi
    grep -qE "^# $a=" "$ENVEX" && ok || nok "$a debe documentarse como '# $a=valor' en env.example"
  done
}

t_ci_checks_that_dotenv_pins_reach_the_build() {
  # ./setup.sh tools escribe las versiones en el .env: esa es TODA su promesa. Si compose dejara de reenviarlas al build
  # (o a la imagen de Tailscale), tools mostraría cambios que nunca se aplican. El CI lo comprueba con "docker compose config".
  local ci="$ROOT/.github/workflows/ci.yml"
  grep -q 'CLAUDE_CODE_VERSION=2.1.290' "$ci" && ok || nok "ci.yml debe escribir un override en el .env (CLAUDE_CODE_VERSION=2.1.290)"
  grep -qE 'CLAUDE_CODE_VERSION: 2[\]?[.]1[\]?[.]290' "$ci" && ok || nok "ci.yml debe comprobar que el override llega al build (CLAUDE_CODE_VERSION: 2.1.290)"
  grep -qE 'HERDR_VERSION: 0[\]?[.]9[\]?[.]3' "$ci" && ok || nok "ci.yml debe comprobar HERDR_VERSION del .env"
  grep -qE 'tailscale/tailscale:v1[\]?[.]100[\]?[.]0' "$ci" && ok || nok "ci.yml debe comprobar que TS_IMAGE_TAG del .env llega a la imagen de Tailscale"
}

t_dependabot_ignores_debian_major_bumps() {   # un salto mayor de debian cambia repos y paquetes: se migra a propósito
  local blk; blk="$(awk '/package-ecosystem: docker$/ {on=1; next} /package-ecosystem:/ {on=0} on' "$DEPENDABOT")"
  grep -q 'dependency-name: debian' <<< "$blk" && ok || nok "dependabot (docker) debe ignorar debian"
  grep -q 'version-update:semver-major' <<< "$blk" && ok || nok "dependabot (docker) debe ignorar solo los saltos de versión mayor de debian"
  grep -q '^[[:space:]]*#.*debian-13-migration' "$DEPENDABOT" && ok || nok "la regla debe apuntar a odd/tasks/debian-13-migration.md en un comentario"
}

# Found by the daily latest build: packages.microsoft.com/debian/13 is signed with the 2025 key (EE4D7792F748182B);
# with the old microsoft.asc apt refuses the repo ("not signed") and INSTALL_MSSQL_TOOLS=true cannot build.
t_mssql_repo_uses_the_key_that_signs_debian_13() {
  grep -q 'packages.microsoft.com/keys/microsoft-2025.asc' "$DOCKERFILE" && ok || nok "el repo de Debian 13 de Microsoft se firma con microsoft-2025.asc"
  ! grep -q 'packages.microsoft.com/keys/microsoft.asc' "$DOCKERFILE" && ok || nok "microsoft.asc ya no firma el repo de Debian 13"
}

# S5: cada clave de un repo apt se descarga a un archivo, se compara su huella con la fijada en el Dockerfile y, si no
# coincide, el build se detiene. Antes se descargaban a ciegas: un repo comprometido o una rotación de clave pasaban solos.
t_apt_repo_keys_are_checked_against_a_pinned_fingerprint() {
  local body url dl next after
  body="$(<"$DOCKERFILE")"
  assert_has "huellas de las claves con gpg --show-keys" "$body" 'gpg --show-keys --with-colons'
  assert_has "cuenta las huellas de clave primaria (no las de subclave)" "$body" '$1 == "pub"'
  assert_has "falla el build con la huella esperada y la descargada" "$body" 'no es la huella fijada'
  assert_has "y se detiene (exit 1)" "$body" 'exit 1'
  local -a urls=(https://cli.github.com/packages/githubcli-archive-keyring.gpg
                 https://www.postgresql.org/media/keys/ACCC4CF8.asc
                 https://packages.microsoft.com/keys/microsoft-2025.asc)
  for url in "${urls[@]}"; do
    dl="$(awk -v u="$url" 'index($0, u) { print; exit }' "$DOCKERFILE")"
    assert_has "$url: se descarga a un archivo temporal" "$dl" '-o /tmp/'
    next="$(awk -v u="$url" 'index($0, u) { getline n; print n; exit }' "$DOCKERFILE")"
    assert_has "$url: la huella se comprueba justo después de descargarla" "$next" 'check_key'
    assert_match "$url: la huella fijada son 40 hex" "$next" '[0-9A-F]{40}'
    after="$(awk -v u="$url" 'index($0, u) { getline; getline n; print n; exit }' "$DOCKERFILE")"
    assert_has "$url: se instala en /etc/apt/keyrings solo después de comprobarla" "$after" '/etc/apt/keyrings/'
  done
}

# S6: las imágenes base van fijadas por digest (forma que Dependabot mantiene con los ecosistemas docker y docker-compose).
t_base_images_are_pinned_by_digest() {
  local line mssql
  while IFS= read -r line; do
    if [[ "$line" == 'FROM ghcr.io/astral-sh/uv:${UV_VERSION} AS uv' ]]; then
      # sin digest a propósito: "tag@sha256:" hace que mande el digest y un UV_VERSION del .env dejaría de aplicarse
      grep -q 'uv va con etiqueta y sin digest' "$DOCKERFILE" && ok || nok "el Dockerfile debe explicar por qué uv va sin digest"
      continue
    fi
    assert_match "FROM fijado por digest: $line" "$line" '^FROM [^ ]+:[^ ]+@sha256:[0-9a-f]{64}$'
  done < <(grep -E '^FROM ' "$DOCKERFILE")
  mssql="$(grep -E '^[[:space:]]+image: mcr[.]microsoft[.]com/mssql/server:' "$COMPOSE")"
  assert_match "imagen de SQL Server fijada por digest: $mssql" "$mssql" '@sha256:[0-9a-f]{64}'
}

t_base_image_and_apt_repos_are_debian_13() {   # trixie: los repos externos deben apuntar a la misma versión que la base
  grep -qE '^FROM debian:13-slim@sha256:[0-9a-f]{64}$' "$DOCKERFILE" && ok || nok "la imagen base debe ser debian:13-slim fijada por digest"
  grep -q 'apt.postgresql.org/pub/repos/apt trixie-pgdg main' "$DOCKERFILE" && ok || nok "PGDG debe usar trixie-pgdg"
  grep -q 'packages.microsoft.com/debian/13/prod trixie main' "$DOCKERFILE" && ok || nok "Microsoft debe usar debian/13/prod trixie"
  local left
  left="$(cd "$ROOT" && git ls-files | grep -vE '^(odd/|tests/pins[.]test[.]sh$)' \
          | xargs grep -nIE 'bookworm|debian/12|[Dd]ebian 12|debian:12|pgdg12' 2>/dev/null)"
  [[ -z "$left" ]] && ok || nok "quedan referencias a Debian 12: $left"
}

# T3b: backup/restore usan como helper la MISMA referencia fijada por digest que el FROM del Dockerfile, DERIVADA de
# ese FROM (helper_image): no hay una segunda copia del digest que quede vieja cuando Dependabot lo sube.
helper_image_from() {   # helper_image_from CARPETA: helper_image() con el Dockerfile de esa carpeta (función pública)
  SCRIPT_DIR="$1" bash -c 'source "$SCRIPT_DIR/lib/common.sh"; helper_image'
}

t_backup_helper_image_is_derived_from_the_pinned_base_image() {
  local base derived body usage
  base="$(awk '/^FROM debian:13-slim@sha256:/{print $2; exit}' "$DOCKERFILE")"
  assert_match "FROM base fijado por digest" "$base" '^debian:13-slim@sha256:[0-9a-f]{64}$'
  derived="$(helper_image_from "$ROOT" 2>/dev/null)"
  assert_eq "el helper de backup/restore deriva la referencia del FROM" "$base" "$derived"
  body="$(<"$ROOT/lib/backup.sh")"
  if grep -q 'debian:13-slim' <<< "$body"; then nok "lib/backup.sh vuelve a citar debian:13-slim a mano: debe usar helper_image"; else ok; fi
  usage="$(grep -vE '^[[:space:]]*#' <<< "$body" | grep -o 'helper_image' | wc -l)"
  assert_eq "backup y extract piden la imagen con helper_image (2 usos)" 2 "$usage"
}

# El helper sigue al Dockerfile: cambiar el digest ahí cambia el valor derivado (sin tocar lib/).
t_helper_image_follows_a_new_dockerfile_digest() {
  local sb fake derived
  sb="$TMP/helper-image"; mkdir -p "$sb"; cp -r "$ROOT/lib" "$sb/"
  fake="debian:13-slim@sha256:$(printf '%064d' 0)"
  printf 'ARG X=1\nFROM %s\n' "$fake" > "$sb/Dockerfile"
  derived="$(helper_image_from "$sb")"
  assert_eq "otro digest en el FROM da otro helper" "$fake" "$derived"
  [[ "$derived" != "$(helper_image_from "$ROOT")" ]] && ok || nok "el helper no puede ser un valor fijo independiente del Dockerfile"
}

# Sin Dockerfile, o con un FROM sin digest, no hay valor seguro: se falla en vez de usar la etiqueta flotante.
t_helper_image_fails_instead_of_using_a_floating_tag() {
  local sb out rc
  sb="$TMP/helper-image-bad"; mkdir -p "$sb"; cp -r "$ROOT/lib" "$sb/"
  printf 'FROM debian:13-slim\n' > "$sb/Dockerfile"
  out="$(helper_image_from "$sb" 2>&1)"; rc=$?
  (( rc != 0 )) && ok || nok "un FROM sin digest debe fallar, no caer a debian:13-slim"
  assert_has "explica el motivo" "$out" "etiqueta flotante"
  mv "$sb/Dockerfile" "$sb/Dockerfile.off"
  out="$(helper_image_from "$sb" 2>&1)"; rc=$?
  (( rc != 0 )) && ok || nok "sin Dockerfile debe fallar"
  assert_has "dice qué archivo falta" "$out" "Dockerfile"
}

t_playwright_installs_only_the_browser_each_tool_uses() {   # medido: cli/mcp usan el Chromium completo; la librería en headless, solo el headless-shell
  local ws="$ROOT/config/ws-tools"
  grep -q 'install --only-shell "$b"' "$ws" && ok || nok "la librería playwright debe instalar solo el headless-shell (--only-shell)"
  grep -q 'playwright install-deps chromium' "$DOCKERFILE" && ok || nok "las librerías de sistema de Chromium deben instalarse aparte (install-deps)"
  grep -q "find \"\$NODE_MODULES/@playwright\" -path '\*/playwright-core/cli.js'" "$ws" && ok || nok "solo cli/mcp (@playwright/*) deben descargar el Chromium completo"
  grep -q 'install --no-shell "$b"' "$ws" && ok || nok "cli/mcp deben instalar Chromium sin headless-shell (--no-shell)"
  ! grep -q 'install --with-deps' "$DOCKERFILE" "$ws" && ok || nok "no debe quedar 'install --with-deps' (baja los dos navegadores)"
}

# The browsers (~680 MB) live in the user volume, not in the image: ws-tools downloads them at boot
t_playwright_browsers_are_not_baked_into_the_image() {
  ! grep -vE '^[[:space:]]*#' "$DOCKERFILE" | grep -qE 'install (--only-shell|--no-shell|chromium)' && ok || nok "el Dockerfile no debe descargar navegadores"
  grep -q 'echo chromium > /etc/ai-workspace/browsers.lock' "$DOCKERFILE" && ok || nok "el Dockerfile debe dejar browsers.lock para ws-tools"
  grep -q '^ENV PLAYWRIGHT_BROWSERS_PATH=/home/\${USERNAME}/.cache/ms-playwright' "$DOCKERFILE" && ok || nok "PLAYWRIGHT_BROWSERS_PATH debe apuntar al volumen del usuario"
  ! grep -rq '/opt/ms-playwright' "$DOCKERFILE" "$ROOT/config" && ok || nok "no debe quedar /opt/ms-playwright"
}

for t in t_every_pin_arg_has_a_concrete_default t_args_are_declared_right_before_their_first_run t_npm_packages_are_installed_with_explicit_versions \
         t_playwright_browsers_are_not_baked_into_the_image \
         t_uv_and_mise_are_pinned t_compose_forwards_every_pin t_compose_defaults_match_dockerfile t_every_build_arg_default_matches_dockerfile \
         t_env_example_documents_every_pin t_tailscale_tag_is_not_stable t_dependabot_watches_docker_and_compose t_dependabot_ignores_debian_major_bumps t_base_image_and_apt_repos_are_debian_13 t_mssql_repo_uses_the_key_that_signs_debian_13 t_playwright_installs_only_the_browser_each_tool_uses t_herdr_and_gentle_ai_checksums_are_pinned t_herdr_and_gentle_ai_are_not_installed_with_live_scripts \
         t_mise_is_not_installed_with_a_live_script t_each_release_binary_is_checked_against_its_pinned_sha_per_arch t_doppler_is_installed_from_its_pinned_release_not_apt t_agy_always_installs_the_latest t_image_label_lists_every_pinned_tool t_env_example_pins_are_commented_out t_ci_checks_that_dotenv_pins_reach_the_build \
         t_apt_repo_keys_are_checked_against_a_pinned_fingerprint t_base_images_are_pinned_by_digest \
         t_backup_helper_image_is_derived_from_the_pinned_base_image t_helper_image_follows_a_new_dockerfile_digest \
         t_helper_image_fails_instead_of_using_a_floating_tag; do
  run "$t"
done

p="$(wc -l < "$PASSES")"; f="$(wc -l < "$FAILS")"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
