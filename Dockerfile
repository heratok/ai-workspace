# syntax=docker/dockerfile:1.7
# Imagen base: lo que casi nunca cambia (sistema, Node, uv, mise, Playwright, binarios verificados).
# Las CLIs de agentes (Claude Code, Pi, opencode) NO van en la imagen: se instalan en el volumen del
# usuario (~/.npm-global) desde /etc/ai-workspace/tools.lock con "ws-tools sync", que el entrypoint corre
# al arrancar. Así se actualizan solas sin root y subir su versión no reconstruye la imagen.
# Todo lo de sistema va en /usr/local u /opt (el volumen ai_home oculta /home/ai).
# Versiones fijadas: builds reproducibles. Súbelas con un PR ("latest" para flotar).
# Cada ARG se declara justo antes del primer RUN que lo usa: Docker invalida la caché de TODOS los RUN
# posteriores a un ARG que cambia, así que subir una versión solo reconstruye desde su capa.
# Las capas van de la que menos cambia a la que más.
ARG UV_VERSION=0.13.0
# Docker no expande variables en "COPY --from=": uv va como etapa propia
# uv va con etiqueta y sin digest a propósito: en "etiqueta@sha256:<digest>" manda el digest, así que un UV_VERSION
# fijado en el .env de un servidor (./setup.sh tools) seguiría construyendo con el uv del repo, en silencio. La etiqueta
# la mueven update-pins.sh y ./setup.sh tools, y el CI comprueba que llega al build.
FROM ghcr.io/astral-sh/uv:${UV_VERSION} AS uv

# Base fijada por digest (índice multi-arquitectura de Docker Hub): la etiqueta queda a la vista y Dependabot mantiene el
# digest (ecosistema "docker", ver .github/dependabot.yml); un salto de major de Debian se migra a propósito.
FROM debian:13-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
# Etiqueta para que "setup.sh clean" borre solo imágenes viejas de este proyecto
LABEL org.ai-workspace.image="true"

ARG DEBIAN_FRONTEND=noninteractive

SHELL ["/bin/bash", "-Eeuo", "pipefail", "-c"]

# ---------------------------------------------------------------------------
# 1. Paquetes del sistema (lista declarativa en config/packages.apt)
# ---------------------------------------------------------------------------
COPY config/packages.apt /tmp/packages.apt
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean \
 && apt-get update \
 && grep -vE '^\s*(#|$)' /tmp/packages.apt | xargs apt-get install -y --no-install-recommends \
 && ln -sf /usr/bin/fdfind /usr/local/bin/fd \
 && ln -sf /usr/bin/batcat /usr/local/bin/bat \
 && rm -f /etc/ssh/ssh_host_* /tmp/packages.apt

# ---------------------------------------------------------------------------
# 1b. Repos oficiales: GitHub CLI, PostgreSQL (PGDG) y, opcional, Microsoft SQL
#     El servidor PostgreSQL se instala SIN cluster: cada usuario crea el suyo con "devdb"
# ---------------------------------------------------------------------------
# PostgreSQL dentro del workspace (servidor + cliente) y extensiones (postgresql-<major>-<ext>)
ARG PG_MAJOR=17
# false = la BD se instala bajo demanda con "devdb install" (sin root)
ARG INSTALL_PG_SERVER=false
ARG PG_EXTENSIONS="pgvector"
ARG INSTALL_MSSQL_TOOLS=false
# Cada clave se descarga a un archivo y su huella (SHA-1, 40 hex) se compara con la fijada aquí: si no coincide, el build
# falla con las dos huellas en el mensaje. Las huellas son constantes, no ARG: rotan cada muchos años, no son una versión que
# suba update-pins y, como ARG, un servidor podría sobrescribirlas desde su .env (justo el valor que protege el build).
# Rotación real: si el proveedor publica otra clave, el build falla y se actualiza la huella aquí, en un PR.
#   GitHub CLI  2C6106201985B60E6C7AC87323F3D4EA75716059 (la anterior, aún en el keyring) y
#               7F38BBB59D064DBCB3D84D725612B36462313325 (la que firma hoy el repo)
#   PGDG        B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8
#   Microsoft   AA86F75E427A19DD33346403EE4D7792F748182B (la que firma debian/13; ver t_mssql_repo_uses_the_key_that_signs_debian_13)
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    arch="$(dpkg --print-architecture)" \
 && install -d -m 0755 /etc/apt/keyrings \
 && check_key() { \
      local got want; \
      got="$(gpg --show-keys --with-colons "$1" 2>/dev/null \
            | awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; p = 0 }' | sort)"; \
      want="$(tr ' ' '\n' <<< "$2" | sort)"; \
      [[ "$got" == "$want" ]] || { \
        echo "ERROR: la clave de $3 no es la huella fijada (¿rotó o la cambió un tercero?)." >&2; \
        echo "  esperada: $want" >&2; \
        echo "  descargada: $got" >&2; \
        echo "  Si la rotación es legítima, fija la huella nueva en el Dockerfile y abre un PR." >&2; \
        exit 1; \
      }; \
    } \
 && curl -fsSL --retry 3 https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /tmp/githubcli.gpg \
 && check_key /tmp/githubcli.gpg "2C6106201985B60E6C7AC87323F3D4EA75716059 7F38BBB59D064DBCB3D84D725612B36462313325" "GitHub CLI" \
 && install -m 0644 /tmp/githubcli.gpg /etc/apt/keyrings/githubcli.gpg \
 && echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
 && curl -fsSL --retry 3 https://www.postgresql.org/media/keys/ACCC4CF8.asc -o /tmp/pgdg.asc \
 && check_key /tmp/pgdg.asc "B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8" "PGDG" \
 && gpg --dearmor -o /etc/apt/keyrings/pgdg.gpg /tmp/pgdg.asc \
 && echo "deb [signed-by=/etc/apt/keyrings/pgdg.gpg] https://apt.postgresql.org/pub/repos/apt trixie-pgdg main" \
      > /etc/apt/sources.list.d/pgdg.list \
 && pkgs=(gh "postgresql-client-${PG_MAJOR}" libpq-dev) \
 && if [[ "${INSTALL_PG_SERVER}" == "true" ]]; then \
      install -d /etc/postgresql-common \
   && echo "create_main_cluster = false" > /etc/postgresql-common/createcluster.conf \
   && pkgs+=("postgresql-${PG_MAJOR}") \
   && for ext in ${PG_EXTENSIONS}; do pkgs+=("postgresql-${PG_MAJOR}-${ext}"); done; \
    fi \
 && if [[ "${INSTALL_MSSQL_TOOLS}" == "true" ]]; then \
      curl -fsSL --retry 3 https://packages.microsoft.com/keys/microsoft-2025.asc -o /tmp/microsoft-2025.asc \
   && check_key /tmp/microsoft-2025.asc "AA86F75E427A19DD33346403EE4D7792F748182B" "Microsoft" \
   && gpg --dearmor -o /etc/apt/keyrings/microsoft.gpg /tmp/microsoft-2025.asc \
   && echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/microsoft.gpg] https://packages.microsoft.com/debian/13/prod trixie main" \
        > /etc/apt/sources.list.d/microsoft.list \
   && pkgs+=(mssql-tools18 unixodbc-dev); \
    fi \
 && apt-get update \
 && ACCEPT_EULA=Y apt-get install -y --no-install-recommends -o Dpkg::Options::=--force-confold "${pkgs[@]}" \
 && if [[ -d /opt/mssql-tools18/bin ]]; then ln -sf /opt/mssql-tools18/bin/* /usr/local/bin/; fi \
 && gh --version | head -n1 && psql --version \
 && rm -f /tmp/githubcli.gpg /tmp/pgdg.asc /tmp/microsoft-2025.asc

# Locale UTF-8 (mosh y CLIs)
RUN sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8 LANGUAGE=en_US:en LC_ALL=en_US.UTF-8

# ---------------------------------------------------------------------------
# 2. Node.js oficial (verificado con SHA256) en /usr/local
# ---------------------------------------------------------------------------
# Node: deja NODE_VERSION vacío para tomar la última del major, o fíjala (ej. 24.11.1)
ARG NODE_MAJOR=24
ARG NODE_VERSION=""
RUN case "$(dpkg --print-architecture)" in \
      amd64) arch=x64 ;; arm64) arch=arm64 ;; *) echo "arquitectura no soportada"; exit 1 ;; \
    esac \
 && if [[ -n "${NODE_VERSION}" ]]; then v="v${NODE_VERSION#v}"; \
    else v="$(curl -fsSL https://nodejs.org/dist/index.json \
          | jq -r --arg m "v${NODE_MAJOR}." 'map(select(.version|startswith($m)))[0].version')"; fi \
 && f="node-${v}-linux-${arch}.tar.xz" \
 && cd /tmp \
 && curl -fsSLO "https://nodejs.org/dist/${v}/${f}" \
 && curl -fsSL "https://nodejs.org/dist/${v}/SHASUMS256.txt" | grep " ${f}\$" | sha256sum -c - \
 && tar -xJf "${f}" -C /usr/local --strip-components=1 --no-same-owner \
 && rm -f "${f}" \
 && (corepack enable yarn || true) \
 && node --version && npm --version

# ---------------------------------------------------------------------------
# 3. Gestores sin root: uv (Python) y mise (otros runtimes por usuario/proyecto)
# ---------------------------------------------------------------------------
COPY --from=uv /uv /uvx /usr/local/bin/
# mise: binario de la release fijada verificado con el SHA256 de su arquitectura (no se ejecuta su instalador en vivo).
# Cámbialo con scripts/update-pins.sh: mantiene la versión y sus checksums juntos.
ARG MISE_VERSION=v2026.10.8
ARG MISE_SHA256_AMD64=c72477ae6c3a8e7d817a322f43da70e4643e75ee5c21265f1c19c894273b7428
ARG MISE_SHA256_ARM64=6ee0bd8173f1347514f4974d55fb1fae13aa7f6de0a55338adbefa0667cad7e5
RUN case "$(dpkg --print-architecture)" in \
      amd64) a=x64; sha="${MISE_SHA256_AMD64}" ;; \
      arm64) a=arm64; sha="${MISE_SHA256_ARM64}" ;; \
      *) echo "arquitectura no soportada"; exit 1 ;; \
    esac \
 && v="v${MISE_VERSION#v}" \
 && curl -fsSL --retry 3 -o /usr/local/bin/mise "https://github.com/jdx/mise/releases/download/${v}/mise-${v}-linux-${a}" \
 && echo "${sha}  /usr/local/bin/mise" | sha256sum -c - \
 && chmod 0755 /usr/local/bin/mise \
 && mise --version && uv --version

# ---------------------------------------------------------------------------
# 4. CLIs globales de npm horneadas en la imagen (/usr/local): pnpm, Playwright y las extra del equipo.
#    pnpm va siempre y fijado (corepack solo activa yarn: su shim de pnpm chocaría con este y descargaría al usarlo)
#    Playwright se queda aquí: sus navegadores (paso 6) dependen de la revisión de playwright-core que trae cada paquete.
# ---------------------------------------------------------------------------
# --- Componentes (se eligen con "./setup.sh components"; true/false) ---
ARG INSTALL_PLAYWRIGHT=true
ARG PNPM_VERSION=12.18.0
ARG PLAYWRIGHT_VERSION=1.64.0
ARG PLAYWRIGHT_CLI_VERSION=0.1.22
ARG PLAYWRIGHT_MCP_VERSION=0.0.83
# CLIs npm adicionales para todo el equipo (separadas por espacio)
ARG NPM_EXTRA_PACKAGES=""
RUN pkgs=("pnpm@${PNPM_VERSION:-latest}") \
 && if [[ "${INSTALL_PLAYWRIGHT}" == "true" ]]; then pkgs+=("playwright@${PLAYWRIGHT_VERSION:-latest}" "@playwright/cli@${PLAYWRIGHT_CLI_VERSION:-latest}" "@playwright/mcp@${PLAYWRIGHT_MCP_VERSION:-latest}"); fi \
 && read -ra extra <<< "${NPM_EXTRA_PACKAGES}" && pkgs+=("${extra[@]}") \
 && echo "npm global: ${pkgs[*]}" \
 && npm install -g --omit=dev --no-fund --no-audit "${pkgs[@]}" \
 && npm cache clean --force

# ---------------------------------------------------------------------------
# 5. Usuario sin privilegios (antes de los navegadores: el paso 6 les da dueño en su misma capa)
# ---------------------------------------------------------------------------
ARG USERNAME=ai
ARG USER_UID=1000
ARG USER_GID=1000
RUN groupadd -g "${USER_GID}" "${USERNAME}" \
 && useradd -m -u "${USER_UID}" -g "${USER_GID}" -s /usr/bin/zsh "${USERNAME}" \
 && mkdir -p /workspace /run/sshd /etc/ssh/host_keys /etc/ai-workspace \
 && chown "${USERNAME}:${USERNAME}" /workspace

# ---------------------------------------------------------------------------
# 6. Librerías de sistema de Chromium (necesitan root). El navegador (~680 MB) no entra en la imagen:
#    "ws-tools sync" lo descarga en el primer arranque a ~/.cache/ms-playwright (volumen del usuario).
# ---------------------------------------------------------------------------
# browsers.lock le dice a ws-tools qué navegadores bajar; sin él (INSTALL_PLAYWRIGHT_BROWSERS=false) no baja nada.
# Un proyecto con su propio @playwright/test descarga lo suyo con "npx playwright install chromium".
ARG INSTALL_PLAYWRIGHT_BROWSERS=true
ENV PLAYWRIGHT_BROWSERS_PATH=/home/${USERNAME}/.cache/ms-playwright
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    if [[ "${INSTALL_PLAYWRIGHT}" == "true" && "${INSTALL_PLAYWRIGHT_BROWSERS}" == "true" ]]; then \
      playwright install-deps chromium \
   && echo chromium > /etc/ai-workspace/browsers.lock; \
    fi

# ---------------------------------------------------------------------------
# 7. Binarios de releases fijadas, verificados con su checksum (sin ejecutar instaladores en vivo).
#    Van en /usr/local/bin para que sobrevivan al volumen ai_home. Cada uno se verifica con el SHA256 de su arquitectura
#    fijado aquí (GitHub lo publica como "digest" de cada archivo de la release).
#    Cámbialos con scripts/update-pins.sh (list / choose / set / latest), no a mano.
# ---------------------------------------------------------------------------
# Herdr (runtime persistente para agentes, https://herdr.dev): SHA256 de cada binario (GitHub los publica como "digest")
ARG INSTALL_HERDR=true
ARG HERDR_VERSION=0.9.5
ARG HERDR_SHA256_AMD64=14d9e8bc8b4a9e0118d77c32266f76d461f09b40342eb23752960bd89f59929d
ARG HERDR_SHA256_ARM64=17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c
RUN if [[ "${INSTALL_HERDR}" == "true" ]]; then \
      case "$(dpkg --print-architecture)" in \
        amd64) a=x86_64; sha="${HERDR_SHA256_AMD64}" ;; \
        arm64) a=aarch64; sha="${HERDR_SHA256_ARM64}" ;; \
        *) echo "arquitectura no soportada"; exit 1 ;; \
      esac \
   && curl -fsSL --retry 3 -o /usr/local/bin/herdr "https://github.com/herdrdev/herdr/releases/download/v${HERDR_VERSION}/herdr-linux-${a}" \
   && echo "${sha}  /usr/local/bin/herdr" | sha256sum -c - \
   && chmod 0755 /usr/local/bin/herdr \
   && herdr --version; \
    fi

# Gentle AI: archivo de la release fijada verificado con el SHA256 de su arquitectura (no con el checksums.txt de esa release)
ARG INSTALL_GENTLE_AI=true
ARG GENTLE_AI_VERSION=4.6.0
ARG GENTLE_AI_SHA256_AMD64=c645e8551f6e3f79831b142a6b087795dc3217e02e9dafb5b701dc4373b33e7d
ARG GENTLE_AI_SHA256_ARM64=ab5a2f55ff41281bc41baea2ec730dcb05e8f55f3a9eea201c001693be490d32
RUN if [[ "${INSTALL_GENTLE_AI}" == "true" ]]; then \
      case "$(dpkg --print-architecture)" in \
        amd64) a=amd64; sha="${GENTLE_AI_SHA256_AMD64}" ;; \
        arm64) a=arm64; sha="${GENTLE_AI_SHA256_ARM64}" ;; \
        *) echo "arquitectura no soportada"; exit 1 ;; \
      esac \
   && f="gentle-ai_${GENTLE_AI_VERSION}_linux_${a}.tar.gz" \
   && cd /tmp \
   && curl -fsSLO --retry 3 "https://github.com/Gentleman-Programming/gentle-ai/releases/download/v${GENTLE_AI_VERSION}/${f}" \
   && echo "${sha}  ${f}" | sha256sum -c - \
   && tar -xzf "${f}" -C /usr/local/bin gentle-ai \
   && rm -f "${f}" \
   && gentle-ai --version; \
    fi

# Doppler CLI (gestor de secretos, https://docs.doppler.com): tarball de su release fijada verificado con el SHA256 de su arquitectura
ARG INSTALL_DOPPLER=true
ARG DOPPLER_VERSION=3.77.0
ARG DOPPLER_SHA256_AMD64=92587cb89c2ff82fc2ddec2b2a9f275ff320994a44e16cd9310b55a429a82084
ARG DOPPLER_SHA256_ARM64=3aa603d60bc8502ec67d9a57e917925f357ac2822eead484acda3875fe6a4d95
RUN if [[ "${INSTALL_DOPPLER}" == "true" ]]; then \
      case "$(dpkg --print-architecture)" in \
        amd64) a=amd64; sha="${DOPPLER_SHA256_AMD64}" ;; \
        arm64) a=arm64; sha="${DOPPLER_SHA256_ARM64}" ;; \
        *) echo "arquitectura no soportada"; exit 1 ;; \
      esac \
   && f="doppler_${DOPPLER_VERSION}_linux_${a}.tar.gz" \
   && cd /tmp \
   && curl -fsSLO --retry 3 "https://github.com/DopplerHQ/cli/releases/download/${DOPPLER_VERSION}/${f}" \
   && echo "${sha}  ${f}" | sha256sum -c - \
   && tar -xzf "${f}" -C /usr/local/bin doppler \
   && rm -f "${f}" \
   && doppler --version; \
    fi

# Antigravity CLI (agy): SIEMPRE la última al construir. Decisión: Google no publica un listado de versiones ni
# URLs predecibles (el bucket no se puede listar y cada build lleva un id impredecible), así que no se fija.
# Su instalador verifica el SHA-512 del manifiesto (instala en ~/.local/bin; se mueve a /usr/local/bin para que
# no lo oculte el volumen ai_home). "./setup.sh update" (sin caché) la renueva.
# fetch-script.sh: el CDN de Google a veces entrega el instalador en gzip sin avisar
# Apagado por defecto (285 MB y el único sin versión fijada): quien lo use lo instala dentro del workspace, sin root,
# con "curl -fsSL https://antigravity.google/cli/install.sh | bash" (queda en ~/.local/bin, en el volumen).
ARG INSTALL_AGY=false
COPY --chmod=755 config/fetch-script.sh /tmp/fetch-script.sh
RUN if [[ "${INSTALL_AGY}" == "true" ]]; then \
      tmp_home="$(mktemp -d)" \
   && /tmp/fetch-script.sh https://antigravity.google/cli/install.sh | HOME="$tmp_home" bash \
   && install -m 755 "$tmp_home/.local/bin/agy" /usr/local/bin/agy \
   && rm -rf "$tmp_home" \
   && ls -l /usr/local/bin/agy; \
    fi \
 && rm -f /tmp/fetch-script.sh

# ---------------------------------------------------------------------------
# 7b. Herramientas extra (Moshi, binarios propios...) -> config/extra-root.sh
# ---------------------------------------------------------------------------
COPY --chmod=755 config/extra-root.sh /tmp/extra-root.sh
RUN /tmp/extra-root.sh && rm -f /tmp/extra-root.sh

# ---------------------------------------------------------------------------
# 8. Entorno para sesiones SSH y scripts del workspace
# ---------------------------------------------------------------------------
COPY config/env.sh   /etc/ai-workspace/env.sh
COPY config/zshrc    /etc/ai-workspace/zshrc
COPY config/AGENTS.md /etc/ai-workspace/AGENTS.md
COPY config/seed-guide.sh /etc/ai-workspace/seed-guide.sh
COPY config/autostart.sh /etc/ai-workspace/autostart.sh
COPY --chown=${USER_UID}:${USER_GID} config/skel/zshrc /etc/skel-ai/.zshrc
COPY config/sshd-ai-workspace.conf /etc/ssh/sshd_config.d/10-ai-workspace.conf
COPY --chmod=755 config/ws-doctor /usr/local/bin/ws-doctor
COPY --chmod=755 config/ws-tools /usr/local/bin/ws-tools
COPY --chmod=755 config/devdb /usr/local/bin/devdb
COPY --chmod=755 entrypoint.sh /usr/local/bin/entrypoint.sh

# ENV de Docker no llega a sesiones SSH: se carga para bash (login) y zsh (siempre)
RUN ln -sf /etc/ai-workspace/env.sh /etc/profile.d/10-ai-workspace.sh \
 && echo '. /etc/ai-workspace/env.sh' >> /etc/zsh/zshenv \
 && echo '. /etc/ai-workspace/env.sh' >> /etc/bash.bashrc \
 && echo '[[ -r /etc/ai-workspace/zshrc ]] && source /etc/ai-workspace/zshrc' >> /etc/zsh/zshrc \
 && sed -i "s/^AllowUsers .*/AllowUsers ${USERNAME}/" /etc/ssh/sshd_config.d/10-ai-workspace.conf

# ---------------------------------------------------------------------------
# 9. CLIs de agentes (las que más cambian): solo su versión fijada entra en la imagen, en tools.lock.
#    "ws-tools sync" las instala como "ai" en ~/.npm-global (el entrypoint lo corre al arrancar).
#    Subir una de estas versiones solo cambia estas últimas capas (unos KB).
# ---------------------------------------------------------------------------
ARG INSTALL_CLAUDE=true
ARG INSTALL_PI=true
ARG INSTALL_OPENCODE=false
ARG CLAUDE_CODE_VERSION=2.1.296
ARG PI_VERSION=1.6.0
ARG OPENCODE_VERSION=1.19.0
RUN { echo "# Generado al construir la imagen: CLIs de agentes que instala \"ws-tools sync\" (bin|paquete npm|versión)"; \
      if [[ "${INSTALL_CLAUDE}" == "true" ]];   then echo "claude|@anthropic-ai/claude-code|${CLAUDE_CODE_VERSION:-latest}"; fi; \
      if [[ "${INSTALL_PI}" == "true" ]];       then echo "pi|@earendil-works/pi-coding-agent|${PI_VERSION:-latest}"; fi; \
      if [[ "${INSTALL_OPENCODE}" == "true" ]]; then echo "opencode|opencode-ai|${OPENCODE_VERSION:-latest}"; fi; \
    } > /etc/ai-workspace/tools.lock \
 && cat /etc/ai-workspace/tools.lock

# Guía para agentes: anexa los componentes realmente incluidos en esta imagen
RUN yn() { [[ "$1" == "true" ]] && echo sí || echo no; } \
 && { echo; echo "## Componentes incluidos en esta imagen"; echo; \
      echo "- Claude Code: $(yn "${INSTALL_CLAUDE}") (se instala en ~/.npm-global con ws-tools sync)"; \
      echo "- Pi: $(yn "${INSTALL_PI}") (se instala en ~/.npm-global con ws-tools sync)"; \
      echo "- opencode: $(yn "${INSTALL_OPENCODE}") (se instala en ~/.npm-global con ws-tools sync)"; \
      echo "- Playwright (playwright, playwright-cli, playwright-mcp): $(yn "${INSTALL_PLAYWRIGHT}")"; \
      echo "- Gentle AI: $(yn "${INSTALL_GENTLE_AI}")"; \
      echo "- Antigravity (agy): $(yn "${INSTALL_AGY}")"; \
      echo "- Herdr: $(yn "${INSTALL_HERDR}")"; \
      echo "- Doppler: $(yn "${INSTALL_DOPPLER}")"; \
      echo "- Servidor PostgreSQL en la imagen: $(yn "${INSTALL_PG_SERVER}") (si no, usa devdb install postgres)"; \
      echo "- sqlcmd (SQL Server tools): $(yn "${INSTALL_MSSQL_TOOLS}")"; \
    } >> /etc/ai-workspace/AGENTS.md

# Versiones fijadas que contiene esta imagen: "./setup.sh tools" las lee. Para claude-code, pi y opencode es la versión
# fijada en tools.lock; la instalada está en ~/.npm-global (puede ser más nueva: "ws-tools status").
# (UV_VERSION se declara antes del primer FROM; aquí se vuelve a declarar para verla en esta etapa.)
ARG UV_VERSION
LABEL org.ai-workspace.versions="claude-code=${CLAUDE_CODE_VERSION},pi=${PI_VERSION},opencode=${OPENCODE_VERSION},pnpm=${PNPM_VERSION},playwright=${PLAYWRIGHT_VERSION},playwright-cli=${PLAYWRIGHT_CLI_VERSION},playwright-mcp=${PLAYWRIGHT_MCP_VERSION},uv=${UV_VERSION},mise=${MISE_VERSION},herdr=${HERDR_VERSION},gentle-ai=${GENTLE_AI_VERSION},doppler=${DOPPLER_VERSION}"

ENV WORKSPACE_USER=${USERNAME}
WORKDIR /workspace
EXPOSE 22 60000-60010/udp

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --start-interval=2s --retries=3 \
  CMD bash -c '</dev/tcp/127.0.0.1/22' || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
