# shellcheck shell=bash
# lib/common.sh - utilidades (mensajes, compose, .env) y registro de instancias
# Se carga con "source" desde setup.sh; no se ejecuta solo.

# ----------------------------------------------------------------- utilidades
c_ok=$'\e[32m'; c_warn=$'\e[33m'; c_err=$'\e[31m'; c_off=$'\e[0m'
info() { echo "${c_ok}==>${c_off} $*"; }
warn() { echo "${c_warn}[aviso]${c_off} $*" >&2; }
# DIE_HOOK: función que die ejecuta una sola vez antes de salir (p. ej. restore vuelve a arrancar el workspace)
die()  {
  echo "${c_err}[error]${c_off} $*" >&2
  if [[ -n "${DIE_HOOK:-}" ]]; then local h="$DIE_HOOK"; DIE_HOOK=""; "$h" || true; fi
  exit 1
}
trap 'die "falló en la línea $LINENO: $BASH_COMMAND"' ERR

compose() {
  # AIWS_NAME / AIWS_VOL_PREFIX se pasan siempre desde los nombres derivados de esta
  # instancia, así compose y setup.sh nunca discrepan aunque el .env se edite a mano.
  local -a envf=(); [[ -f "$ENV_FILE" ]] && envf=(--env-file "$ENV_FILE")
  AIWS_NAME="$AIWS_NAME" AIWS_VOL_PREFIX="$AIWS_VOL_PREFIX" docker compose ${envf[@]+"${envf[@]}"} "$@"
}

# Imagen para los helpers de un solo uso (el tar de "backup" y el de "restore" cuando falta la imagen del workspace).
# Se DERIVA del FROM del Dockerfile, que es la única fuente del digest: si Dependabot sube la imagen base, el helper la
# sigue sin tocar lib/ (antes era un "debian:13-slim" flotante y luego una constante que había que editar a mano).
# Si el Dockerfile falta o su FROM no está fijado por digest, se falla con un error claro en vez de bajar una etiqueta
# flotante: eso traería una base distinta a la del workspace sin avisar, justo lo que el pin evita.
helper_image() {
  local f="$SCRIPT_DIR/Dockerfile" line ref="" re='^FROM (debian:[^[:space:]]*@sha256:[0-9a-f]{64})([[:space:]].*)?$'
  [[ -f "$f" ]] || die "No encuentro $f: sin el Dockerfile no sé qué imagen fijada usar para el respaldo (copia el repositorio completo)."
  while IFS= read -r line; do
    [[ "$line" =~ $re ]] && { ref="${BASH_REMATCH[1]}"; break; }
  done < "$f"
  [[ -n "$ref" ]] || die "El FROM de $f no es debian:…@sha256:<64 hex>: no usaré una etiqueta flotante para el respaldo."
  printf '%s\n' "$ref"
}

env_get() {
  [[ -f "$ENV_FILE" ]] || return 0
  grep -E "^$1=" "$ENV_FILE" | tail -n1 | cut -d= -f2- | tr -d '\r' || true
}
# Escritura segura (valores con / & | @ espacios) sin sed
env_set() {
  local key="$1" val="$2" tmp
  touch "$ENV_FILE"; chmod 600 "$ENV_FILE"
  tmp="$(mktemp "$ENV_FILE.XXXX")"
  KEY="$key" VAL="$val" awk '
    BEGIN { k=ENVIRON["KEY"]; v=ENVIRON["VAL"]; done=0 }
    index($0, k"=")==1 { if (!done) { print k"="v; done=1 }; next }
    { print }
    END { if (!done) print k"="v }
  ' "$ENV_FILE" > "$tmp"
  chmod 600 "$tmp"; mv "$tmp" "$ENV_FILE"
}

env_del() {   # elimina una variable obsoleta del .env
  [[ -f "$ENV_FILE" ]] || return 0
  grep -qE "^$1=" "$ENV_FILE" || return 0
  local tmp; tmp="$(mktemp "$ENV_FILE.XXXX")"
  grep -vE "^$1=" "$ENV_FILE" > "$tmp" || true
  chmod 600 "$tmp"; mv "$tmp" "$ENV_FILE"
}

# Registro por usuario de las carpetas de instancias (aiws lo lee: una instancia fuera de ~/ai-workspace*
# deja de tener contenedores tras "down" y, sin esto, desaparecería de la lista).
registry_file() { echo "${XDG_DATA_HOME:-$HOME/.local/share}/ai-workspace/instances"; }
registry_add() {
  local f; f="$(registry_file)"
  mkdir -p "$(dirname "$f")" 2>/dev/null || return 0
  touch "$f" 2>/dev/null || return 0
  grep -qxF "$SCRIPT_DIR" "$f" || echo "$SCRIPT_DIR" >> "$f"
  return 0
}
registry_remove() {
  local f tmp; f="$(registry_file)"
  [[ -f "$f" ]] || return 0
  tmp="$(mktemp "$f.XXXX")" || return 0
  grep -vxF "$SCRIPT_DIR" "$f" > "$tmp" || true
  mv "$tmp" "$f"
}
