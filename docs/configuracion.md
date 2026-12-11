# Referencia de configuración

[← Volver al README](../README.md)

## Configuración

### Variables del `.env`

El archivo `.env` lo crea `setup.sh` con permisos 600. La plantilla documentada está en `env.example`. **No subas `.env` a git.** Cada instancia tiene el suyo.

Si cambias una variable de la imagen (`NODE_*`, `NPM_*`, `INSTALL_*`, `PG_*`, `USER_*`), ejecuta `./setup.sh update`.

**Instancia y red**

| Variable | Por defecto | Descripción |
|---|---|---|
| `AIWS_INSTANCE` | *(vacía = principal)* | Alias de la instancia. Lo escribe `setup.sh`; no lo cambies después de instalar. `AIWS_NAME` y `AIWS_VOL_PREFIX` se derivan de él y también los escribe `setup.sh` |
| `TS_AUTHKEY` | *(vacía)* | Auth key de Tailscale (`tskey-auth-...`), **de un solo uso y de vida corta**. Si está vacía, el script la pide o da un link de login. Se borra del `.env` tras registrar el nodo y los contenedores se recrean para que desaparezca del todo (ver [Auth key de Tailscale](#auth-key-de-tailscale)); solo vuelve a pedirse si borras el volumen `ai_ts_state` |
| `TS_HOSTNAME` | `ai-workspace` (con alias: `ai-workspace-<alias>`) | Nombre del equipo en la tailnet (y en MagicDNS) |
| `TS_EXTRA_ARGS` | *(vacía)* | Argumentos extra de `tailscale up`, por ejemplo `--advertise-tags=tag:ai-workspace` |
| `TS_IMAGE_TAG` | `v1.104.1` | Versión de la imagen `tailscale/tailscale` (fijada en el repo; se sube con `./setup.sh tools`). Ponla en el `.env` solo si necesitas otra |
| `DNS_SERVER` | `1.1.1.1` | DNS que usan los contenedores para salir a internet |
| `TZ` | `America/Bogota` | Zona horaria de los servicios |

**Usuario y recursos** (ver [Recursos](#recursos-por-instancia-memoria-y-cpus))

| Variable | Por defecto | Descripción |
|---|---|---|
| `USER_UID` / `USER_GID` | `1000` | Deben coincidir con el dueño actual del volumen `ai_home` |
| `FIX_OWNERSHIP` | `false` | Ponla en `true` **una sola vez** si cambiaste el UID o GID; hace un `chown` recursivo del home y del workspace |
| `HERDR_AUTOSTART` | `true` | Arranca el servidor de [Herdr](herramientas.md#herdr-incluido) con el contenedor; `false` lo desactiva |
| `MEM_LIMIT` / `CPUS` | `8g` / `4` | Topes de memoria y CPUs del workspace. En una instalación nueva se sugieren según el servidor |
| `SHM_SIZE` / `PIDS_LIMIT` | `2gb` / `2048` | Memoria compartida (`/dev/shm`) y máximo de procesos |
| `MSSQL_MEM_LIMIT` | `4g` | Tope de memoria del contenedor de SQL Server |
| `TS_MEM_LIMIT` / `TS_PIDS_LIMIT` | `256m` / `256` | Topes de memoria y procesos del sidecar de Tailscale (usa ~25 MB: no hace falta subirlos) |

**Imagen y componentes** (requieren `update`)

| Variable | Por defecto | Descripción |
|---|---|---|
| `NODE_MAJOR` | `24` | Versión mayor de Node.js |
| `NODE_VERSION` | *(vacía = última del major)* | Versión exacta de Node (p. ej. `24.11.1`) para builds reproducibles |
| `INSTALL_CLAUDE` / `INSTALL_PI` / `INSTALL_OPENCODE` / `INSTALL_AGY` / `INSTALL_GENTLE_AI` / `INSTALL_PLAYWRIGHT` | `true` (opencode y agy: `false`) | Componentes de la imagen. Elígelos con `./setup.sh components` |
| `INSTALL_PLAYWRIGHT_BROWSERS` | `true` | Incluye las librerías de Chromium en la imagen y descarga el navegador a `~/.cache/ms-playwright` en el primer arranque (`ws-tools sync`) |
| `INSTALL_HERDR` | `true` | Incluye [Herdr](https://herdr.dev) |
| `INSTALL_DOPPLER` | `true` | Incluye la CLI de Doppler |
| `NPM_EXTRA_PACKAGES` | *(vacía)* | CLIs npm adicionales para todo el equipo, separadas por espacio (p. ej. `@openai/codex`) |

**Bases de datos y secretos**

| Variable | Por defecto | Descripción |
|---|---|---|
| `PG_MAJOR` | `17` | Versión de PostgreSQL (cliente, y servidor si se hornea) en la imagen. Si cambias de versión mayor, los datos existentes requieren `pg_upgrade` o un dump y restore |
| `INSTALL_PG_SERVER` | `false` | `false`: la base se instala bajo demanda con `devdb install` (recomendado). `true`: el servidor ya viene en la imagen |
| `PG_EXTENSIONS` | `pgvector` | Solo aplica con `INSTALL_PG_SERVER=true`. Con `devdb` se indican al instalar: `devdb install postgres 17 pgvector postgis-3` |
| `COMPOSE_PROFILES` | *(vacía)* | Contenedores extra opcionales. Hoy solo existe `mssql` |
| `MSSQL_SA_PASSWORD` | *(vacía = se genera)* | Contraseña del usuario `sa` de SQL Server |
| `INSTALL_MSSQL_TOOLS` | `false` | `true` agrega `sqlcmd` y `bcp` a la imagen |
| `DOPPLER_TOKEN` | *(vacía)* | Service token de Doppler para usar `doppler run` sin `doppler login` |

### Auth key de Tailscale

Crea la clave **de un solo uso** (*Reusable: no*), con caducidad corta (24 h: lo que dura la instalación) y con el tag `tag:ai-workspace`. Con tag el nodo **no vence**, así que no necesitas una clave reusable: si algún día reinstalas (borras el volumen `ai_ts_state`), generas otra.

La clave se pasa al contenedor como variable de entorno, así que **`docker inspect` la muestra en claro** mientras ese contenedor exista: borrarla del `.env` no la quita del contenedor ya creado. `setup.sh` lo hace al terminar el registro (la quita del `.env` y recrea los contenedores) y entonces desaparece del entorno. Para comprobarlo o limpiarlo a mano, desde la carpeta del repo:

```bash
docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' ai-workspace-ts | grep -E '^TS_AUTHKEY=.+'   # no debe mostrar nada (vacía está bien)
# Si la muestra: deja TS_AUTHKEY vacía en el .env y recrea (el workspace comparte la red del sidecar)
docker compose up -d --force-recreate
```

Si la clave estuvo expuesta (por ejemplo en un `docker inspect` que compartiste), revócala en https://login.tailscale.com/admin/settings/keys. Una clave de un solo uso ya no sirve después del registro.

### Recursos por instancia (memoria y CPUs)

Cada instancia tiene sus propios **topes**, guardados en su `.env`: `MEM_LIMIT`, `CPUS`, `SHM_SIZE`, `PIDS_LIMIT` y `MSSQL_MEM_LIMIT`. Son máximos, **no reservas**: una instancia que no usa su memoria no se la quita a las demás. Por eso la suma de los topes puede superar la RAM del servidor; solo habría problema si varias instancias llegaran a usarlos a la vez (`aiws ls` y `aiws resources` muestran la suma frente a la RAM y avisan).

**Al instalar**, con tus valores:

```bash
curl -fsSL https://raw.githubusercontent.com/heratok/ai-workspace/main/install.sh | bash -s -- --mem 4g --cpus 2
```

Si no los indicas, en una instancia **nueva** `setup.sh` sugiere valores según la RAM del servidor, sus CPUs y cuántas instancias hay ya: `(RAM - 2g para el servidor) / (instancias + 1)`, entre 2g y 8g, y como máximo 4 CPUs. Con terminal pregunta `Memoria máxima [3g]` y `CPUs [2]` (Enter acepta la sugerencia); sin terminal aplica la sugerencia y la muestra. Nunca se cambian solos los valores de una instancia que ya existe.

**Cambiar después, sin reconstruir** (solo se recrean los contenedores de esa instancia):

```bash
./setup.sh resources                              # límites actuales y uso real (docker stats)
./setup.sh resources --mem 4g --cpus 2            # cambia y aplica
./setup.sh resources --shm 1g --pids 4096         # /dev/shm y máximo de procesos
./setup.sh resources --mem 4g --no-apply          # solo guarda en .env
./setup.sh resources --set                        # pregunta cada valor (Enter conserva el actual)

aiws resources                                    # tabla de todas: límites, uso real y totales del servidor
aiws resources santiago --mem 4g --cpus 2         # cambia una instancia desde cualquier carpeta
```

Validaciones: memoria y `/dev/shm` como `512m`, `4g` o `1.5g` (sin distinguir mayúsculas); memoria mínima `1g` (con menos de `2g` avisa: Chromium/Playwright); CPUs un número positivo que no supere las del servidor; procesos un entero de al menos `256`. Si algún valor es inválido no se cambia nada.

Fijos en `docker-compose.yml` (no van en `.env`): los logs de Docker de cada servicio tienen tope de 3 archivos de 10 MB (`json-file`), y al detener el workspace (`docker stop`, `docker compose stop` o `down`) tiene 30 s (`stop_grace_period`) para apagar limpio PostgreSQL y Redis de `devdb` antes que sshd.

El sidecar de Tailscale también va endurecido: `cap_drop: ALL` y solo `NET_ADMIN` (interfaz `tailscale0` y rutas) y `NET_RAW` (reglas `iptables` de Tailscale), `no-new-privileges`, y sus propios topes `TS_MEM_LIMIT` / `TS_PIDS_LIMIT`. Las capacidades se midieron quitándolas una a una; si el sidecar falla con `Operation not permitted`, añade la capacidad concreta que falte, no vuelvas a los valores por defecto de Docker.

### Componentes: instala solo lo que necesitas

```bash
./setup.sh components      # o menú → 4) Elegir componentes
```

```
  1) [x] Claude Code       agente de Anthropic (claude)
  2) [x] Pi                agente pi-coding-agent
  3) [ ] opencode          agente opencode (opencode-ai)
  4) [ ] Antigravity CLI   agente de Google (agy, 285 MB; también se instala dentro del workspace)
  5) [x] Gentle AI         memoria y flujos para tus agentes (gentle-ai)
  6) [x] Herdr             sesiones de agentes persistentes (herdr)
  7) [x] Playwright        navegador para agentes (Chromium se descarga al arrancar, ~680 MB)
  8) [x] Doppler CLI       gestor de secretos (doppler)
  9) [ ] SQL Server tools  sqlcmd y bcp
  Escribe números para marcar/desmarcar (ej: 3 7), a=todos, n=ninguno, d=por defecto, Enter=guardar
```

- **Primera instalación:** el script pregunta *"¿Instalación completa o personalizada?"*. Si eliges la personalizada, muestra este menú.
- **Después:** cambia la selección cuando quieras. El script guarda en `.env` (`INSTALL_*=true/false`) y ofrece reconstruir. Lo que desmarcas desaparece de la imagen; tus datos no se tocan.
- **La base siempre viene:** git, gh, Node, Python/uv, mise, clientes de bases de datos, devdb, zsh y las herramientas de terminal.
- **Imagen publicada o build local:** con la selección por defecto, el servidor descarga la imagen que publica el CI. Si cambias algún componente, la imagen se construye en el servidor (ver [De dónde sale la imagen](operacion.md#de-dónde-sale-la-imagen)).

### Versiones fijadas de la imagen

Para que dos builds del mismo commit den la misma imagen, las herramientas llevan su versión fijada (en el `Dockerfile`, reenviada por `docker-compose.yml`; `env.example` las documenta **comentadas**). El valor por defecto sale del repo, así que `./setup.sh upgrade` te trae las versiones nuevas que el repo vaya fijando.

**Para usar otra versión solo en tu servidor**, usa `./setup.sh tools`: busca versiones nuevas, te muestra una tabla (en la imagen, fijada, última, origen) y guarda en tu `.env` lo que elijas; luego reconstruye con `./setup.sh update`. `./setup.sh tools --reset` quita esas versiones del `.env` y vuelve a las del repo. En la tabla, origen `.env` significa que esa versión es una elección de este servidor y el repo ya no la actualiza. `latest` en una variable de npm vuelve a flotar (no reproducible).

Una versión fijada distinta de la del repo hace que la imagen se construya en tu servidor en vez de descargar la publicada por el CI (ver [De dónde sale la imagen](operacion.md#de-dónde-sale-la-imagen)).

| Variable | Qué fija |
|----------|----------|
| `CLAUDE_CODE_VERSION`, `PI_VERSION`, `OPENCODE_VERSION`, `PNPM_VERSION` | CLIs de npm |
| `PLAYWRIGHT_VERSION`, `PLAYWRIGHT_CLI_VERSION`, `PLAYWRIGHT_MCP_VERSION` | Playwright y sus CLIs |
| `UV_VERSION`, `TS_IMAGE_TAG` | Etiqueta de la imagen de `uv` y de la de Tailscale |
| `MISE_VERSION`, `MISE_SHA256_AMD64`, `MISE_SHA256_ARM64` | `mise`: binario de la release fijada y el SHA-256 de cada arquitectura |
| `HERDR_VERSION`, `HERDR_SHA256_AMD64`, `HERDR_SHA256_ARM64` | Herdr: binario de la release y el SHA-256 de cada arquitectura |
| `GENTLE_AI_VERSION`, `GENTLE_AI_SHA256_AMD64`, `GENTLE_AI_SHA256_ARM64` | Gentle AI: tarball de la release y el SHA-256 de cada arquitectura |
| `DOPPLER_VERSION`, `DOPPLER_SHA256_AMD64`, `DOPPLER_SHA256_ARM64` | Doppler CLI: tarball de la release y el SHA-256 de cada arquitectura (ya no se instala del repo apt) |

`mise`, Herdr, Gentle AI y Doppler no se instalan ejecutando un script descargado en el momento: el build baja el archivo de esa release (`mise-*-linux-*`, `herdr-linux-*`, `gentle-ai_*`, `doppler_*`) y comprueba el SHA-256 de su arquitectura con `sha256sum -c`. **No cambies a mano** una versión ni sus checksums: usa `./setup.sh tools` (en un servidor) o `scripts/update-pins.sh` (en el repo), que mantienen la versión y sus dos SHA juntos y los calculan solos desde GitHub.

**Claves de los repos apt.** Las claves de GitHub CLI, PostgreSQL (PGDG) y Microsoft también se comprueban: el build descarga cada una y compara su huella (`gpg --show-keys --with-colons`) con la fijada en el `Dockerfile`; si no coincide, el build falla y muestra las dos huellas. No son variables del `.env` a propósito (un servidor no debe poder cambiar el valor que protege el build): si el proveedor rota su clave, se actualiza la huella en el `Dockerfile` en un PR.

**Imágenes base.** La base (`debian:13-slim`) y la de SQL Server (`mcr.microsoft.com/mssql/server`) van fijadas por digest (`…@sha256:…`), así que no flotan: Dependabot actualiza el digest en sus PR semanales (`.github/dependabot.yml`), y un salto de versión mayor de Debian se sigue migrando a propósito (`odd/tasks/debian-13-migration.md`). `uv` es la excepción: va con su etiqueta (`UV_VERSION`) y sin digest, porque con digest mandaría el digest y un `UV_VERSION` fijado en el `.env` de un servidor dejaría de aplicarse en silencio. Si fijas otra imagen de SQL Server en `MSSQL_IMAGE_TAG`, pon la referencia completa con su digest (el valor por defecto lo incluye).

En Herdr, mise, Gentle AI y Doppler la versión y sus dos checksums (`_SHA256_AMD64`/`_SHA256_ARM64`) son **un solo grupo**: el build usa la versión y el SHA que le pasan juntos, así que una versión distinta en el `.env` sin sus dos checksums haría fallar el build en `sha256sum -c` (y el `./setup.sh update` no terminaría). Si un `.env` viejo trae ese grupo incompleto, la migración `006` quita la versión y sus checksums y el servidor vuelve a la versión que fija el repo (avisa al hacerlo); para usar otra, pídenla con `./setup.sh tools`, que escribe el grupo completo.

**Para quien mantiene el repo**, `scripts/update-pins.sh` reescribe `Dockerfile`, `docker-compose.yml` y `env.example` (`--target repo`, por defecto) o solo el `.env` de un servidor (`--target env`, lo que usa `./setup.sh tools`):

```bash
scripts/update-pins.sh check               # compara lo fijado con lo último de cada herramienta
scripts/update-pins.sh list                # últimas 5 versiones estables de cada una (marca la fijada)
scripts/update-pins.sh choose herdr        # muestra las últimas 5 y te deja elegir cuál fijar
scripts/update-pins.sh set herdr 0.9.3     # fija una versión concreta (o "latest")
scripts/update-pins.sh latest              # fija la última estable de todas, sin preguntar
```

Si un paquete npm aparece como `deprecated` en `check` (y `latest`/`set latest` se niegan a fijarlo), lo más probable es que cambió de nombre: el paquete viejo deja de publicar y su "última versión" se congela. Pasó con Pi (`@mariozechner/pi-coding-agent` → `@earendil-works/pi-coding-agent`). Actualiza el nombre en `tool_spec` de `scripts/update-pins.sh` y en el `Dockerfile`.

Después revisa el cambio con `git diff` y abre un PR: el CI construye la imagen y comprueba que las herramientas funcionan. Solo `agy` (opcional, `INSTALL_AGY`) flota a propósito: siempre instala la última al construir, porque Google no publica un listado de versiones ni URLs predecibles (su bucket no se puede listar y cada build lleva un id impredecible). `./setup.sh update` la renueva.
