#!/usr/bin/env bash
# Corre como root (sshd lo requiere). El usuario "ai" nunca obtiene root.
set -Eeuo pipefail

USERNAME="${WORKSPACE_USER:-ai}"
HOME_DIR="/home/${USERNAME}"
KEY_DIR="/etc/ssh/host_keys"
FIX_OWNERSHIP="${FIX_OWNERSHIP:-false}"

log() { echo "[entrypoint] $*"; }

# El home es un volumen que controla "ai": root no debe crear, chown ni chmod a través de un
# enlace simbólico que él haya puesto (~/.cache -> /usr/local/bin le daría root en el próximo arranque).
# Hasta la sección 4a no corre ningún proceso de "ai", así que estas comprobaciones (sección 4) no tienen carrera.
# Cualquier comprobación nueva de root sobre el home debe ir antes de 4a.
symlink_in_home() {   # symlink_in_home RUTA_RELATIVA -> 0 si algún componente es un enlace simbólico
  local p="$HOME_DIR" part parts
  IFS=/ read -ra parts <<< "$1"
  for part in "${parts[@]}"; do
    p="$p/$part"
    if [[ -L "$p" ]]; then log "AVISO: $p es un enlace simbólico; se omite (root no lo sigue)"; return 0; fi
  done
  return 1
}

USER_UID="$(id -u "$USERNAME")"
USER_GID="$(id -g "$USERNAME")"

# 1. Clave de host SSH persistente
install -d -m 700 "$KEY_DIR"
if [[ ! -f "$KEY_DIR/ssh_host_ed25519_key" ]]; then
  log "Generando clave de host SSH persistente..."
  ssh-keygen -q -t ed25519 -f "$KEY_DIR/ssh_host_ed25519_key" -N "" -C "ai-workspace"
fi
chmod 600 "$KEY_DIR/ssh_host_ed25519_key"
chmod 644 "$KEY_DIR/ssh_host_ed25519_key.pub"

# 2. Home y workspace (volúmenes): dueño correcto en la raíz
install -d -o "$USER_UID" -g "$USER_GID" -m 755 "$HOME_DIR" /workspace
if [[ "$FIX_OWNERSHIP" == "true" ]]; then
  log "FIX_OWNERSHIP=true -> chown recursivo de $HOME_DIR y /workspace"
  chown -R "$USER_UID:$USER_GID" "$HOME_DIR" /workspace
elif [[ "$(stat -c %u "$HOME_DIR")" != "$USER_UID" ]]; then
  log "AVISO: $HOME_DIR no pertenece a UID $USER_UID. Usa FIX_OWNERSHIP=true o ajusta USER_UID."
fi

# 3. Sembrar dotfiles sin sobrescribir los existentes del usuario (como "ai": no escribe a través de sus enlaces)
runuser -u "$USERNAME" -- cp -an /etc/skel-ai/. "$HOME_DIR"/ || log "AVISO: no se pudieron sembrar los dotfiles"

# 4. Directorios de instalación sin root
# Cada nivel por separado: "install -d" deja los directorios padre como root.
# chown no recursivo: también repara instalaciones previas con padres de root.
# Un enlace simbólico en cualquier componente se omite (y con él sus subdirectorios).
# Un archivo del usuario en una de esas rutas (~/.ssh como archivo) se avisa y se omite, con sus
# subdirectorios: "install -d" fallaría y el contenedor entraría en bucle de reinicio (restart:
# unless-stopped). Root nunca borra, renombra ni cambia los permisos de lo que puso el usuario.
skipped=()
for d in .ssh .local .local/bin .local/share .local/state .npm-global .npm-global/bin .cache .config; do
  symlink_in_home "$d" && continue
  for s in "${skipped[@]}"; do [[ "$d" == "$s"/* ]] && continue 2; done
  if [[ -e "$HOME_DIR/$d" && ! -d "$HOME_DIR/$d" ]]; then
    log "AVISO: ~/$d no es una carpeta; se omite"
    skipped+=("$d")
    continue
  fi
  install -d "$HOME_DIR/$d"
  chown -h "$USER_UID:$USER_GID" "$HOME_DIR/$d"
done
# Solo se ajustan los permisos de un ~/.ssh que sea carpeta (lo crea el bucle de arriba o ya existía)
if ! symlink_in_home .ssh && [[ -d "$HOME_DIR/.ssh" ]]; then
  chmod 700 "$HOME_DIR/.ssh"
  if symlink_in_home .ssh/authorized_keys; then
    :
  elif [[ -f "$HOME_DIR/.ssh/authorized_keys" ]]; then
    chown -h "$USER_UID:$USER_GID" "$HOME_DIR/.ssh/authorized_keys"
    chmod 600 "$HOME_DIR/.ssh/authorized_keys"
  fi
fi

# 4d. Claves SSH autorizadas: almacén de root (AuthorizedKeysFile en sshd-ai-workspace.conf; volumen propio que va
#     en los respaldos). "ai" lo lee pero no lo puede escribir: un agente no puede darse acceso SSH.
#     Migración: si el usuario no tiene archivo en el almacén, se importan UNA vez las claves válidas (ssh-keygen -l)
#     de ~/.ssh/authorized_keys, leídas como "ai" y solo si es un archivo regular (nunca a través de un enlace).
#     El archivo se crea siempre (vacío si no hay nada que importar): uno que ya existe, aunque esté vacío, nunca
#     se vuelve a llenar desde ~/.ssh, que sshd ya no consulta. Las claves nuevas: ./setup.sh add-key.
STORE_DIR=/etc/ssh/authorized_keys
STORE="$STORE_DIR/$USERNAME"
install -d -o root -g root -m 755 "$STORE_DIR"
if [[ ! -e "$STORE" && ! -L "$STORE" ]]; then
  store_tmp="$(mktemp "$STORE_DIR/.import.XXXXXX")"
  if ! symlink_in_home .ssh/authorized_keys && [[ -f "$HOME_DIR/.ssh/authorized_keys" ]]; then
    imported=0
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%$'\r'}"
      [[ -z "${line//[[:space:]]/}" || "$line" == \#* ]] && continue
      ssh-keygen -l -f - <<< "$line" >/dev/null 2>&1 || continue
      grep -qxF -- "$line" "$store_tmp" || { printf '%s\n' "$line" >> "$store_tmp"; imported=$((imported + 1)); }
    done < <(timeout -k 2 10 runuser -u "$USERNAME" -- cat -- "$HOME_DIR/.ssh/authorized_keys" 2>/dev/null)
    log "$imported clave(s) importada(s) de ~/.ssh/authorized_keys a $STORE (desde ahora solo cuenta este archivo)"
  fi
  chmod 644 "$store_tmp"
  mv -f "$store_tmp" "$STORE"
fi
if [[ -f "$STORE" && ! -L "$STORE" ]]; then chown root:root "$STORE"; chmod 644 "$STORE"; fi
[[ -s "$STORE" ]] || log "AVISO: no hay claves en $STORE; no podrás entrar por SSH. Agrégalas con ./setup.sh add-key"

# 4a. Herramientas que se actualizan solas (gentle-ai upgrade, herdr update) reescriben su propio binario, y en
#     /usr/local/bin (root) no pueden. Cada una tiene una copia del usuario en ~/.local/bin, que va primero en el PATH:
#     se crea si falta y se reemplaza solo cuando la imagen trae una versión más nueva (lo que actualizó el usuario
#     se conserva; una versión que no se puede leer, también). Todo corre como "ai" con un entorno limpio: root nunca
#     ejecuta ni sigue archivos del home. Es lo primero de "ai" que se ejecuta: las comprobaciones de enlaces de la
#     sección 4 ya terminaron. Una copia rota no puede colgar el arranque: cada "--version" tiene 5 s (y KILL después),
#     su salida va a un archivo (no a una tubería que un proceso hijo pueda dejar abierta) y todo el bloque, 60 s.
SELF_UPDATING_TOOLS=(gentle-ai herdr)
for tool in "${SELF_UPDATING_TOOLS[@]}"; do
  [[ -x "/usr/local/bin/$tool" ]] || continue
  # shellcheck disable=SC2016 # se expande en el shell del usuario
  timeout -k 5 60 runuser -u "$USERNAME" -- env -i HOME="$HOME_DIR" USER="$USERNAME" LOGNAME="$USERNAME" \
    PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 bash -c '
    src="/usr/local/bin/$1"; dst="$HOME/.local/bin/$1"; tmp="$dst.new.$$"
    trap "rm -f \"$tmp\"" EXIT
    ver() {   # versión (con sufijo de prerelease) que imprime "$1 --version", o vacío
      local out; out="$(mktemp)" || return 0
      timeout -k 2 5 "$1" --version </dev/null >"$out" 2>/dev/null
      head -n1 "$out" | grep -oE "[0-9]+(\.[0-9]+)+(-[0-9A-Za-z.]+)?" | head -n1
      rm -f "$out"
    }
    newer() {   # ¿$1 es más nueva que $2? x.y.z-rc.1 < x.y.z-rc.2 < x.y.z (igual que config/ws-tools)
      [[ "$1" != "$2" ]] || return 1
      local a="${1%%-*}" b="${2%%-*}"
      if [[ "$a" == "$b" ]]; then
        [[ "$1" != *-* ]] && return 0
        [[ "$2" != *-* ]] && return 1
        [[ "$(printf "%s\n%s\n" "$1" "$2" | sort -V | tail -n1)" == "$1" ]]; return
      fi
      [[ "$(printf "%s\n%s\n" "$a" "$b" | sort -V | tail -n1)" == "$a" ]]
    }
    new="$(ver "$src")"; [[ -n "$new" ]] || exit 0
    if [[ -d "$dst" && ! -L "$dst" ]]; then echo "[entrypoint] AVISO: $dst es una carpeta; se omite"; exit 0; fi
    if [[ -e "$dst" || -L "$dst" ]]; then
      cur="$(ver "$dst")"
      if [[ -z "$cur" ]]; then
        echo "[entrypoint] AVISO: no se pudo leer la versión de $dst; se conserva (bórralo para usar la de la imagen)"
        exit 0
      fi
      newer "$new" "$cur" || exit 0
    fi
    install -m 0755 "$src" "$tmp" && mv -f "$tmp" "$dst" && echo "[entrypoint] $1 $new -> ~/.local/bin"
  ' _ "$tool" || log "AVISO: no se pudo dejar la copia de usuario de $tool"
done

# 4c. CLIs de agentes (Claude Code, Pi, opencode) y navegadores de Playwright: la imagen solo trae su versión
#     fijada (tools.lock) y qué navegadores bajar (browsers.lock); "ws-tools sync" las instala como "ai" en
#     ~/.npm-global y ~/.cache/ms-playwright. En segundo plano: sshd no espera la descarga y,
#     sin red, el contenedor arranca igual (reintenta en el próximo arranque o con "ws-tools sync").
#     Entorno limpio y límite de 30 min (Chromium pesa ~680 MB); el detalle queda en ~/.config/ai-workspace/tools-sync.log.
#     Las variables de proxy y de CA del contenedor (red corporativa) sí pasan: sin ellas npm no llega al registro.
if [[ ( -s /etc/ai-workspace/tools.lock || -s /etc/ai-workspace/browsers.lock ) && -x /usr/local/bin/ws-tools ]]; then
  log "Instalando las CLIs de agentes y los navegadores en segundo plano (ws-tools sync)"
  net_env=()
  for var in HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy NODE_EXTRA_CA_CERTS; do
    [[ -n "${!var:-}" ]] && net_env+=("$var=${!var}")
  done
  timeout -k 10 1800 runuser -u "$USERNAME" -- env -i HOME="$HOME_DIR" USER="$USERNAME" LOGNAME="$USERNAME" \
    PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 NPM_CONFIG_PREFIX="$HOME_DIR/.npm-global" "${net_env[@]}" \
    /usr/local/bin/ws-tools sync >/dev/null 2>&1 &
fi

# 4b. Sembrar la guía para agentes en /workspace (solo si no existen; nunca pisa archivos del usuario)
bash /etc/ai-workspace/seed-guide.sh || log "AVISO: no se pudo sembrar la guía de agentes"

# 5. Variables de conexión a servicios -> sesiones SSH (ENV de Docker no llega a SSH)
RUNTIME_ENV=/etc/ai-workspace/runtime.env
{
  echo "# Generado por entrypoint.sh en cada arranque. No editar."
  for var in SQLCMDSERVER SQLCMDUSER SQLCMDPASSWORD DOPPLER_TOKEN AIWS_HOSTNAME; do
    if [[ -n "${!var:-}" ]]; then printf 'export %s=%q\n' "$var" "${!var}"; fi
  done
} > "$RUNTIME_ENV"
chown root:"$USER_GID" "$RUNTIME_ENV"
chmod 640 "$RUNTIME_ENV"

# 6. Parada ordenada y bases de datos locales con arranque automático
#     La trampa de TERM/INT se instala ANTES de arrancar nada que haya que parar: un "docker stop" durante
#     "devdb autostart" o los procesos del usuario (hasta 90 s) tiene que parar PostgreSQL/Redis igual.
#     Los procesos en primer plano (runuser/timeout) retrasan la trampa hasta que terminan, así que sus
#     límites tienen que caber en stop_grace_period: 30s. sshd tampoco va con exec: tini solo avisa a este
#     proceso y PostgreSQL/Redis (devdb) morirían por SIGKILL.
HERDR_PID=""
SSHD_PID=""
SHUTTING_DOWN=""
run_as_ai() {
  runuser -u "$USERNAME" -- env HOME="$HOME_DIR" USER="$USERNAME" LOGNAME="$USERNAME" SHELL=/usr/bin/zsh \
    PATH="$HOME_DIR/.local/bin:$PATH" "$@"
}
# autostart start|stop LIMITE_TOTAL_EN_SEGUNDOS
AUTOSTART=/etc/ai-workspace/autostart.sh
autostart() {
  [[ -r "$AUTOSTART" ]] || return 0
  timeout -k 5 "$2" runuser -u "$USERNAME" -- env -i HOME="$HOME_DIR" USER="$USERNAME" LOGNAME="$USERNAME" \
    PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 bash "$AUTOSTART" "$1" \
    || log "AVISO: autostart $1 terminó con errores (detalle en ~/.config/ai-workspace/autostart.log)"
}
# Idempotente: la llaman la trampa y el camino normal (sshd murió solo). No sale: cada uno decide el código.
shutdown() {
  [[ -z "$SHUTTING_DOWN" ]] || return 0
  SHUTTING_DOWN=1
  trap '' TERM INT
  # Primero los procesos del usuario: pueden depender de PostgreSQL/Redis (devdb), que se detienen después
  log "Deteniendo procesos de autostart.d..."
  autostart stop 15
  if [[ -n "$HERDR_PID" ]]; then
    log "Deteniendo Herdr..."
    run_as_ai herdr server stop >/dev/null 2>&1 || kill -TERM "$HERDR_PID" 2>/dev/null || true
    wait "$HERDR_PID" 2>/dev/null || true
  fi
  log "Deteniendo bases de datos locales y sshd..."
  local db
  for db in postgres redis; do   # una a una: si una falla, la otra se detiene igual
    runuser -u "$USERNAME" -- env HOME="$HOME_DIR" USER="$USERNAME" /usr/local/bin/devdb stop "$db" \
      || log "AVISO: devdb stop $db falló"
  done
  # Con la señal recién llegada, sshd todavía no existe
  if [[ -n "$SSHD_PID" ]]; then
    kill -TERM "$SSHD_PID" 2>/dev/null || true
    wait "$SSHD_PID" 2>/dev/null || true
  fi
  return 0
}
on_signal() { shutdown; exit 0; }
trap on_signal TERM INT

# 6a. Bases de datos locales con arranque automático (devdb enable ...), como usuario sin root
if compgen -G "$HOME_DIR/.config/devdb/autostart.*" >/dev/null; then
  log "Iniciando bases de datos locales (devdb autostart)"
  runuser -u "$USERNAME" -- env HOME="$HOME_DIR" USER="$USERNAME" /usr/local/bin/devdb autostart || log "AVISO: devdb autostart falló"
fi

# 6b. Servidor de Herdr como "ai": los agentes y sus clientes (Ovis, apps) lo encuentran sin abrir una sesión SSH.
#     "herdr" en SSH se conecta a este mismo servidor. HERDR_AUTOSTART=false en el .env lo desactiva.
if [[ "${HERDR_AUTOSTART:-true}" != "false" ]] && command -v herdr >/dev/null; then
  log "Iniciando el servidor de Herdr"
  # En segundo plano: si no arranca, el contenedor sigue y el motivo queda en ~/.config/herdr/herdr-autostart.log
  run_as_ai bash -c 'mkdir -p ~/.config/herdr && exec herdr server >>~/.config/herdr/herdr-autostart.log 2>&1' &
  HERDR_PID=$!
fi

# 6c. Procesos propios del usuario (loops, workers, watchdogs): cada ejecutable de
#     ~/.config/ai-workspace/autostart.d recibe "start" aquí y "stop" al apagar (ver config/autostart.sh).
#     Todo corre como "ai" con un entorno limpio: root no lista ni sigue nada del home. Límite total
#     de 90 s al arrancar y 15 s al apagar (stop_grace_period: 30s, y devdb y sshd todavía tienen que parar).
autostart start 90

# 7. Validar configuración y arrancar
/usr/sbin/sshd -t
/usr/sbin/sshd -D -e &
SSHD_PID=$!

log "sshd listo"
rc=0
wait "$SSHD_PID" || rc=$?
# sshd murió (o el apagado ya lo paró): los procesos de "ai" y las bases se paran igual. En un
# "docker stop" la trampa sale antes con 0; si sshd murió solo, el contenedor sale con su código.
shutdown
exit "$rc"
