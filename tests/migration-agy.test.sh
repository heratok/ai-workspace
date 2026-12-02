#!/usr/bin/env bash
# =============================================================================
# Pruebas de la migración 005 (agy deja de venir en la imagen por defecto).
#
#   bash tests/migration-agy.test.sh
#
# Old .env files carry INSTALL_AGY=true copied from env.example. With the new default (false) that line would
# count as custom configuration and setup.sh would build the image on the server instead of pulling the
# published one. The migration drops it and, when the workspace already used agy, installs agy in the user's
# ~/.local/bin (ai_home volume) so it survives the new image.
# Sin Docker real: un "docker" falso registra cada llamada y simula el contenedor.
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MIG="$ROOT/migrations/005-agy-opcional.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

# Fake docker. FAKE_RUNNING=1: the container runs. FAKE_AGY_DATA=1: ~/.gemini/antigravity-cli exists.
# FAKE_AGY_USER_COPY=1: ~/.local/bin/agy already exists. FAKE_INSTALL_RC: exit code of the installer.
mk_sandbox() {
  SB="$(mktemp -d "$TMP/sb.XXXXXX")"
  mkdir -p "$SB/home" "$SB/bin" "$SB/repo"
  : > "$SB/calls.log"
  cat > "$SB/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_CALLS"
[[ "${1:-}" == exec ]] || exit 0
[[ "${FAKE_RUNNING:-0}" == 1 ]] || { echo "Error: container is not running" >&2; exit 1; }
cmd="${*: -1}"
case "$cmd" in
  *"test -d ~/.gemini/antigravity-cli"*) [[ "${FAKE_AGY_DATA:-0}" == 1 ]] ;;
  *"test -x ~/.local/bin/agy"*)          [[ "${FAKE_AGY_USER_COPY:-0}" == 1 ]] ;;
  *antigravity.google/cli/install.sh*)   exit "${FAKE_INSTALL_RC:-0}" ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$SB/bin/docker"
  cp -r "$ROOT/setup.sh" "$ROOT/lib" "$ROOT/env.example" "$SB/repo/"
  cp "$SB/repo/env.example" "$SB/repo/.env"
  unset XDG_DATA_HOME FAKE_RUNNING FAKE_AGY_DATA FAKE_AGY_USER_COPY FAKE_INSTALL_RC
  export HOME="$SB/home" FAKE_CALLS="$SB/calls.log" PATH="$SB/bin:$PATH"
}
old_env() { sed -i 's/^INSTALL_AGY=.*/INSTALL_AGY=true/' "$SB/repo/.env"; grep -q '^INSTALL_AGY=true' "$SB/repo/.env" || echo INSTALL_AGY=true >> "$SB/repo/.env"; }
run_005() {   # como run_migrations: subproceso con las funciones de setup.sh cargadas
  [[ -f "$MIG" ]] || { echo "falta $MIG"; return 1; }
  ( cd "$SB/repo" && bash -c 'set -Eeuo pipefail; source "$1"; source "$2"' _ "$SB/repo/setup.sh" "$MIG" ) 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g'
  return "${PIPESTATUS[0]}"
}
agy_line() { grep '^INSTALL_AGY=' "$SB/repo/.env" || true; }
installs() { grep -c 'antigravity.google/cli/install.sh' "$SB/calls.log"; }

t_new_env_from_env_example_is_untouched() {   # env.example ya trae el nuevo defecto
  mk_sandbox
  assert_eq "env.example deja agy apagado" "INSTALL_AGY=false" "$(agy_line)"
  run_005 >/dev/null; assert_eq "sale bien" 0 "$?"
  assert_eq "no toca el .env" "INSTALL_AGY=false" "$(agy_line)"
  assert_eq "no llama a docker" "" "$(cat "$SB/calls.log")"
}

t_drops_the_old_default_so_the_published_image_keeps_being_used() {
  mk_sandbox; old_env
  local out; out="$(run_005)"; assert_eq "sale bien" 0 "$?"
  assert_eq "quita INSTALL_AGY=true" "" "$(agy_line)"
  assert_has "explica el cambio" "$out" "INSTALL_AGY=true"
  assert_has "da el comando para instalarlo adentro" "$out" "curl -fsSL https://antigravity.google/cli/install.sh | bash"
}

t_workspace_that_used_agy_gets_a_user_copy() {   # el servidor de prueba tenía sesión y conversaciones de agy
  mk_sandbox; old_env; export FAKE_RUNNING=1 FAKE_AGY_DATA=1
  local out; out="$(run_005)"; assert_eq "sale bien" 0 "$?"
  assert_eq "instala agy una vez" 1 "$(installs)"
  grep -q '^exec -u ai ' "$SB/calls.log" && ok || nok "debe instalar como ai, no como root: $(cat "$SB/calls.log")"
  assert_has "lo informa" "$out" "agy instalado en ~/.local/bin"
}

t_workspace_without_agy_data_is_not_installed() {
  mk_sandbox; old_env; export FAKE_RUNNING=1
  run_005 >/dev/null
  assert_eq "no instala" 0 "$(installs)"
}

t_existing_user_copy_is_not_reinstalled() {
  mk_sandbox; old_env; export FAKE_RUNNING=1 FAKE_AGY_DATA=1 FAKE_AGY_USER_COPY=1
  run_005 >/dev/null
  assert_eq "no reinstala" 0 "$(installs)"
}

t_install_failure_only_warns() {   # sin red: la migración no debe frenar el update
  mk_sandbox; old_env; export FAKE_RUNNING=1 FAKE_AGY_DATA=1 FAKE_INSTALL_RC=1
  local out; out="$(run_005)"; assert_eq "sale bien igual" 0 "$?"
  assert_eq "quita INSTALL_AGY=true igual" "" "$(agy_line)"
  assert_has "avisa con el comando" "$out" "No pude instalar agy"
}

t_stopped_container_only_prints_the_command() {
  mk_sandbox; old_env
  local out; out="$(run_005)"; assert_eq "sale bien" 0 "$?"
  assert_eq "no instala" 0 "$(installs)"
  assert_has "da el comando" "$out" "antigravity.google/cli/install.sh"
}

t_explicit_false_and_custom_values_are_kept() {
  mk_sandbox
  run_005 >/dev/null
  assert_eq "false se conserva" "INSTALL_AGY=false" "$(agy_line)"
}

t_is_idempotent() {
  mk_sandbox; old_env; export FAKE_RUNNING=1 FAKE_AGY_DATA=1
  run_005 >/dev/null; local once; once="$(cat "$SB/repo/.env")"
  run_005 >/dev/null
  assert_eq ".env igual" "$once" "$(cat "$SB/repo/.env")"
  assert_eq "instaló una sola vez" 1 "$(installs)"
}

for t in t_new_env_from_env_example_is_untouched t_drops_the_old_default_so_the_published_image_keeps_being_used \
         t_workspace_that_used_agy_gets_a_user_copy t_workspace_without_agy_data_is_not_installed \
         t_existing_user_copy_is_not_reinstalled t_install_failure_only_warns t_stopped_container_only_prints_the_command \
         t_explicit_false_and_custom_values_are_kept t_is_idempotent; do
  run "$t"
done

p="$(wc -l < "$PASSES" | tr -d ' ')"; f="$(wc -l < "$FAILS" | tr -d ' ')"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
