#!/usr/bin/env bash
# =============================================================================
# Pruebas de las migraciones que tocan el .env y los contenedores del servidor.
#
#   bash tests/migrations.test.sh
#
# 001 (limpiar versiones previas): no debe borrar datos ni contenedores en uso. Sin Docker real: un "docker" falso
# guarda el estado en archivos (volúmenes, contenedores detenidos y en ejecución) y registra cada llamada. Hallado al
# probar el upgrade en una copia con alias propio: la migración eliminaba el volumen ai-workspace_ai_ssh_host_keys
# (que en una VPS real existe) y forzaba la baja de contenedores corriendo.
# 006 (versión + checksums juntos): un .env que fija MISE/GENTLE_AI/DOPPLER_VERSION sin sus _SHA256_AMD64/ARM64
# rompía el siguiente "./setup.sh update" en "sha256sum -c" (versión nueva, SHA del repo).
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MIG="$ROOT/migrations/001-limpiar-versiones-previas.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

# ------------------------------------------------------------------- sandbox
# Estado del docker falso en $SB/fake: volumes, running, stopped (un nombre por línea) y calls.log
mk_sandbox() {
  SB="$(mktemp -d "$TMP/sb.XXXXXX")"
  mkdir -p "$SB/home" "$SB/bin" "$SB/fake" "$SB/repo"
  : > "$SB/fake/volumes"; : > "$SB/fake/running"; : > "$SB/fake/stopped"; : > "$SB/fake/calls.log"
  cat > "$SB/bin/docker" <<'EOF'
#!/usr/bin/env bash
F="${FAKE_DOCKER_DIR:?}"
echo "$*" >> "$F/calls.log"
has() { grep -qxF "$2" "$F/$1"; }
case "${1:-}" in
  volume)
    case "${2:-}" in
      ls)      pat=""; for a in "$@"; do [[ "$a" == name=* ]] && pat="${a#name=}"; done          # --filter name=X: coincidencia por subcadena, como el docker real
               if [[ -n "$pat" ]]; then grep -F -- "$pat" "$F/volumes" || true; else cat "$F/volumes"; fi ;;
      inspect) has volumes "$3" ;;
      rm)      has volumes "$3" || exit 1; has running_volumes "$3" 2>/dev/null && exit 1; grep -vxF "$3" "$F/volumes" > "$F/v.tmp"; mv "$F/v.tmp" "$F/volumes" ;;
      *) exit 0 ;;
    esac ;;
  container) [[ "${2:-}" == inspect ]] && { has running "$3" || has stopped "$3"; } ;;
  rm)
    shift; force=false; names=()
    for a in "$@"; do if [[ "$a" == -f ]]; then force=true; else names+=("$a"); fi; done
    rc=0
    for n in "${names[@]}"; do
      if has running "$n"; then
        if [[ "$force" == true ]]; then grep -vxF "$n" "$F/running" > "$F/r.tmp"; mv "$F/r.tmp" "$F/running"; else rc=1; fi
      elif has stopped "$n"; then grep -vxF "$n" "$F/stopped" > "$F/s.tmp"; mv "$F/s.tmp" "$F/stopped"
      else rc=1; fi
    done
    exit $rc ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$SB/bin/docker"
  cp -r "$ROOT/setup.sh" "$ROOT/lib" "$ROOT/env.example" "$ROOT/Dockerfile" "$ROOT/docker-compose.yml" "$SB/repo/"
  cp "$SB/repo/env.example" "$SB/repo/.env"
  unset XDG_DATA_HOME
  export HOME="$SB/home" FAKE_DOCKER_DIR="$SB/fake" PATH="$SB/bin:$PATH"
}
add_volumes() { local v; for v in "$@"; do echo "$v" >> "$SB/fake/volumes"; done; }
run_001() {   # como run_migrations: subproceso con las funciones de setup.sh cargadas
  ( cd "$SB/repo" && bash -c 'set -Eeuo pipefail; source "$1"; source "$2"' _ "$SB/repo/setup.sh" "$MIG" ) 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g'
}
calls() { cat "$SB/fake/calls.log"; }
volumes() { tr '\n' ' ' < "$SB/fake/volumes" | sed 's/ $//'; }
dotenv() { sed -n -E "s/^$1=(.*)/\1/p" "$SB/repo/.env" | tail -n1; }
repo_arg() { sed -n -E "s/^ARG $1=\"?([^\" ]*)\"?.*/\1/p" "$SB/repo/Dockerfile" | head -n1; }   # valor por defecto del repo

# ------------------------------------------------------------------- volúmenes
t_001_never_removes_the_obsolete_ssh_keys_volume() {
  mk_sandbox; add_volumes ai-workspace_ai_ssh_host_keys ai_ssh_host_keys ai_home
  local out; out="$(run_001)"
  assert_eq "ningún 'volume rm'" "" "$(calls | grep -E '^volume rm' || true)"
  assert_eq "los volúmenes siguen ahí" "ai-workspace_ai_ssh_host_keys ai_ssh_host_keys ai_home" "$(volumes)"
  assert_has "avisa del volumen" "$out" "ai-workspace_ai_ssh_host_keys"
  assert_has "da el comando para borrarlo a mano" "$out" "docker volume rm ai-workspace_ai_ssh_host_keys"
}

t_001_does_not_flag_the_current_ssh_keys_volume_as_obsolete() {
  mk_sandbox; add_volumes ai_ssh_host_keys
  local out; out="$(run_001)"
  assert_lacks "el volumen vigente no es obsoleto" "$out" "volume rm ai_ssh_host_keys"
}

t_001_still_warns_about_old_database_volumes_and_never_removes_them() {
  mk_sandbox; add_volumes ai_pg_data ai_redis_data
  local out; out="$(run_001)"
  assert_has "avisa de postgres" "$out" "ai_pg_data"
  assert_has "avisa de redis" "$out" "ai_redis_data"
  assert_eq "no se borran" "ai_pg_data ai_redis_data" "$(volumes)"
  assert_eq "ningún 'volume rm'" "" "$(calls | grep -E '^volume rm' || true)"
}

# ------------------------------------------------------------------- contenedores viejos de BD
t_001_never_force_removes_a_running_container() {
  mk_sandbox; echo ai-workspace-postgres >> "$SB/fake/running"
  local out; out="$(run_001)"
  assert_eq "sigue corriendo" "ai-workspace-postgres" "$(cat "$SB/fake/running")"
  assert_eq "ningún 'rm -f'" "" "$(calls | grep -E '^rm .*-f' || true)"
  assert_has "avisa que lo deja intacto" "$out" "ai-workspace-postgres"
}

t_001_removes_old_database_containers_only_when_stopped() {
  mk_sandbox; echo ai-workspace-postgres >> "$SB/fake/stopped"; echo ai-workspace-redis >> "$SB/fake/running"
  run_001 >/dev/null
  assert_eq "el detenido se elimina" "" "$(cat "$SB/fake/stopped")"
  assert_eq "el que corre se conserva" "ai-workspace-redis" "$(cat "$SB/fake/running")"
}

t_001_is_quiet_when_there_is_nothing_to_clean() {
  mk_sandbox
  local out; out="$(run_001)"; assert_eq "código de salida" "0" "$?"
  assert_lacks "sin avisos" "$out" "aviso"
  assert_eq "ninguna llamada destructiva" "" "$(calls | grep -E '^(rm|volume rm)' || true)"
}

# ------------------------------------------------------------------- lo que sí debe seguir haciendo
t_001_still_removes_obsolete_env_variables() {
  mk_sandbox
  printf 'BIND_IP=0.0.0.0\nPOSTGRES_USER=x\nTS_HOSTNAME=mi-equipo\n' >> "$SB/repo/.env"
  run_001 >/dev/null
  assert_eq "BIND_IP fuera" "0" "$(grep -c '^BIND_IP=' "$SB/repo/.env")"
  assert_eq "POSTGRES_USER fuera" "0" "$(grep -c '^POSTGRES_USER=' "$SB/repo/.env")"
  assert_eq "las demás variables se conservan" "1" "$(grep -c '^TS_HOSTNAME=mi-equipo' "$SB/repo/.env")"
}

t_001_is_idempotent() {
  mk_sandbox; add_volumes ai-workspace_ai_ssh_host_keys; echo ai-workspace-postgres >> "$SB/fake/stopped"
  run_001 >/dev/null; local once; once="$(volumes)|$(cat "$SB/fake/stopped")"
  run_001 >/dev/null
  assert_eq "segunda ejecución sin cambios" "$once" "$(volumes)|$(cat "$SB/fake/stopped")"
}

for t in t_001_never_removes_the_obsolete_ssh_keys_volume t_001_does_not_flag_the_current_ssh_keys_volume_as_obsolete \
         t_001_still_warns_about_old_database_volumes_and_never_removes_them t_001_never_force_removes_a_running_container \
         t_001_removes_old_database_containers_only_when_stopped t_001_is_quiet_when_there_is_nothing_to_clean \
         t_001_still_removes_obsolete_env_variables t_001_is_idempotent; do
  run "$t"
done

# ------------------------------------------------------------------- 006: la versión y sus dos checksums van juntos
MIG6="$ROOT/migrations/006-versiones-fijadas-con-checksum.sh"
SHA_A="$(printf 'a%.0s' {1..64})"   # checksums de mentira: la migración no descarga nada
SHA_B="$(printf 'b%.0s' {1..64})"
run_006() {   # como run_migrations: subproceso con las funciones de setup.sh cargadas
  [[ -f "$MIG6" ]] || { echo "falta ${MIG6#"$ROOT/"}"; return 1; }
  ( cd "$SB/repo" && bash -c 'set -Eeuo pipefail; source "$1"; source "$2"' _ "$SB/repo/setup.sh" "$MIG6" ) 2>&1 \
    | sed -E 's/\x1b\[[0-9;]*m//g'
  return "${PIPESTATUS[0]}"
}

t_006_drops_a_version_override_without_its_checksums() {
  # El caso que rompía el servidor: "./setup.sh tools" guardaba solo la versión; el build usaba esa versión con el
  # SHA del repo y "sha256sum -c" fallaba, así que el siguiente "./setup.sh update" no terminaba.
  mk_sandbox
  local host_before; host_before="$(dotenv TS_HOSTNAME)"
  printf 'MISE_VERSION=v2099.1.1\n' >> "$SB/repo/.env"
  local out; out="$(run_006)"; assert_eq "código de salida" "0" "$?"
  assert_eq "la versión suelta se quita (manda el repo)" "" "$(dotenv MISE_VERSION)"
  assert_has "avisa de la versión que quita" "$out" "MISE_VERSION=v2099.1.1"
  assert_has "explica que el build habría fallado" "$out" "sha256sum -c"
  assert_has "dice cómo fijar otra versión bien" "$out" "./setup.sh tools"
  assert_eq "el resto del .env intacto" "$host_before" "$(dotenv TS_HOSTNAME)"
}

t_006_drops_the_lone_version_override_of_each_tool() {
  local spec key other
  for spec in "MISE_VERSION v2099.1.1" "GENTLE_AI_VERSION 2099.1.1" "DOPPLER_VERSION 2099.1.1"; do
    read -r key other <<< "$spec"
    mk_sandbox
    printf '%s=%s\n' "$key" "$other" >> "$SB/repo/.env"
    local out; out="$(run_006)"; assert_eq "$key: código de salida" "0" "$?"
    assert_eq "$key sin checksums: se quita" "" "$(dotenv "$key")"
    assert_has "$key: avisa (dice cuál quita)" "$out" "$key=$other"
  done
}

t_006_keeps_a_complete_group_and_its_two_checksums() {
  mk_sandbox
  printf 'MISE_VERSION=v2099.1.1\nMISE_SHA256_AMD64=%s\nMISE_SHA256_ARM64=%s\n' "$SHA_A" "$SHA_B" >> "$SB/repo/.env"
  local out; out="$(run_006)"; assert_eq "código de salida" "0" "$?"
  assert_eq "grupo completo: se conserva entero" "v2099.1.1|$SHA_A|$SHA_B" \
    "$(dotenv MISE_VERSION)|$(dotenv MISE_SHA256_AMD64)|$(dotenv MISE_SHA256_ARM64)"
  assert_has "avisa de que lo conserva" "$out" "conserva MISE_VERSION=v2099.1.1"
}

t_006_removes_the_group_of_the_repository_as_a_unit() {   # igual que la 003 con Herdr
  mk_sandbox
  local rv; rv="$(repo_arg MISE_VERSION)"
  printf 'MISE_VERSION=%s\nMISE_SHA256_AMD64=%s\nMISE_SHA256_ARM64=%s\n' "$rv" "$SHA_A" "$SHA_B" >> "$SB/repo/.env"
  run_006 >/dev/null; assert_eq "código de salida" "0" "$?"
  assert_eq "versión del repo: se quita el grupo entero" "" \
    "$(dotenv MISE_VERSION)$(dotenv MISE_SHA256_AMD64)$(dotenv MISE_SHA256_ARM64)"
}

t_006_drops_a_group_with_only_one_of_its_checksums() {
  mk_sandbox
  printf 'GENTLE_AI_VERSION=2099.1.1\nGENTLE_AI_SHA256_AMD64=%s\n' "$SHA_A" >> "$SB/repo/.env"
  local out; out="$(run_006)"; assert_eq "código de salida" "0" "$?"
  assert_eq "grupo incompleto: se quita entero" "" "$(dotenv GENTLE_AI_VERSION)$(dotenv GENTLE_AI_SHA256_AMD64)"
  assert_has "avisa" "$out" "GENTLE_AI_VERSION=2099.1.1"
}

t_006_drops_checksums_left_without_their_version() {
  # Un checksum solo también rompe el build: verificaría la versión del repo contra otro SHA.
  mk_sandbox
  printf 'DOPPLER_SHA256_AMD64=%s\n' "$SHA_A" >> "$SB/repo/.env"
  local out; out="$(run_006)"; assert_eq "código de salida" "0" "$?"
  assert_eq "checksum huérfano fuera" "" "$(dotenv DOPPLER_SHA256_AMD64)"
  assert_has "avisa del checksum sin versión" "$out" "no hay DOPPLER_VERSION"
}

t_006_leaves_a_dotenv_without_overrides_untouched_and_is_idempotent() {
  mk_sandbox
  local before; before="$(cksum < "$SB/repo/.env")"
  local out; out="$(run_006)"; assert_eq "código de salida" "0" "$?"
  assert_eq "sin grupos que tocar: no cambia nada" "$before" "$(cksum < "$SB/repo/.env")"
  assert_lacks "y no dice nada" "$out" "==>"
  printf 'MISE_VERSION=v2099.1.1\n' >> "$SB/repo/.env"
  run_006 >/dev/null; local once; once="$(cksum < "$SB/repo/.env")"
  run_006 >/dev/null; assert_eq "segunda ejecución sin cambios" "$once" "$(cksum < "$SB/repo/.env")"
  rm -f "$SB/repo/.env"; run_006 >/dev/null; assert_eq "sin .env no falla" "0" "$?"
}

t_006_survives_a_dotenv_without_a_trailing_newline() {
  mk_sandbox
  printf 'MISE_VERSION=v2099.1.1' >> "$SB/repo/.env"     # última línea sin salto
  local out; out="$(run_006)"; assert_eq "código de salida" "0" "$?"
  assert_eq "la versión se quita" "" "$(dotenv MISE_VERSION)"
  assert_eq "la última línea real sigue intacta" "DOPPLER_TOKEN=" "$(tail -n1 "$SB/repo/.env")"
  assert_lacks "sin errores" "$out" "[error]"
}

run_003() {   # el orden real de una instalación nueva: la 003 antes de la 006
  [[ -f "$ROOT/migrations/003-versiones-fijadas-fuera-del-env.sh" ]] || { echo "falta la migración 003"; return 1; }
  ( cd "$SB/repo" && bash -c 'set -Eeuo pipefail; source "$1"; source "$2"' _ "$SB/repo/setup.sh" \
      "$ROOT/migrations/003-versiones-fijadas-fuera-del-env.sh" ) 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g'
  return "${PIPESTATUS[0]}"
}

t_006_after_003_leaves_no_version_without_its_checksums() {
  # Servidor viejo que aún no había corrido la 003: la 003 conserva la versión distinta (es una elección) y la 006
  # quita el grupo porque no puede saber sus checksums; el resultado tiene que poder construirse.
  mk_sandbox
  printf 'MISE_VERSION=v2099.1.1\n' >> "$SB/repo/.env"
  run_003 >/dev/null; assert_eq "la 003 conserva la versión elegida" "v2099.1.1" "$(dotenv MISE_VERSION)"
  run_006 >/dev/null; assert_eq "código de salida" "0" "$?"
  assert_eq "la 006 quita la versión sin checksums" "" "$(dotenv MISE_VERSION)"
  assert_eq "y no queda ningún checksum suelto" "" "$(dotenv MISE_SHA256_AMD64)$(dotenv MISE_SHA256_ARM64)"
}

t_006_does_not_touch_the_herdr_group_of_003() {
  mk_sandbox
  printf 'HERDR_VERSION=2099.1.1\nHERDR_SHA256_AMD64=%s\nHERDR_SHA256_ARM64=%s\n' "$SHA_A" "$SHA_B" >> "$SB/repo/.env"
  local out; out="$(run_006)"; assert_eq "código de salida" "0" "$?"
  assert_eq "los checksums de Herdr siguen (los lleva la 003)" "2099.1.1|$SHA_A|$SHA_B" \
    "$(dotenv HERDR_VERSION)|$(dotenv HERDR_SHA256_AMD64)|$(dotenv HERDR_SHA256_ARM64)"
  assert_lacks "006 no habla de Herdr" "$out" "HERDR"
}

for t in t_006_drops_a_version_override_without_its_checksums t_006_drops_the_lone_version_override_of_each_tool \
         t_006_keeps_a_complete_group_and_its_two_checksums t_006_removes_the_group_of_the_repository_as_a_unit \
         t_006_drops_a_group_with_only_one_of_its_checksums t_006_drops_checksums_left_without_their_version \
         t_006_leaves_a_dotenv_without_overrides_untouched_and_is_idempotent \
         t_006_survives_a_dotenv_without_a_trailing_newline t_006_after_003_leaves_no_version_without_its_checksums \
         t_006_does_not_touch_the_herdr_group_of_003; do
  run "$t"
done

p="$(wc -l < "$PASSES")"; f="$(wc -l < "$FAILS")"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
