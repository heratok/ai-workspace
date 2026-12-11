# Desarrollo y migración

[← Volver al README](../README.md)

## Verificación automática (CI)

Cada push a `main`, cada pull request y la ejecución manual pasan por `.github/workflows/ci.yml`, que corre en `ubuntu-24.04`:

- **lint:** sintaxis de todos los scripts, ShellCheck (nivel `warning`, con la imagen `koalaman/shellcheck` fijada), las pruebas de `tests/` (multi-instancia, `aiws`, guía para agentes, descarga de instaladores, restauración de respaldos, `add-key` y `components`, `clean`/`rollback`/`uninstall`, bloqueo por instancia, versiones fijadas, `update-pins`, `tools` y migraciones, endurecimiento del compose, configuración de seguridad y documentación: `bash tests/<nombre>.test.sh`) y la validación del compose con los nombres de la instancia principal y de una con alias. En local, `bash tests/run-all.sh` corre todas las pruebas una tras otra y falla si alguna falla; los asserts comunes (`ok`, `nok`, `assert_*`, `run`) están en `tests/helpers/asserts.sh`.
- **security:** Hadolint sobre el `Dockerfile` (falla solo con errores) y Trivy sobre el repo (secretos, dependencias y configuración; HIGH/CRITICAL con corrección), ambos como contenedores con versión fija (súbela a mano: Dependabot no ve los `run:`). Las excepciones aceptadas están en `.hadolint.yaml` y `.trivyignore`, cada una con su motivo. El workflow corre además **cada lunes** (`schedule`) para detectar CVE nuevas sin cambios de código.
- **changes:** `scripts/ci-changes.sh` mira qué archivos cambió el push o el PR y decide si hacen falta los jobs pesados. **lint** y **security** corren siempre; **build** solo si cambia algo de la imagen (`Dockerfile`, `.dockerignore`, `entrypoint.sh`, `config/`, `docker-compose.yml` o las pruebas del contenedor) y **landing** solo si cambia `landing/`. Un cambio en `ci.yml` o en el propio filtro, la corrida del lunes, `workflow_dispatch` o una base que no se puede comparar (rama nueva, force push) corren todo. Así, un cambio solo de documentación pasa en un par de minutos en vez de reconstruir la imagen.
- **build:** construye la imagen completa y verifica que estén las herramientas (`claude`, `pi`, `playwright`, `herdr`, `doppler`, `gentle-ai`, etc.; `agy`, que es opcional, se prueba instalándolo dentro del workspace). Usa la caché de capas de GitHub Actions (`docker/build-push-action` con `type=gha`), así que un cambio en un script no reconstruye apt, Node ni Chromium; la corrida del lunes construye **sin caché** para recoger los parches del sistema. Después escanea la imagen con Trivy: **bloquea** si hay CVE CRITICAL con corrección (baseline medido: 0) e informa los HIGH sin bloquear (~40, en binarios Go de terceros como `gh` y `gentle-ai`). Los dos escaneos comparten el volumen Docker `trivy-cache`, así que la base de vulnerabilidades se descarga una sola vez por corrida.
- **publish:** solo en `main` (push y corrida del lunes) y después de **build**. Publica en `ghcr.io/heratok/ai-workspace` (paquete público) la imagen amd64 con dos etiquetas: `ctx-<hash>`, que calcula `scripts/image-tag.sh` a partir de `Dockerfile`, `.dockerignore`, `entrypoint.sh` y `config/` (la misma cuenta que hace `setup.sh` para saber qué descargar), y `latest`. Reconstruye desde la caché de capas que acaba de guardar **build**. Es el único job con `packages: write`; los PR nunca publican. La primera vez que se publica, el paquete puede quedar privado: en GitHub, *Packages → ai-workspace → Package settings → Change visibility → Public*.
- **landing:** `npm ci`, `npm run build` y `npm audit --audit-level=high` en `landing/` (Node 24): la landing compila y sus dependencias no tienen CVE HIGH/CRITICAL antes de llegar a `main`.

**Aviso temprano con las últimas versiones** (`.github/workflows/latest.yml`): todos los días (y a mano con *Run workflow*) pasa las versiones fijadas a las últimas con `scripts/update-pins.sh --report "$RUNNER_TEMP/pins.tsv" latest all`, solo en la copia del runner, sin commit. Ese `--report` deja el informe (una línea `CLAVE<TAB>antes<TAB>ahora` por cada valor que cambia) que el smoke publica como artefacto y que aplica el job siguiente; de ahí también salen las versiones que lista el issue cuando algo falla. Después construye la imagen sin caché con todos los componentes (opencode, agy y SQL Server tools incluidos) y corre `scripts/smoke-in-image.sh` dentro, como `ai`. Ese script comprueba que estén las herramientas, corre `ws-tools sync` como en el primer arranque, prueba `--version` de cada CLI de agente y abre Chromium con la librería `playwright` y con `playwright-cli`. Si falla, abre un issue ("Las últimas versiones de las herramientas rompen la imagen") con las versiones que cambiaron y los problemas encontrados, o comenta en el que ya está abierto; cuando vuelve a pasar, lo cierra. La imagen de prueba nunca se publica. Así, una versión nueva que rompe algo se ve antes de fijarla con `update-pins` o de que alguien la elija con `./setup.sh tools`.

**Checksums fijados** (`scripts/update-pins.sh`): mise, Herdr, Gentle AI y Doppler se bajan de su release de GitHub y el build los verifica contra un SHA256 fijado en el repo por arquitectura (`<HERRAMIENTA>_SHA256_AMD64` y `_ARM64`, declarados justo antes de su `RUN` en el `Dockerfile`, reenviados por `docker-compose.yml` y documentados en `env.example`). `set`, `latest` y `choose` fijan la versión y sus dos checksums juntos, tomados del `digest` que GitHub publica para cada archivo; si la release no lo publica, no se fija nada. `--report`, `apply` y `reset` tratan esas claves como las versiones. Para fijar otra herramienta así basta una línea en `sha_spec` (claves y nombre del archivo linux de cada arquitectura) y sus `ARG` y su `RUN` (`case` por arquitectura y `sha256sum -c`, como los demás), su línea del compose y su línea de `env.example` con el mismo patrón; `tests/pins.test.sh` (`SHA_TOOLS`) comprueba los cuatro lugares.

**PR automático con las versiones nuevas** (`latest.yml`, job `pins`): el propio smoke resuelve las últimas versiones con `scripts/update-pins.sh --report <archivo> latest all` y sube ese informe como artefacto (`pins-report`, un día de retención). El job `pins` solo corre si el smoke pasó, **baja el informe y fija exactamente esas versiones** con `scripts/update-pins.sh apply <archivo>`: nunca vuelve a preguntar cuál es "la última", así que una versión publicada entre el smoke y el PR no puede colarse en ese PR (entra en el del día siguiente, ya construida y probada). Si el informe trae valores distintos a los fijados, ese job sube los pines en la rama `bot/pin-bump` (siempre la misma, forzada en cada corrida: nunca hay dos PR abiertos) con un commit `chore(pins): ...` cuyo **mensaje** lista los cambios (`CLAVE: antes -> ahora`, con los `sha256` de mise, Herdr, Gentle AI y Doppler incluidos), y abre un PR contra `main` o actualiza el que ya está abierto. El **cuerpo** del PR es una tabla markdown (`| Variable | Antes | Ahora |`, también con los `sha256`) que enlaza la corrida que probó esas versiones: lo que el PR propone es exactamente lo que esa corrida construyó y probó. Si el informe está vacío no hay nada que subir, y si el smoke falló el job ni corre. Es el **único** job con `contents: write` y `pull-requests: write`; el smoke conserva `contents: read` e `issues: write` (solo publica el artefacto).

Para que ese PR lance el CI solo, crea un token **fine-grained** y guárdalo como secreto `PINS_BOT_TOKEN`:

1. GitHub → tu avatar → *Settings* → *Developer settings* → *Personal access tokens* → *Fine-grained tokens* → *Generate new token*.
2. *Repository access*: **Only select repositories** → `heratok/ai-workspace` (nada más).
3. *Permissions* → *Repository permissions*: **Contents: Read and write** y **Pull requests: Read and write**. El resto, sin tocar.
4. *Expiration*: corta (90 días va bien; apunta la fecha para renovarlo). *Generate token* y copia el valor: no se vuelve a mostrar.
5. En el repo: *Settings* → *Secrets and variables* → *Actions* → *New repository secret* → nombre `PINS_BOT_TOKEN`, valor el token.

Sin ese secreto el job usa el `GITHUB_TOKEN` del repo: el PR se abre igual, pero GitHub **no** dispara workflows con los eventos de ese token, así que el CI de ese PR hay que arrancarlo a mano (*Actions* → *ci* → *Run workflow*, o cerrando y reabriendo el PR) y el repo necesita activada la opción *Settings* → *Actions* → *General* → **Allow GitHub Actions to create and approve pull requests**. Con el PAT el PR llega con el CI ya en marcha: solo queda revisarlo (el smoke diario ya probó esas versiones) y mergearlo o cerrarlo.

Cada paso tiene su `timeout-minutes` (una prueba colgada no consume el job entero) y un push nuevo a la misma rama cancela la corrida anterior (`concurrency`). Las acciones (`actions/checkout`, `actions/setup-node`, `docker/setup-buildx-action`, `docker/build-push-action`) están fijadas por SHA y las imágenes de herramientas (`koalaman/shellcheck`, `hadolint/hadolint`, `aquasec/trivy`) por tag **y digest**: al subir una, cambia los dos.

**Dependabot** (`.github/dependabot.yml`) revisa **cada semana** cuatro ecosistemas, cada uno con su prefijo de commit (`ci`, `build`, `fix(deps)`):

- las acciones de `.github/workflows/` (`github-actions`, fijadas por SHA);
- la imagen base del `Dockerfile` (`docker`); un salto de **versión mayor de Debian** está ignorado a propósito, porque cambia los repos externos y los nombres de paquetes: se hace a mano con un build completo (como en `odd/tasks/debian-13-migration.md`). Los parches de la versión actual sí llegan;
- las imágenes del `docker-compose.yml` (`docker-compose`);
- las dependencias npm de `landing/` (`npm`): los parches y menores llegan agrupados en **un solo PR** y las actualizaciones de seguridad, aparte.

Dependabot **no** ve las imágenes fijadas en los `run:` de los workflows (`koalaman/shellcheck`, `hadolint/hadolint`, `aquasec/trivy`): esas se suben a mano. Si el CI sale en rojo, no hagas `upgrade` hasta que se corrija.

## Migración desde v1

1. En la carpeta v1, ejecuta `docker compose down`. Los volúmenes `ai_home` y `ai_workspace` no se tocan.
2. Revisa el home: si tienes Node o herramientas instaladas a mano (`~/.nvm`, `~/.local/bin/node`), quítalas para que no tapen las de la imagen.
3. Pasa a `config/extra-root.sh` las herramientas que instalabas a mano, apuntando a `/usr/local/bin`.
4. Ejecuta `./setup.sh install`.
5. Actualiza tus clientes: `ssh ai@ai-workspace` en el puerto 22. El puerto 2222 y la IP fija anterior ya no se usan.

## Estructura de `setup.sh`

`setup.sh` es solo la puerta de entrada (encabezado de ayuda, rutas globales, carga de módulos, menú y `main`). La lógica vive en `lib/`, y **el orden de carga importa** porque cada módulo ejecuta sus asignaciones globales al cargarse:

| Módulo | Contenido |
|--------|-----------|
| `lib/common.sh` | Mensajes (`info`/`warn`/`die`), `compose`, lectura y escritura del `.env`, registro de instancias |
| `lib/instances.sh` | Nombres de instancia y alias, propiedad de la carpeta, verificaciones previas (`check_files`) |
| `lib/config.sh` | `.env`, secretos y volúmenes |
| `lib/lifecycle.sh` | Construir, levantar, esperar servicios, claves SSH y resumen |
| `lib/background.sh` | Procesos en segundo plano, instalación/actualización y enlace `aiws` |
| `lib/resources.sh` | Recursos por instancia (memoria y CPUs) |
| `lib/components.sh` | Componentes de la imagen seleccionables |
| `lib/maintenance.sh` | Migraciones, limpieza, `upgrade` y `rollback` |
| `lib/backup.sh` | Respaldo y restauración |
| `lib/uninstall.sh` | Desinstalación |
| `lib/tools.sh` | Versiones nuevas de las herramientas (`./setup.sh tools`) y el aviso del menú |
| `lib/image.sh` | De dónde sale la imagen: la publicada en GHCR o un build en el servidor |

Para añadir un módulo: crea `lib/nombre.sh` con `# shellcheck shell=bash` en la cabecera, cárgalo en `setup.sh` (en la posición correcta), añádelo a `check_files`, a la tabla de arriba y a la lista de `tests/modules.test.sh`. `setup.sh` termina con `main "$@"; exit` a propósito: `upgrade` reemplaza el archivo mientras corre y bash no debe leer ni un byte más después.

ShellCheck corre en el CI como contenedor fijado (`koalaman/shellcheck:v0.11.0`) a nivel `warning` y con `-x`, para seguir los `source` y analizar los módulos como un conjunto. Los módulos de `lib/` se revisan además uno por uno (con `-x` solo se siguen, no se informan sus avisos), excluyendo SC2034/SC2154: sus variables globales (colores, datos de la instancia) se definen o se usan en `setup.sh`.
