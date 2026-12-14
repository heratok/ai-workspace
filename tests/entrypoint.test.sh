#!/usr/bin/env bash
# =============================================================================
# Pruebas del entrypoint y de la configuración de sshd en un contenedor REAL.
#
#   AIWS_TEST_IMAGE=ai-workspace:ci bash tests/entrypoint.test.sh
#
# Monta entrypoint.sh y config/sshd-ai-workspace.conf del repo sobre la imagen (así prueba el
# código actual sin reconstruir) y corre con las mismas capacidades que docker-compose.yml.
# Solo crea contenedores y volúmenes "aiws-ept-<pid>-*", y los borra al terminar.
# Sin Docker o sin la imagen se omite; con AIWS_TEST_REQUIRE=1 (CI) eso es un fallo.
# =============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="${AIWS_TEST_IMAGE:-ai-workspace:latest}"
P="aiws-ept-$$"
TMP="$(mktemp -d)"
cleanup() {
  docker ps -aq --filter "name=^$P-" | xargs -r docker rm -f >/dev/null 2>&1 || true
  docker volume ls -q --filter "name=^$P-" | xargs -r docker volume rm >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT
# shellcheck source=tests/helpers/asserts.sh
source "$ROOT/tests/helpers/asserts.sh"

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  if [[ "${AIWS_TEST_REQUIRE:-}" == 1 ]]; then echo "FALTA la imagen $IMAGE (AIWS_TEST_REQUIRE=1)" >&2; exit 1; fi
  echo "Se omite: no hay Docker o no existe la imagen $IMAGE (AIWS_TEST_IMAGE=...)"; exit 0
fi

# Mismas capacidades y opciones que el servicio ai-workspace de docker-compose.yml
CAPS=(--cap-drop ALL --cap-add AUDIT_WRITE --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --cap-add KILL --cap-add SETGID --cap-add SETUID --cap-add SYS_CHROOT)

# start_ws <nombre> [opciones extra de docker run]: contenedor con volúmenes propios y el código del repo
# montado encima de la imagen
start_ws() {
  local name="$1"; shift
  docker run -d --name "$P-$name" --init "${CAPS[@]}" --security-opt no-new-privileges:true "$@" \
    -v "$P-$name-home:/home/ai" -v "$P-$name-ws:/workspace" -v "$P-$name-keys:/etc/ssh/host_keys" \
    -v "$P-$name-authkeys:/etc/ssh/authorized_keys" \
    -v "$ROOT/entrypoint.sh:/usr/local/bin/entrypoint.sh:ro" \
    -v "$ROOT/config/ws-doctor:/usr/local/bin/ws-doctor:ro" \
    -v "$ROOT/config/autostart.sh:/etc/ai-workspace/autostart.sh:ro" \
    -v "$ROOT/config/ws-tools:/usr/local/bin/ws-tools:ro" \
    -v "$ROOT/config/sshd-ai-workspace.conf:/etc/ssh/sshd_config.d/10-ai-workspace.conf:ro" \
    "$IMAGE" >/dev/null
}

# wait_ready <nombre>: espera a "sshd listo" del arranque actual (o a que el contenedor muera)
wait_ready() {
  local i n="${2:-1}"
  for ((i = 0; i < 60; i++)); do
    (( $(docker logs "$P-$1" 2>&1 | grep -c 'sshd listo') >= n )) && return 0
    [[ "$(docker inspect -f '{{.State.Running}}' "$P-$1" 2>/dev/null)" == true ]] || break
    sleep 1
  done
  docker logs "$P-$1" >&2 2>&1; return 1
}

as_ai()   { docker exec -u ai "$P-$1" sh -c "$2"; }
owner()   { docker exec "$P-$1" stat -c %U "$2" 2>/dev/null || echo "(no existe)"; }

t_fresh_home_gets_install_dirs_owned_by_ai() {
  start_ws fresh; wait_ready fresh || { nok "el contenedor no arrancó"; return 0; }
  local d
  for d in .ssh .local/bin .npm-global/bin .cache .config; do
    assert_eq "dueño de ~/$d" ai "$(owner fresh "/home/ai/$d")"
  done
  assert_eq "permisos de ~/.ssh" 700 "$(docker exec "$P-fresh" stat -c %a /home/ai/.ssh)"
}

t_planted_symlinks_are_not_followed_by_root() {
  start_ws evil; wait_ready evil || { nok "el contenedor no arrancó"; return 0; }
  # Lo que haría un agente comprometido entre dos arranques
  as_ai evil 'cd ~ && rm -rf .cache .config .npm-global && ln -s /usr/local/bin .cache \
    && ln -s /etc/ssh/sshd_config.d .config && ln -s /usr/local/lib .npm-global \
    && ln -sf /etc/shadow .ssh/authorized_keys'
  docker restart "$P-evil" >/dev/null
  wait_ready evil 2 || { nok "el contenedor no volvió a arrancar"; return 0; }
  assert_eq "/usr/local/bin sigue de root" root "$(owner evil /usr/local/bin)"
  assert_eq "/etc/ssh/sshd_config.d sigue de root" root "$(owner evil /etc/ssh/sshd_config.d)"
  assert_eq "/etc/shadow sigue de root" root "$(owner evil /etc/shadow)"
  assert_eq "no crea /usr/local/lib/bin" "(no existe)" "$(owner evil /usr/local/lib/bin)"
  assert_has "avisa del enlace" "$(docker logs "$P-evil" 2>&1)" "enlace simbólico"
}

t_regular_file_ssh_does_not_block_boot() {   # ~/.ssh que es un archivo (no carpeta): el contenedor arranca igual
  start_ws sshfile; wait_ready sshfile || { nok "el contenedor no arrancó"; return 0; }
  as_ai sshfile 'rm -rf ~/.ssh && printf "no soy una carpeta\n" > ~/.ssh && chmod 600 ~/.ssh'
  restart_ws sshfile || { nok "el contenedor no volvió a arrancar con ~/.ssh como archivo"; return 0; }
  ok
  assert_has "avisa del archivo" "$(docker logs "$P-sshfile" 2>&1)" "no es una carpeta"
  assert_eq "root no lo borra ni lo pisa" "no soy una carpeta" "$(as_ai sshfile 'cat /home/ai/.ssh')"
  assert_eq "sigue siendo del usuario" ai "$(owner sshfile /home/ai/.ssh)"
  assert_eq "root no cambia sus permisos" 600 "$(docker exec "$P-sshfile" stat -c %a /home/ai/.ssh)"
}

t_sshd_forwarding_is_restricted() {
  start_ws sshd; wait_ready sshd || { nok "el contenedor no arrancó"; return 0; }
  local cfg k; cfg="$(docker exec "$P-sshd" /usr/sbin/sshd -T 2>/dev/null)"
  for k in allowagentforwarding allowtcpforwarding allowstreamlocalforwarding permittunnel; do
    printf '%s: %s\n' "$k" "$(grep -m1 "^$k " <<< "$cfg" | cut -d' ' -f2)"
  done > "$TMP/fwd"
  assert_eq "reenvíos de sshd" "allowagentforwarding: no
allowtcpforwarding: local
allowstreamlocalforwarding: no
permittunnel: no" "$(cat "$TMP/fwd")"
}

# ---------------------------------------------------------------- S1: almacén de claves de root
STORE=/etc/ssh/authorized_keys
store_of() { docker exec "$P-$1" cat "$STORE/ai" 2>/dev/null || echo "(no existe)"; }
# new_key <nombre> <ruta> [usuario]: par de claves sin frase en el contenedor; imprime la pública
new_key() {
  docker exec -u "${3:-root}" "$P-$1" sh -c "ssh-keygen -q -t ed25519 -N '' -C test -f $2 && cat $2.pub"
}
# can_login <nombre> <clave privada>: ¿sshd acepta esa clave para ai? (cliente root dentro del contenedor)
can_login() {
  docker exec "$P-$1" ssh -i "$2" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    -o IdentitiesOnly=yes -o ConnectTimeout=5 ai@127.0.0.1 'echo dentro' 2>/dev/null
}
# put_legacy <nombre> <contenido>: el usuario deja ~/.ssh/authorized_keys y se borra el archivo del almacén
# (una instalación anterior a S1: el almacén aún no existe)
put_legacy() {
  docker exec -i -u ai "$P-$1" sh -c 'cat > ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys' <<< "$2"
  docker exec "$P-$1" rm -f "$STORE/ai"
}

t_sshd_reads_keys_only_from_the_root_store() {
  start_ws store; wait_ready store || { nok "el contenedor no arrancó"; return 0; }
  assert_eq "sshd -T" "authorizedkeysfile /etc/ssh/authorized_keys/%u" \
    "$(docker exec "$P-store" /usr/sbin/sshd -T 2>/dev/null | grep -m1 '^authorizedkeysfile ')"
  assert_eq "carpeta root:root 755" "root:root 755" "$(docker exec "$P-store" stat -c '%U:%G %a' "$STORE")"
  assert_eq "archivo vacío de root, 644" "root:root 644 0" "$(docker exec "$P-store" stat -c '%U:%G %a %s' "$STORE/ai")"
  if as_ai store "echo x >> $STORE/ai" 2>/dev/null; then nok "ai pudo escribir el almacén"; else ok; fi
}

t_login_uses_the_store_and_ignores_keys_added_by_ai() {
  start_ws login; wait_ready login || { nok "el contenedor no arrancó"; return 0; }
  local pub; pub="$(new_key login /root/admin)"
  docker exec -i "$P-login" sh -c "cat >> $STORE/ai" <<< "$pub"
  assert_eq "entra con la clave del almacén" dentro "$(can_login login /root/admin)"
  # Lo que haría un agente: generar su clave y autorizarla en ~/.ssh
  as_ai login 'ssh-keygen -q -t ed25519 -N "" -f ~/agente && cat ~/agente.pub >> ~/.ssh/authorized_keys' >/dev/null
  docker exec "$P-login" cp /home/ai/agente /root/agente
  assert_eq "la clave que se puso ai no entra" "" "$(can_login login /root/agente)"
  restart_ws login || { nok "no rearrancó"; return 0; }
  assert_eq "tras reiniciar tampoco (no se importa)" "" "$(can_login login /root/agente)"
  assert_eq "el almacén no cambió" "$pub" "$(store_of login)"
  # Recrear el contenedor (update/upgrade) conserva el almacén: vive en un volumen
  docker rm -f "$P-login" >/dev/null; start_ws login; wait_ready login || { nok "no volvió a arrancar"; return 0; }
  assert_eq "el almacén sobrevive a recrear el contenedor" "$pub" "$(store_of login)"
}

t_legacy_keys_are_imported_once() {   # migración: sin archivo en el almacén, se importan las claves válidas de ~/.ssh
  start_ws legacy; wait_ready legacy || { nok "el contenedor no arrancó"; return 0; }
  local k1 k2; k1="$(new_key legacy /tmp/k1)"; k2="$(new_key legacy /tmp/k2)"
  put_legacy legacy "# comentario
$k1
ssh-ed25519 AAAAroto
basura"
  restart_ws legacy || { nok "no rearrancó"; return 0; }
  assert_eq "importa solo la clave válida" "$k1" "$(store_of legacy)"
  assert_eq "de root, 644" "root:root 644" "$(docker exec "$P-legacy" stat -c '%U:%G %a' "$STORE/ai")"
  assert_has "lo anuncia" "$(docker logs "$P-legacy" 2>&1)" "importada"
  as_ai legacy "echo '$k2' >> ~/.ssh/authorized_keys"
  docker restart "$P-legacy" >/dev/null; wait_ready legacy 3 || { nok "no rearrancó"; return 0; }
  assert_eq "una sola vez: lo agregado después no se importa" "$k1" "$(store_of legacy)"
  assert_eq "el archivo legado de .ssh no se toca" ai "$(owner legacy /home/ai/.ssh/authorized_keys)"
}

t_existing_empty_store_is_not_overwritten() {
  start_ws empty; wait_ready empty || { nok "el contenedor no arrancó"; return 0; }
  assert_eq "arranque nuevo: almacén vacío" "" "$(store_of empty)"
  as_ai empty "echo '$(new_key empty /tmp/k1)' > ~/.ssh/authorized_keys"
  restart_ws empty || { nok "no rearrancó"; return 0; }
  assert_eq "sigue vacío" "" "$(store_of empty)"
}

t_symlinked_legacy_file_is_not_imported() {   # root no sigue enlaces del home
  start_ws legacylink; wait_ready legacylink || { nok "el contenedor no arrancó"; return 0; }
  local k1; k1="$(new_key legacylink /home/ai/otra ai)"
  put_legacy legacylink ""
  as_ai legacylink 'rm -f ~/.ssh/authorized_keys && ln -s ~/otra.pub ~/.ssh/authorized_keys'
  restart_ws legacylink || { nok "no rearrancó"; return 0; }
  assert_eq "no importa a través del enlace" "" "$(store_of legacylink)"
  assert_has "avisa del enlace" "$(docker logs "$P-legacylink" 2>&1)" "enlace simbólico"
  [[ -n "$k1" ]] && ok || nok "no se generó la clave de prueba"
}

t_doctor_reports_the_store() {
  start_ws doc; wait_ready doc || { nok "el contenedor no arrancó"; return 0; }
  local out; out="$(docker exec -u ai "$P-doc" ws-doctor 2>&1)"
  assert_has "sin claves: cómo agregarlas" "$out" "setup.sh add-key"
  docker exec -i "$P-doc" sh -c "cat >> $STORE/ai" <<< "$(new_key doc /root/admin)"
  out="$(docker exec -u ai "$P-doc" ws-doctor 2>&1)"
  assert_has "con claves: dónde están" "$out" "1 clave(s) en $STORE/ai"
}

t_stop_shuts_down_devdb_cleanly() {          # docker stop: PostgreSQL y Redis se apagan antes que sshd, sin SIGKILL
  start_ws db; wait_ready db || { nok "el contenedor no arrancó"; return 0; }
  # La imagen no trae servidores: devdb los descarga (requiere red)
  as_ai db 'devdb install postgres 17 && devdb install redis && devdb start all' >/dev/null 2>&1 \
    || { nok "devdb no pudo instalar o iniciar PostgreSQL y Redis"; return 0; }
  docker stop -t 30 "$P-db" >/dev/null
  local code; code="$(docker inspect -f '{{.State.ExitCode}}' "$P-db")"
  if [[ "$code" == 137 ]]; then nok "el contenedor murió por SIGKILL (137)"; else ok; fi
  # docker cp lee del contenedor detenido
  local d=/home/ai/.local/share/devdb
  assert_has "PostgreSQL se apagó limpio" "$(docker cp "$P-db:$d/postgres.log" - 2>/dev/null | tar -xO)" "database system is shut down"
  assert_has "Redis se apagó limpio" "$(docker cp "$P-db:$d/redis.log" - 2>/dev/null | tar -xO)" "ready to exit"
}

t_sshd_death_shuts_down_devdb() {   # si sshd muere solo, las bases locales se paran limpias antes de salir
  start_ws sshdgone -e HERDR_AUTOSTART=false; wait_ready sshdgone || { nok "el contenedor no arrancó"; return 0; }
  as_ai sshdgone 'devdb install postgres 17 && devdb start postgres' >/dev/null 2>&1 \
    || { nok "devdb no pudo instalar o iniciar PostgreSQL"; return 0; }
  docker exec "$P-sshdgone" pkill -TERM -x sshd >/dev/null 2>&1 || nok "no se pudo terminar sshd"
  local i
  for ((i = 0; i < 60; i++)); do
    [[ "$(docker inspect -f '{{.State.Running}}' "$P-sshdgone" 2>/dev/null)" == false ]] && break
    sleep 1
  done
  assert_eq "el contenedor termina solo" false "$(docker inspect -f '{{.State.Running}}' "$P-sshdgone" 2>/dev/null)"
  assert_has "para lo demás" "$(docker logs "$P-sshdgone" 2>&1)" "Deteniendo bases de datos locales"
  assert_has "PostgreSQL se apagó limpio" "$(docker cp "$P-sshdgone:/home/ai/.local/share/devdb/postgres.log" - 2>/dev/null | tar -xO)" \
    "database system is shut down"
}

t_stop_during_a_slow_autostart_shuts_down_devdb() {   # TERM antes de la vieja trampa: las bases se paran limpias igual
  start_ws slowstop -e HERDR_AUTOSTART=false; wait_ready slowstop || { nok "el contenedor no arrancó"; return 0; }
  as_ai slowstop 'devdb install postgres 17 && devdb enable postgres' >/dev/null 2>&1 \
    || { nok "devdb no pudo instalar PostgreSQL"; return 0; }
  # Un start lento (~10 s) que marca cuándo empezó: docker stop llega mientras corre
  docker exec -i -u ai "$P-slowstop" sh -c 'mkdir -p ~/.config/ai-workspace/autostart.d \
    && cat > ~/.config/ai-workspace/autostart.d/10-slow \
    && chmod 755 ~/.config/ai-workspace/autostart.d/10-slow' <<'EOF'
#!/bin/sh
if [ "$1" = start ]; then
  touch /home/ai/autostart-slow
  sleep 10
fi
EOF
  docker restart "$P-slowstop" >/dev/null
  local i
  for ((i = 0; i < 120; i++)); do
    as_ai slowstop 'test -f /home/ai/autostart-slow' >/dev/null 2>&1 && break
    sleep 0.5
  done
  docker stop -t 30 "$P-slowstop" >/dev/null
  local code; code="$(docker inspect -f '{{.State.ExitCode}}' "$P-slowstop")"
  if [[ "$code" == 137 ]]; then nok "el contenedor murió por SIGKILL (137)"; else ok; fi
  assert_has "PostgreSQL se apagó limpio" "$(docker cp "$P-slowstop:/home/ai/.local/share/devdb/postgres.log" - 2>/dev/null | tar -xO)" \
    "database system is shut down"
}

herdr_status() { as_ai "$1" 'herdr status server 2>&1' | sed -n 's/^status: //p'; }
wait_herdr() {   # wait_herdr <nombre>: hasta 20 s a que el servidor de Herdr responda
  local i s=""
  for ((i = 0; i < 20; i++)); do s="$(herdr_status "$1")"; [[ "$s" == running ]] && break; sleep 1; done
  echo "$s"
}

t_herdr_server_starts_with_the_container() {   # Ovis y los clientes de Herdr necesitan el servidor sin abrir una sesión SSH
  start_ws herdr; wait_ready herdr || { nok "el contenedor no arrancó"; return 0; }
  assert_eq "servidor de Herdr" running "$(wait_herdr herdr)"
  assert_eq "corre como ai" ai "$(docker exec "$P-herdr" ps -o user= -C herdr | sort -u | tr -d ' ')"
  docker stop -t 30 "$P-herdr" >/dev/null
  local code; code="$(docker inspect -f '{{.State.ExitCode}}' "$P-herdr")"
  if [[ "$code" == 137 ]]; then nok "el contenedor murió por SIGKILL (137)"; else ok; fi
  assert_has "se detiene al apagar" "$(docker logs "$P-herdr" 2>&1)" "Deteniendo Herdr"
}

t_herdr_autostart_can_be_disabled() {   # HERDR_AUTOSTART=false en el .env
  start_ws noherdr -e HERDR_AUTOSTART=false; wait_ready noherdr || { nok "el contenedor no arrancó"; return 0; }
  sleep 3
  assert_lacks "sin servidor de Herdr" "$(docker exec "$P-noherdr" ps -eo comm=)" "herdr"
}

ver_of() { as_ai "$1" "\"\$HOME/.local/bin/$2\" --version 2>/dev/null | head -n1"; }
# put_tool <nombre> <herramienta> <script>: reemplaza la copia del usuario (archivo nuevo + mv: un binario en uso
# no se puede sobrescribir) y comprueba que quedó, para que la prueba no pase sin haber plantado nada
put_tool() {
  docker exec -i -u ai "$P-$1" sh -c "cat > ~/.local/bin/.$2.t && chmod 755 ~/.local/bin/.$2.t && mv -f ~/.local/bin/.$2.t ~/.local/bin/$2" <<< "$3" \
    || nok "no se pudo plantar ~/.local/bin/$2"
}
fake_tool() { put_tool "$1" "$2" "$(printf '#!/bin/sh\necho "%s %s"' "$2" "$3")"; assert_eq "plantado $2 $3" "$2 $3" "$(ver_of "$1" "$2")"; }
restart_ws() { docker restart "$P-$1" >/dev/null; wait_ready "$1" 2; }

t_self_updating_tools_get_a_user_copy() {   # gentle-ai upgrade / herdr update reescriben su binario: en /usr/local/bin no pueden
  start_ws tools; wait_ready tools || { nok "el contenedor no arrancó"; return 0; }
  local t
  for t in gentle-ai herdr; do
    assert_eq "$t: misma versión que la imagen" "$(docker exec "$P-tools" "/usr/local/bin/$t" --version | head -n1)" "$(ver_of tools "$t")"
    assert_eq "$t: del usuario" ai "$(owner tools "/home/ai/.local/bin/$t")"
    assert_eq "$t: el usuario lo puede reemplazar" yes "$(as_ai tools "test -w ~/.local/bin && echo yes")"
    assert_eq "$t: es el que se ejecuta" "/home/ai/.local/bin/$t" "$(docker exec -u ai "$P-tools" zsh -lc "command -v $t")"
  done
}

t_user_tool_copy_is_kept_unless_the_image_is_newer() {   # lo que actualizó el usuario no se pisa; una imagen más nueva sí lo reemplaza
  start_ws keep; wait_ready keep || { nok "el contenedor no arrancó"; return 0; }
  fake_tool keep gentle-ai 99.0.0
  fake_tool keep herdr 0.0.1
  restart_ws keep || { nok "no rearrancó"; return 0; }
  assert_eq "gentle-ai más nuevo del usuario se conserva" "gentle-ai 99.0.0" "$(ver_of keep gentle-ai)"
  assert_eq "herdr viejo del usuario se reemplaza" "$(docker exec "$P-keep" /usr/local/bin/herdr --version | head -n1)" "$(ver_of keep herdr)"
  assert_eq "sin temporales huérfanos" "" "$(as_ai keep 'ls -a ~/.local/bin | grep -E "\.new\." || true')"
}

t_user_tool_versions_compare_prereleases_and_unreadable_copies() {   # 0.9.4-rc.1 < 0.9.4; una versión ilegible no se pisa
  start_ws ver -e HERDR_AUTOSTART=false; wait_ready ver || { nok "el contenedor no arrancó"; return 0; }
  local img; img="$(docker exec "$P-ver" /usr/local/bin/herdr --version | head -n1 | grep -oE '[0-9]+(\.[0-9]+)+')"
  fake_tool ver herdr "$img-rc.1"
  put_tool ver gentle-ai "$(printf '#!/bin/sh\necho "sin version"')"
  restart_ws ver || { nok "no rearrancó"; return 0; }
  assert_eq "una prerelease de la misma versión se reemplaza por la final" "herdr $img" "$(ver_of ver herdr)"
  assert_eq "una copia sin versión legible se conserva" "sin version" "$(ver_of ver gentle-ai)"
}

t_broken_user_tool_copy_cannot_block_boot() {   # una copia que se cuelga, ignora TERM y deja stdout abierto
  start_ws hang -e HERDR_AUTOSTART=false; wait_ready hang || { nok "el contenedor no arrancó"; return 0; }
  put_tool hang gentle-ai "$(printf '#!/bin/bash\nid -u >> /tmp/who-ran-tool\ntrap "" TERM\n(setsid sleep 600 &)\nsleep 600')"
  restart_ws hang || { nok "el arranque se colgó por la copia del usuario"; return 0; }
  ok
  assert_eq "la copia del usuario corrió como ai" 1000 "$(docker exec "$P-hang" sort -u /tmp/who-ran-tool 2>/dev/null | tr '\n' ' ' | xargs)"
}

t_autostart_survives_restart_and_stops_cleanly() {   # un loop del usuario vuelve solo tras reiniciar el contenedor
  start_ws auto -e HERDR_AUTOSTART=false; wait_ready auto || { nok "el contenedor no arrancó"; return 0; }
  # Un "loop" típico: start lo deja en segundo plano con setsid; stop lo mata. Anota quién lo ejecutó.
  docker exec -i -u ai "$P-auto" sh -c 'mkdir -p ~/.config/ai-workspace/autostart.d \
    && cat > ~/.config/ai-workspace/autostart.d/10-loop && chmod 755 ~/.config/ai-workspace/autostart.d/10-loop' <<'EOF'
#!/usr/bin/env bash
echo "$1 $(id -un)" >> /tmp/loop-calls
case "$1" in
  start) setsid sleep 600 </dev/null >/dev/null 2>&1 & echo $! > /tmp/loop.pid ;;
  stop)  kill "$(cat /tmp/loop.pid)" 2>/dev/null; echo "stopped" >> ~/loop-stopped ;;
esac
EOF
  restart_ws auto || { nok "no rearrancó"; return 0; }
  assert_has "start como ai tras reiniciar" "$(docker exec "$P-auto" cat /tmp/loop-calls 2>/dev/null)" "start ai"
  assert_eq "el loop sigue vivo después del arranque" yes \
    "$(docker exec "$P-auto" sh -c 'kill -0 "$(cat /tmp/loop.pid)" 2>/dev/null && echo yes')"
  assert_has "log del entrypoint" "$(docker logs "$P-auto" 2>&1)" "10-loop start: ok"
  docker stop -t 30 "$P-auto" >/dev/null
  local code; code="$(docker inspect -f '{{.State.ExitCode}}' "$P-auto")"
  if [[ "$code" == 137 ]]; then nok "el contenedor murió por SIGKILL (137)"; else ok; fi
  assert_has "stop al apagar" "$(docker cp "$P-auto:/home/ai/loop-stopped" - 2>/dev/null | tar -xO)" "stopped"
}

t_broken_autostart_script_cannot_block_boot() {   # se cuelga e ignora TERM: el contenedor arranca igual
  start_ws autohang -e HERDR_AUTOSTART=false; wait_ready autohang || { nok "el contenedor no arrancó"; return 0; }
  as_ai autohang 'mkdir -p ~/.config/ai-workspace/autostart.d && printf "#!/bin/bash\ntrap \"\" TERM\nsleep 600\n" \
    > ~/.config/ai-workspace/autostart.d/10-hang && chmod 755 ~/.config/ai-workspace/autostart.d/10-hang'
  restart_ws autohang || { nok "el arranque se colgó por un script de autostart.d"; return 0; }
  ok
  assert_has "avisa en el log" "$(as_ai autohang 'cat ~/.config/ai-workspace/autostart.log')" "FALLÓ"
}

t_agent_cli_sync_without_network_does_not_block_boot() {   # ws-tools sync va en segundo plano: sin red, sshd arranca igual
  start_ws offline --network none; wait_ready offline || { nok "el contenedor no arrancó sin red"; return 0; }
  local i log=""
  for ((i = 0; i < 90; i++)); do
    log="$(as_ai offline 'cat ~/.config/ai-workspace/tools-sync.log 2>/dev/null')"
    [[ "$log" == *"falló la instalación"* ]] && break
    sleep 1
  done
  assert_has "el fallo queda en el log" "$log" "falló la instalación"
  assert_eq "el log es de ai" ai "$(owner offline /home/ai/.config/ai-workspace/tools-sync.log)"
  assert_has "el arranque lo anuncia" "$(docker logs "$P-offline" 2>&1)" "ws-tools sync"
}

for t in t_fresh_home_gets_install_dirs_owned_by_ai t_planted_symlinks_are_not_followed_by_root \
         t_regular_file_ssh_does_not_block_boot t_sshd_forwarding_is_restricted \
         t_sshd_reads_keys_only_from_the_root_store t_login_uses_the_store_and_ignores_keys_added_by_ai \
         t_legacy_keys_are_imported_once t_existing_empty_store_is_not_overwritten \
         t_symlinked_legacy_file_is_not_imported t_doctor_reports_the_store \
         t_stop_shuts_down_devdb_cleanly t_sshd_death_shuts_down_devdb \
         t_stop_during_a_slow_autostart_shuts_down_devdb \
         t_herdr_server_starts_with_the_container t_herdr_autostart_can_be_disabled \
         t_self_updating_tools_get_a_user_copy t_user_tool_copy_is_kept_unless_the_image_is_newer \
         t_user_tool_versions_compare_prereleases_and_unreadable_copies t_broken_user_tool_copy_cannot_block_boot \
         t_autostart_survives_restart_and_stops_cleanly t_broken_autostart_script_cannot_block_boot \
         t_agent_cli_sync_without_network_does_not_block_boot; do
  run "$t"
done

p="$(wc -l < "$PASSES")"; f="$(wc -l < "$FAILS")"
echo; echo "Resultado: $p ok, $f fallos"
(( f == 0 ))
