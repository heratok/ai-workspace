#!/usr/bin/env bash
# =============================================================================
# Pruebas de la documentación: README corto, docs/ con enlaces que no se rompen y la
# tabla de módulos de docs/desarrollo.md al día con los que carga setup.sh.
#
#   bash tests/docs.test.sh
#
# Estáticas (sin Docker ni red). Usa perl solo para el "slug" de los títulos
# (minúsculas y signos según las reglas de GitHub, con letras Unicode).
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
README="$ROOT/README.md"
DOCS="$ROOT/docs"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

DOC_FILES=(instancias configuracion operacion herramientas solucion-de-problemas desarrollo)
MD_FILES() { echo "$README"; local d; for d in "${DOC_FILES[@]}"; do echo "$DOCS/$d.md"; done; }

# slugs de GitHub de todos los títulos de un archivo (un solo perl por archivo; ignora bloques de código)
# minúsculas, sin signos (salvo - y _), espacios -> guiones; el resultado se guarda en caché
anchors_of() {
  local f="$1" c; c="$TMP/anchors.$(echo "$1" | tr "/:\\" "___")"
  [[ -f "$c" ]] || awk '/^```/ {c = !c; next} !c && /^#{1,6} / {sub(/^#+ +/, ""); print}' "$f" \
    | perl -CSD -Mutf8 -ne 's/`//g; $_ = lc; s/[^\p{L}\p{N} _\n-]//g; s/ /-/g; print' > "$c"
  cat "$c"
}

t_readme_is_short() {
  local n; n="$(wc -l < "$README")"
  (( n <= 170 )) && ok || nok "README.md tiene $n líneas (máximo 170: el resto va en docs/)"
}

t_every_doc_exists_and_is_linked_from_readme() {
  local d
  for d in "${DOC_FILES[@]}"; do
    [[ -s "$DOCS/$d.md" ]] && ok || nok "falta docs/$d.md"
    grep -q "docs/$d.md" "$README" && ok || nok "el README no enlaza docs/$d.md"
  done
}

t_every_doc_links_back_to_the_readme() {
  local d
  for d in "${DOC_FILES[@]}"; do
    [[ -f "$DOCS/$d.md" ]] || { nok "falta docs/$d.md"; continue; }
    grep -q '](../README.md)' "$DOCS/$d.md" && ok || nok "docs/$d.md no enlaza de vuelta al README"
  done
}

t_all_relative_links_and_anchors_resolve() {
  local f dir link path anchor target n=0
  while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    dir="$(dirname "$f")"
    while IFS= read -r link; do
      n=$((n + 1))
      path="${link%%#*}"; anchor=""; [[ "$link" == *"#"* ]] && anchor="${link#*#}"
      if [[ -z "$path" ]]; then target="$f"; else target="$dir/$path"; fi
      if [[ ! -e "$target" ]]; then nok "$(basename "$f"): enlace roto a '$link'"; continue; fi
      if [[ -n "$anchor" && -f "$target" && "$target" == *.md ]]; then
        anchors_of "$target" | grep -qxF -- "$anchor" && ok || nok "$(basename "$f"): el ancla '#$anchor' no existe en $(basename "$target")"
      else ok; fi
    done < <(awk '/^```/ {c = !c; next} !c' "$f" | grep -oE '\]\([^)]+\)' | sed -E 's/^\]\(//; s/\)$//' | grep -vE '^(https?:|mailto:)')
  done < <(MD_FILES)
  (( n > 20 )) && ok || nok "se comprobaron solo $n enlaces: ¿se movió el contenido?"
}

t_key_sections_survive_the_split() {
  local h all; all="$(cat "$README" "$DOCS"/*.md 2>/dev/null)"
  for h in '## Inicio rápido' '## Requisitos y Tailscale' '## Varias instancias en un servidor' '## Gestionar instancias con aiws' \
           '### Variables del `.env`' '### Recursos por instancia' '### Componentes' '### Comandos de `setup.sh`' \
           '### Actualizar a la última versión' '## Qué trae la imagen' '## Bases de datos dentro del workspace' \
           '### Login OAuth con callback en localhost' '## Solución de problemas' '## Verificación automática (CI)' '## Migración desde v1'; do
    grep -qF -- "$h" <<< "$all" && ok || nok "se perdió la sección '$h'"
  done
}

sourced_modules() {   # módulos que setup.sh carga de verdad (líneas source, no la cabecera de shellcheck)
  grep -oE 'lib/[a-z0-9-]+\.sh' "$ROOT/setup.sh" | sed -E 's#^lib/##; s#\.sh$##' | sort -u
}

documented_modules() {   # filas de la tabla "Módulo | Contenido" (una por módulo)
  grep -oE '^\| `lib/[a-z0-9-]+\.sh`' "$DOCS/desarrollo.md" | sed -E 's#^\| `lib/([a-z0-9-]+)\.sh`$#\1#' | sort -u
}

t_module_table_lists_every_module_setup_loads() {
  local m listed; listed="$(documented_modules)"
  while IFS= read -r m; do
    [[ -n "$m" ]] || continue
    grep -qxF -- "$m" <<< "$listed" && ok || nok "docs/desarrollo.md no lista lib/$m.sh en la tabla de módulos (setup.sh lo carga)"
  done < <(sourced_modules)
  # y al revés: la tabla no debe listar módulos que setup.sh ya no carga
  while IFS= read -r m; do
    [[ -n "$m" ]] || continue
    sourced_modules | grep -qxF -- "$m" && ok || nok "docs/desarrollo.md lista lib/$m.sh pero setup.sh no lo carga"
  done <<< "$listed"
}

t_code_points_to_the_new_config_doc() {
  grep -q 'docs/configuracion.md' "$ROOT/docker-compose.yml" && ok || nok "docker-compose.yml debe apuntar a docs/configuracion.md"
  grep -q 'docs/configuracion.md' "$ROOT/setup.sh" && ok || nok "setup.sh debe apuntar a docs/configuracion.md"
}

for t in t_readme_is_short t_every_doc_exists_and_is_linked_from_readme t_every_doc_links_back_to_the_readme \
         t_all_relative_links_and_anchors_resolve t_key_sections_survive_the_split t_code_points_to_the_new_config_doc \
         t_module_table_lists_every_module_setup_loads; do
  run "$t"
done

p="$(wc -l < "$PASSES")"; f="$(wc -l < "$FAILS")"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
