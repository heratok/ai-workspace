# Imagen y herramientas

[← Volver al README](../README.md)

## Qué trae la imagen

Todo esto queda instalado al construir la imagen; no hay que instalar nada a mano:

| Categoría | Herramientas |
|---|---|
| Git y GitHub | `git`, `git-lfs`, `gh` (GitHub CLI, desde su repo oficial) |
| Lenguajes | Node 24 (`npm`, `pnpm` fijado con `PNPM_VERSION`, `yarn` vía `corepack`), Python 3 (`uv`, `venv`), `mise` para Go, Rust, Java, otras versiones de Node/Python, etc. (sin root) |
| Compilación | `build-essential`, `pkg-config`, `make`, `libpq-dev` (para módulos nativos de npm y pip) |
| Bases de datos | Clientes `psql`/`pg_dump` 17, `sqlite3`, `redis-cli`, `mariadb`/`mysql`. **Servidores bajo demanda sin root:** `devdb install postgres` y `devdb install redis`. `sqlcmd`/`bcp` opcionales |
| Secretos | **Doppler CLI** (`doppler login`, `doppler run -- …`) |
| Agentes / IA | Claude Code, Pi y opencode (opcional): se instalan en tu home al arrancar, ver [CLIs de agentes](#clis-de-agentes-claude-code-pi-opencode). En la imagen: **Gentle AI**, **Herdr**, Playwright, **playwright-cli** y **playwright-mcp**; su Chromium se descarga a tu home al arrancar (no hace falta Google Chrome). **Antigravity CLI (agy)**: opcional, ver [abajo](#gentle-ai-y-antigravity-cli-agy) |
| CLI | `zsh`, `fzf`, `rg`, `fd`, `bat`, `jq`, `tree`, `htop`, `tmux`, `vim`, `nano`, `direnv`, `shellcheck`, `mosh` |

```bash
gh auth login        # una vez, dentro del workspace; el token queda en ~/.config/gh (volumen ai_home)
gh repo clone org/repo /workspace/repo
```

`sshd` no acepta el reenvío del agente (`ssh -A`): cualquier proceso del workspace, como un agente o un paquete npm, podría firmar con las claves de tu PC. Para `git push` usa `gh auth login` (token en el volumen) o una clave propia del workspace (`ssh-keygen` dentro, registrada como deploy key).

## Bases de datos dentro del workspace, sin root

La imagen **no trae servidores de bases de datos**. Cuando necesites uno, lo instalas dentro del workspace, sin root y sin reconstruir la imagen, con `devdb`:

```bash
devdb install postgres 17 pgvector   # versión y extensiones opcionales (13–18 vía PGDG)
devdb install redis
devdb installed                      # qué hay instalado
devdb start [postgres|redis|all]     # la primera vez crea el cluster y la base de datos "dev"
devdb status | stop | restart | logs
devdb psql                           # o simplemente: psql
devdb enable all                     # arranque automático con el contenedor
devdb uninstall postgres|redis       # borra los binarios; los datos se conservan
devdb tunnel                         # conectar DBeaver o Power BI desde tu PC
```

**Cómo instala sin root:**

1. `apt-get update` y `apt-get download` con un estado de apt propio en `~/.cache/devdb/apt`, usando los repos oficiales (PGDG y Debian) ya configurados en la imagen.
2. Descarga solo los paquetes pedidos y las librerías `lib*` que **falten** en la imagen.
3. Los extrae con `dpkg-deb -x` en `~/.local/opt/devdb/<servicio>`.
4. `devdb` arma el `LD_LIBRARY_PATH` automáticamente al ejecutar cada binario.

| | PostgreSQL | Redis |
|---|---|---|
| Dirección | `127.0.0.1:5432`, usuario `ai`, base de datos `dev` | `127.0.0.1:6379` |
| Variables ya definidas | `PGHOST`, `PGUSER`, `PGDATABASE`, `DATABASE_URL` | `REDIS_URL` |
| Binarios | `~/.local/opt/devdb/postgresql-<ver>` | `~/.local/opt/devdb/redis` |
| Datos | `~/.local/share/devdb/postgres` | `~/.local/share/devdb/redis` |

- **Persistencia:** binarios y datos quedan en el volumen `ai_home`, así que se conservan al reconstruir la imagen.
- **Seguridad:** solo escuchan en `127.0.0.1` y usan autenticación `trust` local. Es solo para desarrollo.
- **Desde tu PC:** `ssh -N -L 5432:127.0.0.1:5432 ai@ai-workspace` y luego conecta tu cliente a `localhost:5432`.
- **Servidor ya incluido en la imagen:** pon `INSTALL_PG_SERVER=true` en `.env` y ejecuta `./setup.sh update`. `devdb` lo detecta solo.

### SQL Server (la única excepción)

SQL Server no puede correr sin root dentro del workspace. Si lo necesitas, va en un contenedor aparte (opcional):

```bash
# en .env
COMPOSE_PROFILES=mssql
INSTALL_MSSQL_TOOLS=true     # agrega sqlcmd/bcp a la imagen
# luego
./setup.sh install
# dentro del workspace
sqlcmd -C -Q "SELECT @@VERSION"   # ya vienen SQLCMDSERVER, SQLCMDUSER y SQLCMDPASSWORD
```

Solo funciona en servidores x86_64 y necesita unos 2 GB de RAM. La contraseña la genera `setup.sh`.

## Instalar herramientas

Todo lo que instalas **sin root** queda en `ai_home`, así que sobrevive a `update` y a `uninstall` (pero no a `uninstall --all`). Lo que quieras para todo el equipo en cada instalación nueva, agrégalo a la imagen.

| Necesito… | Dónde / cómo | ¿Root? |
|---|---|---|
| Un paquete apt | Agregarlo a `config/packages.apt` y luego `update` | En el build |
| Un binario externo | Agregarlo a `config/extra-root.sh` y luego `update` | En el build |
| Una herramienta npm fija para todos | `NPM_EXTRA_PACKAGES` en `.env` y luego `update` | En el build |
| Una herramienta npm puntual o una actualización | `npm i -g pkg` (queda en `~/.npm-global`) | No |
| Una herramienta Python | `uv tool install ruff` (queda en `~/.local/bin`) | No |
| Otra versión de Node, Python o Go | `mise use -g node@22`, o un `.mise.toml` por repositorio | No |
| Otra versión del navegador de Playwright | `npx playwright install chromium` o `playwright-cli install-browser chromium` | No |
| Un servidor de base de datos (PostgreSQL, Redis) | `devdb install postgres 17` o `devdb install redis` | No |
| CLIs como binario (Go, Rust, Java, Terraform, kubectl, Bun, Deno…) | `mise use -g go@latest`, `mise use -g terraform`, `mise use -g bun` (busca con `mise registry`) | No |

### Guía para agentes

La imagen trae una guía corta (`/etc/ai-workspace/AGENTS.md`, fuente: `config/AGENTS.md`) que explica a los agentes qué se puede instalar sin root y cómo, qué falla y por qué, y qué componentes incluye esta imagen.

- En cada arranque, `entrypoint.sh` siembra `/workspace/AGENTS.md` (enlace a la guía) y `/workspace/CLAUDE.md` (importa la guía con `@`). Así Claude Code, opencode, Pi y otros la leen solos.
- Si esos archivos ya existen (incluso modificados), no se tocan. Nunca se escribe en `~/.claude`, `~/.config/opencode`, etc.
- Para leerla tú: `ws-doctor --guide`. `ws-doctor` avisa si falta.

### Login OAuth con callback en localhost

Algunas herramientas (pi, MCPs con OAuth, etc.) abren una URL de login cuyo `redirect_uri` es `http://localhost:PUERTO/...`. Ese `localhost` es el de **tu PC**, no el del contenedor donde espera la herramienta, así que el navegador termina en `ERR_CONNECTION_REFUSED`. El `sshd` corre dentro del contenedor (comparte red con el sidecar de Tailscale, sin puertos publicados en el host) y permite reenvío local (`AllowTcpForwarding local`: `ssh -L` sí; `-R`, el reenvío del agente y los túneles no), así que un túnel `ssh -L` desde tu PC llega al loopback del contenedor. El `PUERTO` aparece en el `redirect_uri` de la URL de login.

Tres métodos, en este orden:

- **A) Agregar el túnel sin reconectar.** Dentro de la sesión SSH pulsa `~C` (al inicio de una línea, tras Enter) y escribe `-L PUERTO:127.0.0.1:PUERTO`. Luego abre la URL de login en tu navegador. Sirve para puertos aleatorios.
- **B) Puerto fijo en `~/.ssh/config` (Windows: `%USERPROFILE%\.ssh\config`).** Para herramientas con puerto fijo, como pi (`53692`; `1455` al iniciar sesión con OpenAI/ChatGPT):

  ```
  Host ai-workspace
      HostName ai-workspace
      User ai
      LocalForward 53692 127.0.0.1:53692
      LocalForward 1455 127.0.0.1:1455
  ```

  Para un login puntual, sin tocar la config: `ssh -L 1455:127.0.0.1:1455 ai@ai-workspace` y lanza el login desde esa sesión. Si otro programa de tu PC ya usa el puerto (por ejemplo Codex CLI, que también usa `1455`), `ssh` avisa que no pudo hacer el bind: ciérralo antes. Para puertos aleatorios usa A o C.
- **C) Sin túnel (probar primero; verificado con pi y OpenAI/ChatGPT, no con todas las herramientas).** Tras autorizar, copia la URL completa de la barra de direcciones (la del error) y, dentro del contenedor y mientras la herramienta sigue esperando, ejecuta en otra terminal `curl '<url>'`. Usa comillas simples: sin ellas, el `&` corta la URL. Hazlo enseguida, porque el `code` es de un solo uso y vence en minutos. Funciona también con `mosh`.

Notas:

- **Tailscale no basta.** El `redirect_uri` lo fija el proveedor (OpenAI solo acepta `http://127.0.0.1:1455/...` para ese cliente), y no se puede cambiar por la IP 100.x ni por `ai-workspace`. Además, la herramienta suele escuchar solo en el loopback del contenedor, al que no se llega por la IP de Tailscale. Tailscale conecta las máquinas; el túnel o el `curl` del método C llevan la respuesta al loopback correcto.
- `mosh` no reenvía puertos: abre una sesión aparte con `ssh -N -L PUERTO:127.0.0.1:PUERTO ai@ai-workspace`.
- No lo necesitan `gh auth login`, `doppler login` ni `agy` (usan flujos de código o pegado).
- `ws-doctor` comprueba que el reenvío de puertos esté habilitado.

### Instaladores `curl | sh` (opencode, bun, deno, rust…)

Funcionan **sin root**: escriben en tu home, y esas carpetas ya están en el `PATH` y se conservan en `ai_home`.

```bash
curl -fsSL https://opencode.ai/install | bash      # -> ~/.opencode/bin/opencode
curl -fsSL https://bun.sh/install | bash           # -> ~/.bun/bin
curl -fsSL https://sh.rustup.rs | sh -s -- -y      # -> ~/.cargo/bin
```

Si un instalador pide `sudo` o escribe en `/usr/local`, no va a funcionar como `ai`. En ese caso usa `mise`, `npm i -g` o `uv tool`, o agrégalo a la imagen en `config/extra-root.sh`. Para tener opencode en todos los workspaces del equipo, actívalo en `./setup.sh components`.

### Herdr (incluido)

[Herdr](https://herdr.dev) mantiene las terminales de los agentes vivas aunque cierres SSH, y desde cualquier dispositivo retomas donde ibas:

```bash
herdr          # abre o retoma tus sesiones de agentes (Claude Code, opencode, Pi…)
```

El servidor de Herdr arranca solo con el contenedor, como el usuario `ai`. Así lo encuentran sus clientes, como [Ovis](https://github.com/devswha/ovis) en el móvil o el navegador, sin que abras una sesión SSH, y `herdr` por SSH se conecta a ese mismo servidor. Se detiene limpio al apagar el contenedor. Para desactivarlo, pon `HERDR_AUTOSTART=false` en el `.env` y ejecuta `./setup.sh update`. Si no arranca, el motivo queda en `~/.config/herdr/herdr-autostart.log`.

Se instala en `/usr/local/bin` desde el binario de la versión fijada (`HERDR_VERSION`), verificado con su SHA-256; no se ejecuta ningún instalador descargado en el momento (ver [versiones fijadas](configuracion.md#versiones-fijadas-de-la-imagen)). Se actualiza con `./setup.sh update`, o solo para ti con `herdr update`, sin root (ver [herramientas que se actualizan solas](#herramientas-que-se-actualizan-solas)).

### Gentle AI y Antigravity CLI (agy)

```bash
gentle-ai          # configurador interactivo: agentes, memoria (Engram), skills y flujos
gentle-ai doctor   # diagnóstico, sin cambios

agy                # Antigravity CLI. La primera vez muestra una URL: ábrela en tu PC,
                   # aprueba con tu cuenta Google y pega el código (tienes ~30 s)
```

- Gentle AI se instala desde el binario de la versión fijada (`GENTLE_AI_VERSION`), verificado con el SHA-256 de su arquitectura fijado en el repo (`GENTLE_AI_SHA256_AMD64` / `_ARM64`). `gentle-ai upgrade` lo actualiza sin root (ver abajo).
- Gentle AI escribe su configuración en tu home (`~/.claude`, configuración de opencode, etc.), dentro del volumen `ai_home`.
- **Gentle-Shell: usa "On my existing Pi", no "Separate install".** "Separate install" aísla cada proceso en una unidad transitoria de systemd del usuario (`systemd-run --user`), y el contenedor no tiene systemd (PID 1 es `docker-init`, sin `/run/user/UID`). Por eso falla con `the delegated unit launch probe failed: set XDG_RUNTIME_DIR …`. Exportar `XDG_RUNTIME_DIR` no lo arregla. Elige **On my existing Pi** (reutiliza el Pi del workspace) o instala por CLI con `gentle-ai install --agent pi`. CodeGraph solo está disponible con "Separate install", así que en el workspace queda apagado. `ws-doctor` lo informa en la sección "Gentle AI (Gentle-Shell)".
- **Instalar agy:** no viene en la imagen por defecto (pesa 285 MB y es el único componente sin versión fijada). Instálalo dentro del workspace, sin root, con `curl -fsSL https://antigravity.google/cli/install.sh | bash`: queda en `~/.local/bin` (volumen `ai_home`), así que sobrevive a los `update`. Vuelve a correr ese comando para actualizarlo. Para incluirlo en la imagen de todos, márcalo en `./setup.sh components` (`INSTALL_AGY=true`); en ese caso la imagen se construye en el servidor en vez de bajar la publicada.
- **agy en un servidor sin navegador:** también puedes hacer login en tu PC y copiar `~/.gemini/antigravity-cli/antigravity-oauth-token` a la misma ruta dentro del workspace.

### Herramientas que se actualizan solas

`gentle-ai upgrade` y `herdr update` reemplazan su propio binario. La imagen los trae en `/usr/local/bin`, que es de root, así que al arrancar el contenedor cada uno tiene una **copia tuya en `~/.local/bin`**, que va primero en el `PATH`. Sus actualizadores reescriben esa copia sin root, y la versión nueva queda en tu home (volumen `ai_home`).

- Si la copia falta o la imagen trae una versión **más nueva** que la tuya (después de un `./setup.sh update`), se reemplaza.
- Si tu copia es **igual o más nueva**, se conserva: un reinicio no deshace tu actualización. Por lo mismo, un `./setup.sh rollback` a una imagen más vieja no baja tu copia.
- Una prerelease (por ejemplo `0.9.5-rc.1`) cuenta como anterior a su versión final. Si no se puede leer la versión de tu copia, se conserva y el arranque lo avisa en el log.
- Para volver a la versión de la imagen: `rm ~/.local/bin/gentle-ai` (o `herdr`) y reinicia el contenedor.

**Claude Code, Pi y opencode** no están en la imagen: viven en tu `~/.npm-global` (ver [CLIs de agentes](#clis-de-agentes-claude-code-pi-opencode)), así que `claude update` y `pi update` funcionan sin root y sin copias. `pi update` usa `PI_SELF_UPDATE_COMMAND` (definida en `config/env.sh`).

### CLIs de agentes (Claude Code, Pi, opencode)

Son las herramientas que más cambian, así que la imagen solo trae su **versión fijada** (`CLAUDE_CODE_VERSION`, `PI_VERSION`, `OPENCODE_VERSION`) en `/etc/ai-workspace/tools.lock`. Al arrancar el contenedor, `ws-tools sync` las instala como `ai` en `~/.npm-global` (volumen `ai_home`). Subir una de esas versiones solo cambia las últimas capas de la imagen (unos KB): ya no se reconstruye ni se vuelve a descargar todo.

```bash
ws-tools status   # versión fijada, instalada y estado de cada una
ws-tools sync     # instala lo que falta o es más viejo que la versión fijada
```

- **Primer arranque:** se descargan en segundo plano (1 o 2 minutos); `sshd` no espera. Si entras antes, `ws-doctor` las marca como pendientes.
- **Sin red:** el contenedor arranca igual. Se reintenta en el próximo arranque, o ejecuta `ws-tools sync` a mano. Log: `~/.config/ai-workspace/tools-sync.log`.
- **Tu versión manda si es más nueva:** si actualizaste con `claude update` o `pi update`, un reinicio no la baja. Una instalación cortada (sin `package.json` legible) se reinstala.
- **Volver a la fijada:** `npm rm -g @anthropic-ai/claude-code` (o `@earendil-works/pi-coding-agent`, `opencode-ai`) y `ws-tools sync`.
- **Para todo el equipo:** sube la versión con `./setup.sh tools` (o en el `.env`) y ejecuta `./setup.sh update`.

### Procesos que arrancan con el contenedor (autostart.d)

En el contenedor no hay systemd ni cron, y `entrypoint.sh` es de root. Para que un proceso tuyo (un loop de datos, un worker, un watchdog) vuelva solo después de reiniciar el contenedor, pon un ejecutable en `~/.config/ai-workspace/autostart.d/`:

```bash
mkdir -p ~/.config/ai-workspace/autostart.d
ln -s /workspace/mi-proyecto/scripts/live_loop.sh ~/.config/ai-workspace/autostart.d/10-live-loop
```

- Al arrancar el contenedor, cada ejecutable recibe `start`, en orden por nombre (usa prefijos `10-`, `20-`…). Al apagarlo recibe `stop`, en orden inverso y antes de que se detengan PostgreSQL y Redis.
- Corre como `ai`, con el mismo entorno que una sesión SSH, desde `~`.
- `start` debe dejar el proceso en segundo plano y terminar rápido. Cada llamada tiene 20 s, y todo el bloque 90 s al arrancar y 15 s al apagar. Un script que se cuelga se mata y el contenedor arranca igual.
- La salida y los fallos quedan en `~/.config/ai-workspace/autostart.log` (se rota al pasar 1 MB). Para desactivar uno, bórralo de la carpeta o quítale el permiso de ejecución.
- Esto resuelve que el proceso **arranque**, no que **funcione**: un loop vivo que no escribe datos sigue pasando inadvertido. Haz que tu `status` revise la fecha del último dato, no solo el PID.

### Doppler (secretos)

La CLI de [Doppler](https://docs.doppler.com) evita dejar API keys y contraseñas en archivos `.env` dentro de los proyectos.

```bash
doppler login                 # una vez, dentro del workspace; muestra un código o link para aprobar en el navegador
cd /workspace/mi-proyecto
doppler setup                 # elige proyecto y config (dev, stg…)
doppler run -- npm run dev    # inyecta los secretos como variables de entorno
```

- La sesión queda en `~/.doppler` (volumen `ai_home`), así que no repites el login al reconstruir.
- **Sin login (agentes o automatizaciones):** pon un *service token* de solo lectura en `DOPPLER_TOKEN` en el `.env` y ejecuta `./setup.sh update`.

### Playwright para agentes

```bash
playwright-cli open https://example.com     # navegador headless con el Chromium del workspace
playwright-cli snapshot                     # árbol de elementos para el agente
playwright-cli click e12 && playwright-cli close
claude mcp add playwright -- playwright-mcp # registrar el servidor MCP en Claude Code
```

`PLAYWRIGHT_MCP_BROWSER=chromium` ya viene definido, así que no intenta usar Google Chrome, que necesitaría root.

La imagen trae las librerías de sistema de Chromium, pero no el navegador (~680 MB): `ws-tools sync` lo descarga a `~/.cache/ms-playwright` (volumen `ai_home`) en el primer arranque, en segundo plano, junto con las CLIs de agentes. Hasta que termine, Playwright no tiene navegador; `ws-tools status` muestra si ya está y `ws-tools sync` lo reintenta si falló (por ejemplo, sin red). Cuando se sube la versión de Playwright, el siguiente arranque baja la revisión nueva y Playwright borra la que ya no usa.

Se descarga solo el navegador que usa cada herramienta: el Chromium completo para `playwright-cli` y `playwright-mcp`, y el `chromium-headless-shell` para la librería `playwright` en modo headless (lo normal en un servidor). Si necesitas el Chromium completo con la librería (por ejemplo, `channel: 'chromium'`), descárgalo con `playwright install --no-shell chromium`.
