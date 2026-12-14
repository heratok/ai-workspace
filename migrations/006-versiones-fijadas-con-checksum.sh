# shellcheck shell=bash
# El build verifica el binario de mise, Gentle AI y Doppler contra un SHA256 fijado en el repo (ARG *_SHA256_AMD64 y
# *_SHA256_ARM64 en el Dockerfile): la versión y sus dos checksums son un grupo. Antes de eso "./setup.sh tools" guardaba
# en el .env solo la versión, así que hay servidores con MISE_VERSION/GENTLE_AI_VERSION/DOPPLER_VERSION distinta de la del
# repo y sin checksums: el próximo "./setup.sh update" usaría esa versión con el SHA del repo y "sha256sum -c" fallaría.
# Aquí se quita ese grupo incompleto (el build usa la versión y el checksum que fija el repo) y se avisa; un grupo completo
# se conserva, y uno igual al del repo se quita entero, como hace la 003 con Herdr. Herdr no entra aquí: lo lleva la 003 y
# siempre tuvo sus dos checksums. Idempotente. "./setup.sh tools" vuelve a escribir el grupo completo al elegir versión.
#
# Herramientas con esta regla (la clave de versión; sus checksums son <BASE>_SHA256_AMD64/ARM64).

TOOLS=(MISE_VERSION GENTLE_AI_VERSION DOPPLER_VERSION)

repo_default() {   # valor por defecto del repo: ARG del Dockerfile o, si no hay, el valor por defecto de docker-compose.yml
  local k="$1" v
  v="$(sed -n -E "s/^ARG $k=\"?([^\" ]*)\"?.*/\1/p" "$SCRIPT_DIR/Dockerfile" | head -n1)"
  if [[ -z "$v" ]]; then
    v="$(grep -oE "\\\$\{$k:-[^}]*\}" "$SCRIPT_DIR/docker-compose.yml" | head -n1 | sed -E 's/^\$\{[A-Z0-9_]+:-//; s/\}$//')"
  fi
  echo "$v"
}

drop_group() {   # versión + sus dos checksums: siempre se van juntos
  local base="${1%_VERSION}"
  env_del "$1"; env_del "${base}_SHA256_AMD64"; env_del "${base}_SHA256_ARM64"
}

if [[ -f "$ENV_FILE" ]]; then
  dropped=0
  for key in "${TOOLS[@]}"; do
    base="${key%_VERSION}"
    cur="$(env_get "$key")"; sha_amd="$(env_get "${base}_SHA256_AMD64")"; sha_arm="$(env_get "${base}_SHA256_ARM64")"
    if [[ -z "$cur" ]]; then
      # Checksums sin su versión: el build verificaría la versión del repo contra otro SHA.
      if [[ -n "$sha_amd$sha_arm" ]]; then
        drop_group "$key"; dropped=$((dropped + 1))
        warn "  .env: quité ${base}_SHA256_AMD64/ARM64 porque no hay $key, y el build habría fallado al verificar el binario. Para fijar versión y checksums juntos: ./setup.sh tools"
      fi
    elif [[ "$cur" == "$(repo_default "$key")" ]]; then
      drop_group "$key"; dropped=$((dropped + 1))
    elif [[ -z "$sha_amd" || -z "$sha_arm" ]]; then
      # Una versión distinta sin sus dos checksums: el siguiente "./setup.sh update" no terminaba (sha256sum -c).
      drop_group "$key"; dropped=$((dropped + 1))
      warn "  .env: quité $key=$cur porque no tenía sus checksums ${base}_SHA256_AMD64/ARM64: el build habría fallado en \"sha256sum -c\". Ahora usa la versión y el checksum que fija el repo; para fijar otra: ./setup.sh tools"
    else
      warn "  .env conserva $key=$cur con sus checksums (distinta de la del repo). Si no la elegiste tú: ./setup.sh tools --reset"
    fi
  done
  if (( dropped > 0 )); then
    info "  .env: quité $dropped grupo(s) de versión con checksums: manda el repo (otra versión: ./setup.sh tools)"
  fi
fi
