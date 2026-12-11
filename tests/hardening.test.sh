#!/usr/bin/env bash
# =============================================================================
# Pruebas de endurecimiento de los contenedores de docker-compose.yml
# (workspace y sidecar de Tailscale).
#
#   bash tests/hardening.test.sh
#
# Estáticas (sin Docker). El conjunto exacto de capacidades se midió quitando
# una a una con cap_drop: ALL (ver odd/tasks/compose-hardening.md y
# odd/tasks/polish-docs-landing-hardening.md).
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE="$ROOT/docker-compose.yml"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

# Líneas del servicio (sin la cabecera), hasta el siguiente servicio
service_block() { awk -v s="$1" '$0 ~ "^  "s":" {on=1; next} on && /^  [A-Za-z0-9_-]+:/ {exit} on {print}' "$COMPOSE"; }
# Elementos de una lista de claves bajo el servicio (cap_add, cap_drop...), ordenados y en una línea
list_of() { service_block "$1" | awk -v k="$2" '$0 ~ "^    "k":" {on=1; next} on && /^      - / {sub(/^      - /,""); gsub(/["\047 ]/,""); sub(/#.*/,""); print; next} on {exit}' | sort | paste -sd, -; }

WS=ai-workspace
TS=tailscale
REQUIRED_CAPS="AUDIT_WRITE,CHOWN,DAC_OVERRIDE,FOWNER,KILL,SETGID,SETUID,SYS_CHROOT"
# Capacidades medidas para el sidecar (quitando una a una con cap_drop: ALL; ver odd/tasks/polish-docs-landing-hardening.md)
TS_CAPS="NET_ADMIN,NET_RAW"

t_drops_all_capabilities() {
  assert_eq "cap_drop del workspace" "ALL" "$(list_of $WS cap_drop)"
}

t_adds_only_the_measured_capabilities() {
  assert_eq "cap_add del workspace" "$REQUIRED_CAPS" "$(list_of $WS cap_add)"
}

t_sshd_can_open_interactive_sessions() {    # sin estas, sshd cierra la sesión con pty justo tras autenticar
  local caps c; caps=",$(list_of $WS cap_add),"
  for c in AUDIT_WRITE KILL; do
    [[ "$caps" == *",$c,"* ]] && ok || nok "falta $c en cap_add del workspace (audit_session_open / kill de los hijos de sshd)"
  done
}

t_workspace_has_no_dangerous_privileges() {
  local b; b="$(service_block $WS)"
  if grep -qE '^    privileged:[[:space:]]*true' <<< "$b"; then nok "el workspace es privileged"; else ok; fi
  if grep -qE 'NET_ADMIN|SYS_ADMIN|SYS_PTRACE|SYS_MODULE|NET_RAW' <<< "$(list_of $WS cap_add)"; then nok "capacidad peligrosa en el workspace"; else ok; fi
  if grep -qE '^    (pid|ipc|userns_mode):[[:space:]]*"?host' <<< "$b"; then nok "namespace del host compartido"; else ok; fi
}

t_keeps_no_new_privileges() {
  if service_block $WS | grep -q 'no-new-privileges:true'; then ok; else nok "falta no-new-privileges"; fi
}

t_tailscale_drops_all_capabilities() {        # el sidecar es la única puerta de entrada: tampoco hereda las 14 de Docker
  assert_eq "cap_drop del sidecar" "ALL" "$(list_of $TS cap_drop)"
}

t_tailscale_adds_only_the_measured_capabilities() {
  assert_eq "cap_add del sidecar" "$TS_CAPS" "$(list_of $TS cap_add)"
}

t_tailscale_keeps_no_new_privileges() {
  if service_block $TS | grep -q 'no-new-privileges:true'; then ok; else nok "falta no-new-privileges en el sidecar"; fi
}

t_tailscale_has_no_dangerous_privileges() {
  local b; b="$(service_block $TS)"
  if grep -qE '^    privileged:[[:space:]]*true' <<< "$b"; then nok "el sidecar es privileged"; else ok; fi
  if grep -qE 'SYS_ADMIN|SYS_PTRACE|SYS_MODULE|SYS_RAWIO|NET_BIND_SERVICE' <<< "$(list_of $TS cap_add)"; then nok "capacidad de más en el sidecar"; else ok; fi
  if grep -qE '^    (pid|ipc|userns_mode):[[:space:]]*"?host' <<< "$b"; then nok "namespace del host en el sidecar"; else ok; fi
}

t_tailscale_limits_memory_and_pids() {        # como el workspace: topes, no reservas, y ajustables en .env
  local b; b="$(service_block $TS)"
  assert_match "mem_limit del sidecar" "$(awk '/^    mem_limit:/ {print $2; exit}' <<< "$b")" '^\$\{TS_MEM_LIMIT:-[0-9]+[megb]+\}$'
  assert_match "pids_limit del sidecar" "$(awk '/^    pids_limit:/ {print $2; exit}' <<< "$b")" '^\$\{TS_PIDS_LIMIT:-[0-9]+\}$'
}

t_tailscale_keeps_kernel_mode_and_tun() {     # lo que ya funcionaba no cambia con el endurecimiento
  assert_has "TS_USERSPACE del sidecar" "$(service_block $TS)" 'TS_USERSPACE: "false"'
  assert_eq "dispositivo del sidecar" "/dev/net/tun:/dev/net/tun" "$(list_of $TS devices)"
  assert_eq "volumen de estado del sidecar" "ts_state:/var/lib/tailscale" "$(list_of $TS volumes)"
  assert_eq "healthcheck del sidecar" "/healthz" "$(service_block $TS | sed -n 's|.*spider", "http://127.0.0.1:9002\(/healthz\).*|\1|p')"
}

t_docs_recommend_a_one_off_key() {            # reusable ya no: una clave de un solo uso y de vida corta basta
  local readme conf; readme="$(cat "$ROOT/README.md")"; conf="$(cat "$ROOT/docs/configuracion.md")"
  assert_lacks "README: ya no recomienda una clave reusable" "$readme" 'Reusable:** sí'
  assert_has "README: clave de un solo uso" "$readme" "Un solo uso"
  assert_has "README: avisa de docker inspect" "$readme" "docker inspect"
  assert_has "configuracion.md: clave de un solo uso" "$conf" "de un solo uso"
  assert_has "configuracion.md: cómo quitarla del contenedor" "$conf" "up -d --force-recreate"
}

t_docs_inspect_check_ignores_an_empty_key() {   # compose declara siempre TS_AUTHKEY (vacía): hay que buscar un valor
  assert_has "compose declara TS_AUTHKEY siempre" "$(service_block $TS)" 'TS_AUTHKEY: ${TS_AUTHKEY:-}'
  assert_has "configuracion.md: la comprobación busca un valor" "$(cat "$ROOT/docs/configuracion.md")" "grep -E '^TS_AUTHKEY=.+'"
}

t_docs_ts_image_tag_default_matches_compose() {
  local pin; pin="$(sed -n 's|.*tailscale/tailscale:\${TS_IMAGE_TAG:-\([^}]*\)}.*|\1|p' "$COMPOSE")"
  [[ -n "$pin" ]] && ok || nok "no encontré el valor por defecto de TS_IMAGE_TAG en el compose"
  assert_has "configuracion.md: TS_IMAGE_TAG por defecto" "$(grep '^| `TS_IMAGE_TAG`' "$ROOT/docs/configuracion.md")" "| \`$pin\` |"
}

t_sshd_allows_only_local_forwarding() {      # ssh -L (OAuth) sí; agente, -R, sockets y túneles no
  local conf="$ROOT/config/sshd-ai-workspace.conf" k got
  for k in "AllowAgentForwarding no" "AllowTcpForwarding local" "AllowStreamLocalForwarding no" "PermitTunnel no"; do
    got="$(grep -iE "^[[:space:]]*${k%% *}[[:space:]]" "$conf" | tr -s ' \t' ' ' | sed 's/^ //')"
    assert_eq "sshd: ${k%% *}" "$k" "$got"
  done
}

t_sshd_reads_keys_only_from_the_root_store() {   # S1: "ai" no puede darse acceso escribiendo en ~/.ssh
  local conf="$ROOT/config/sshd-ai-workspace.conf"
  assert_eq "sshd: AuthorizedKeysFile" "AuthorizedKeysFile /etc/ssh/authorized_keys/%u" \
    "$(grep -iE '^[[:space:]]*AuthorizedKeysFile[[:space:]]' "$conf" | tr -s ' \t' ' ' | sed 's/^ //')"
  assert_has "el almacén persiste en un volumen" "$(list_of $WS volumes)" "ssh_authorized_keys:/etc/ssh/authorized_keys"
  assert_eq "nombre del volumen" 'name: ${AIWS_VOL_PREFIX:-ai}_ssh_authorized_keys' \
    "$(awk '/^  ssh_authorized_keys:/ {on=1; next} on {sub(/^ +/,""); sub(/ +#.*/,""); print; exit}' "$COMPOSE")"
}

t_every_service_limits_its_logs() {           # json-file 10m x3 (ancla x-logging)
  local anchor s
  anchor="$(awk '/^x-logging: &logging/ {on=1; next} on && /^[^ ]/ {exit} on && NF {gsub(/["\047 ]/,""); print}' "$COMPOSE" | paste -sd, -)"
  assert_eq "ancla x-logging" "driver:json-file,options:,max-size:10m,max-file:3" "$anchor"
  for s in $(awk '/^services:/ {on=1; next} on && /^[^ #]/ {exit} on && /^  [A-Za-z0-9_-]+:/ {sub(/:.*/,""); sub(/^  /,""); print}' "$COMPOSE"); do
    if service_block "$s" | grep -qE '^    logging:[[:space:]]*\*logging'; then ok; else nok "el servicio $s no limita sus logs"; fi
  done
}

t_workspace_has_stop_grace_period() {         # tiempo para que el entrypoint detenga devdb antes que sshd
  assert_eq "stop_grace_period del workspace" "30s" "$(service_block $WS | awk '/^    stop_grace_period:/ {print $2}')"
}

for t in t_drops_all_capabilities t_adds_only_the_measured_capabilities t_sshd_can_open_interactive_sessions \
         t_workspace_has_no_dangerous_privileges \
         t_keeps_no_new_privileges t_sshd_allows_only_local_forwarding t_sshd_reads_keys_only_from_the_root_store \
         t_every_service_limits_its_logs t_workspace_has_stop_grace_period \
         t_tailscale_drops_all_capabilities t_tailscale_adds_only_the_measured_capabilities \
         t_tailscale_keeps_no_new_privileges t_tailscale_has_no_dangerous_privileges \
         t_tailscale_limits_memory_and_pids t_tailscale_keeps_kernel_mode_and_tun \
         t_docs_recommend_a_one_off_key t_docs_inspect_check_ignores_an_empty_key t_docs_ts_image_tag_default_matches_compose; do
  run "$t"
done

p="$(wc -l < "$PASSES")"; f="$(wc -l < "$FAILS")"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
