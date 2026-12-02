# shellcheck shell=bash
# agy (Antigravity CLI) deja de venir en la imagen por defecto: pesa 285 MB, no tiene versión fijada y se instala
# con un script en vivo de Google. Los .env viejos traen INSTALL_AGY=true copiado de env.example; con el nuevo
# defecto (false) eso contaría como configuración propia y setup.sh construiría la imagen en el servidor en vez de
# bajar la publicada. Aquí se quita esa línea.
# Si el workspace ya usaba agy (tiene ~/.gemini/antigravity-cli), se le instala una copia en ~/.local/bin (volumen
# ai_home, primero en el PATH), que no depende de la imagen: la sesión y las conversaciones se conservan.
# Corre como "ai" dentro del contenedor, nunca como root. Si falla (sin red, contenedor detenido) solo avisa.
# Idempotente: sin INSTALL_AGY=true en el .env no hace nada.

AGY_INSTALL_CMD='curl -fsSL https://antigravity.google/cli/install.sh | bash'

if [[ -f "$ENV_FILE" && "$(env_get INSTALL_AGY)" == true ]]; then
  env_del INSTALL_AGY
  info "  .env: quité INSTALL_AGY=true (agy ya no viene en la imagen por defecto; así se sigue usando la imagen publicada)"
  if docker exec -u ai "$CONTAINER" bash -lc 'test -d ~/.gemini/antigravity-cli' >/dev/null 2>&1; then
    if docker exec -u ai "$CONTAINER" bash -lc 'test -x ~/.local/bin/agy' >/dev/null 2>&1; then
      info "  agy ya estaba instalado en ~/.local/bin del workspace"
    elif timeout 600 docker exec -u ai "$CONTAINER" bash -lc "$AGY_INSTALL_CMD" >/dev/null 2>&1; then
      info "  agy instalado en ~/.local/bin del workspace (tu sesión y tus conversaciones de agy se conservan)"
    else
      warn "  No pude instalar agy en el workspace. Hazlo dentro del workspace con: $AGY_INSTALL_CMD"
    fi
  else
    info "  Para usar agy dentro del workspace: $AGY_INSTALL_CMD (queda en ~/.local/bin)"
  fi
fi
