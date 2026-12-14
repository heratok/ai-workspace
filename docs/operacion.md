# Guía de operación

[← Volver al README](../README.md)

## Operación

### Comandos de `setup.sh`

Se ejecutan desde la carpeta de la instancia (`./setup.sh COMANDO` o `bash setup.sh COMANDO`). Con varias instancias, `aiws` ejecuta los mismos comandos sin cambiar de carpeta.

| Comando | Para qué |
|---|---|
| `setup.sh` | **Menú**: instalar o actualizar, ver el progreso, estado, agregar clave SSH, respaldar, restaurar el último respaldo (opción 12), desinstalar. Si hay una instalación en curso, lo avisa y la opción por defecto es ver el progreso |
| `install` | Instala o reinstala todo. Con `--alias NOMBRE` crea una instancia aislada (lo normal es usar `install.sh`). También acepta `--authkey`, `--pubkey`, `--mem`, `--cpus` y `--foreground` |
| `progress` | Ver en vivo el progreso (o el resultado) de la última instalación o actualización, por ejemplo tras reconectar |
| `upgrade` | **Descarga lo último de GitHub**, migra y reconstruye (ver [Actualizar](#actualizar-a-la-última-versión)) |
| `self-update` | Alias de `upgrade`: hace exactamente lo mismo y acepta las mismas opciones. Solo existe en `setup.sh` (`aiws self-update` responde "Comando desconocido": usa `aiws upgrade`) |
| `update` | Reconstruye la imagen sin caché **con las versiones fijadas** (las de tu `.env` o, si no hay, las del repo). Si incluiste `agy` en la imagen, trae su última versión. Para versiones nuevas de las herramientas, usa `tools` |
| `tools [--yes] [--reset]` | Busca versiones nuevas de las herramientas (npm y GitHub), muestra una tabla con lo que hay en la imagen, lo fijado y lo último, y te deja elegir cuáles aplicar: se guardan en el `.env` (nunca en los archivos del repo) y ofrece reconstruir. `--yes` aplica todo y reconstruye; `--reset` quita las versiones del `.env` y vuelve a las del repo. Al abrir el menú avisa si hay versiones nuevas (opción 11) |
| `rollback [--yes]` | Vuelve a la versión anterior al último `upgrade` y reconstruye. Si tienes cambios locales en archivos del repo los guarda con `git stash` (pregunta antes, como `upgrade`; `--yes` no pregunta) |
| `components` | Elige qué agentes y herramientas trae la imagen (y reconstruye) |
| `resources [--mem 4g --cpus 2 ...]` | Ver límites y uso real, o cambiarlos sin reconstruir (`--set` pregunta cada valor, `--no-apply` solo guarda) |
| `backup` | Respalda el home, los proyectos (incluidas las bases de `devdb`) y las claves SSH autorizadas en `./backups/*.tar.gz`, con su checksum `.sha256`. Los archivos son del usuario que ejecuta `setup.sh`, con permisos 600. Se escribe como `.partial` y solo se renombra al terminar bien: si falla no queda ningún respaldo con nombre válido y las bases locales se vuelven a arrancar. Conserva los últimos 5 respaldos (`AIWS_BACKUP_KEEP`); cada `.sha256` se borra junto con su respaldo |
| `restore [ARCHIVO] [--yes]` | Restaura un respaldo (por defecto el más reciente de la instancia). Verifica el checksum, rechaza respaldos de otra instancia, **reemplaza** el contenido de home, proyectos y claves SSH autorizadas y antes hace un respaldo de seguridad del estado actual (ese respaldo no borra respaldos viejos). Si la extracción falla, vuelve al respaldo de seguridad y termina con error. Si el workspace está corriendo lo detiene y lo vuelve a arrancar. Un respaldo anterior al almacén de claves no lo trae: las claves autorizadas actuales se conservan y, al terminar, se importan al almacén las claves válidas del home restaurado (sin duplicar las que ya están); si no queda ninguna clave y el almacén está vacío, avisa que ejecutes `./setup.sh add-key`. Un respaldo que sí trae el almacén no importa nada del home. En el menú: opción 12 (el más reciente, con confirmación) |
| `clean [--deep]` | Limpia imágenes viejas y logs antiguos (los respaldos solo rotan con `backup`) |
| `migrate` | Aplica manualmente las migraciones pendientes |
| `add-key` | Autoriza una clave SSH. Sin argumento la pide para **pegar**; también acepta `'ssh-ed25519 AAAA...'`, `RUTA.pub` o `github:usuario`. Es la única forma de autorizar claves: ver [Claves SSH autorizadas](#claves-ssh-autorizadas) |
| `status` / `logs` | Estado y registros de los contenedores |
| `shell` | Abre una shell como `ai` dentro del workspace |
| `psql` | Abre `psql` contra el PostgreSQL local de `devdb` |
| `doctor` | Diagnóstico de herramientas, rutas y permisos |
| `ts-status` | Estado de Tailscale |
| `down` | Detiene los contenedores; los volúmenes se conservan |
| `uninstall` | Quita contenedores, red e imagen. **Conserva** datos, `.env` e identidades; `install` lo deja como estaba |
| `uninstall --all` | **Borra todo**: proyectos, home, bases de datos, identidad SSH, el equipo en Tailscale y `.env`. Ofrece respaldo y pide escribir `BORRAR`. Si algún volumen no se puede borrar (p. ej. lo usa otro contenedor), lo nombra, conserva `.env` y el registro de la instancia y termina con error: corrige y repítelo |
| `purge` | Alias de `uninstall --all`: borra todo con las mismas confirmaciones y conserva las mismas garantías. También existe en `aiws` (`aiws purge NOMBRE`) |

### Actualizar a la última versión

```bash
./setup.sh upgrade        # o menú → 2) Actualizar a la última versión
aiws upgrade --all        # todas las instancias
```

1. Descarga de GitHub lo nuevo (`git fetch` y `merge --ff-only`) y te muestra qué cambió.
2. Si tienes cambios locales en archivos del repo, los guarda aparte con `git stash` antes de actualizar.
3. Aplica las migraciones pendientes.
4. Agrega a tu `.env` las variables **nuevas** de `env.example`, sin tocar las que ya tienes.
5. Ofrece aplicar la versión nueva (`update`, en segundo plano): descarga la imagen publicada por el CI o la construye en el servidor (ver [De dónde sale la imagen](#de-dónde-sale-la-imagen)). Tus datos y volúmenes no se tocan.

**Sin preguntas:** `./setup.sh upgrade --yes` guarda aparte los cambios locales, actualiza y reconstruye. Si ya está al día lo informa y no reconstruye (salvo `--rebuild`); `--foreground` se pasa al `update`. Sin `--yes` conserva las preguntas y exige una terminal: sin ella falla con un mensaje en lugar de aparentar éxito.

**Carpeta copiada a mano (sin `.git`):** `./setup.sh upgrade` la conecta al repo y la deja en la última versión. Conserva `.env`, `logs/` y `backups/`, y reemplaza los archivos del proyecto. Si personalizaste `config/packages.apt` u otro archivo, guarda una copia antes.

**Otro repo o rama:** `AIWS_REPO_URL=https://github.com/otro/fork.git AIWS_REPO_BRANCH=dev ./setup.sh upgrade`.

**Si una actualización sale mal:**

```bash
./setup.sh rollback       # vuelve a la versión que tenías antes del último upgrade y reconstruye (guarda tus cambios locales con git stash)
```

Si la descarga o el build fallan, el contenedor anterior **sigue funcionando**: solo se reemplaza cuando la imagen nueva está lista. Antes de actualizar un servidor que construye localmente, comprueba que el CI de `main` esté en verde (ver [CI](desarrollo.md#verificación-automática-ci)); uno que descarga la imagen lo comprueba solo.

### De dónde sale la imagen

El CI publica en `ghcr.io/heratok/ai-workspace` (paquete público, sin login) la imagen que pasó escaneos y pruebas. Su etiqueta es `ctx-<hash>`, un hash de lo que entra en la imagen (`Dockerfile`, `.dockerignore`, `entrypoint.sh` y `config/`), así que un commit que solo cambia documentación reutiliza la imagen ya publicada. `install`, `update`, `upgrade` y `rollback` **descargan** esa imagen, en un par de minutos en vez de construir 5 GB, cuando se cumple todo esto:

- `AIWS_IMAGE_SOURCE=auto` en el `.env` (el valor por defecto).
- El servidor es amd64 (x86_64).
- La carpeta es un clon de git, sin cambios locales en `Dockerfile`, `.dockerignore`, `entrypoint.sh` ni `config/`.
- Todas las variables de build del `.env` tienen su valor por defecto: componentes (`INSTALL_*`), versiones fijadas, `USER_UID`/`USER_GID`, `NODE_VERSION`, `NPM_EXTRA_PACKAGES`, `PG_*`.

Si algo de eso no se cumple, la imagen se **construye en el servidor**, como siempre, y el mensaje dice por qué (por ejemplo, `configuración propia en .env: INSTALL_OPENCODE`). Para construir siempre aquí: `AIWS_IMAGE_SOURCE=build` en el `.env`.

Con la imagen de GHCR, `upgrade --rebuild` y `update` vuelven a **descargar** la etiqueta actual en vez de reconstruir: los parches de paquetes del sistema llegan cuando la corrida del lunes del CI vuelve a publicarla. Una rama o un fork (`AIWS_REPO_URL`, `AIWS_REPO_BRANCH`) y los commits locales que no están en `origin/main` siempre se construyen en el servidor, porque el CI solo publica `main` de este repo.

En `install` la descarga corre en segundo plano mientras se conecta Tailscale, así que el link de inicio de sesión aparece en segundos. El bit de ejecución que `install` pone en `config/*.sh` no cuenta como cambio local.

**Si la imagen de esa versión todavía no está publicada** (el CI no terminó o falló), `install` la construye en el servidor (no hay contenedor que proteger); `upgrade` y `rollback` lo avisan y **no cambian nada**; `update` falla sin tocar el contenedor en marcha. Reintenta cuando el CI esté en verde, o usa `AIWS_IMAGE_SOURCE=build`.

`clean` (corre tras cada `update`) borra las etiquetas viejas de `ghcr.io/heratok/ai-workspace` y deja solo la actual. Tus proyectos (`/workspace`) y tu configuración (`/home/ai`) viven en volúmenes: no dependen de cómo se obtuvo la imagen.

### Si se cae SSH durante la instalación

`install` y `update` hacen las preguntas al principio y después siguen en **segundo plano**, en una sesión propia (`setsid` + `nohup`). Si se cae la conexión o cierras la terminal, **la instalación continúa**.

```bash
./setup.sh progress      # al reconectar: muestra el log desde el inicio y lo sigue en vivo
```

- `Ctrl+C` mientras ves el log solo deja de mostrarlo; **no** detiene la instalación.
- Los logs quedan en `logs/` (`logs/latest.log` es siempre el último). Al terminar se muestra si salió bien o con error.
- Si ejecutas `install` mientras ya hay uno corriendo, no lanza otro: te muestra el progreso del que está en curso.
- Si te logueas por link (sin auth key), el link aparece en el log; también lo ves con `./setup.sh progress`.
- Para ejecutar sin segundo plano: `./setup.sh install --foreground`.

### Limpieza y migraciones

- **Migraciones** (`migrations/NNN-*.sh`): cada mejora publicada puede traer un script que **limpia o adapta** lo que dejó la versión anterior (variables obsoletas del `.env`, volúmenes o contenedores renombrados…). Cada uno corre **una sola vez por servidor**, en orden, durante `upgrade`, `update` e `install`, y queda registrado en `logs/.migrations-done`. La `001` limpia restos de versiones anteriores sin borrar datos (de un volumen obsoleto solo avisa y da el comando; un contenedor viejo solo se elimina si está detenido); la `003` quita del `.env` las versiones fijadas que coinciden con las del repo; la `002` convierte la vieja `NPM_GLOBAL_PACKAGES` del `.env` a los componentes `INSTALL_*` y deja lo que no reconoce en `NPM_EXTRA_PACKAGES`; la `006` quita del `.env` un grupo de versión y checksums incompleto (mise, Gentle AI, Doppler) para que el build no falle en `sha256sum -c`. Cómo escribir una nueva: [`migrations/README.md`](../migrations/README.md).
- **`./setup.sh clean`** (menú → 8, y automático después de cada `update`):
  - borra las imágenes viejas que quedan al reconstruir, solo las de esa instancia, gracias a las etiquetas `org.ai-workspace.image` y `org.ai-workspace.instance`;
  - conserva los últimos 20 logs;
  - **no** borra respaldos: esos rotan solo al ejecutar `./setup.sh backup` (se conservan los últimos 5, cada uno con su `.sha256`).
- **`./setup.sh clean --deep`** también borra la caché de build y las imágenes sin uso de **todo** Docker del servidor. Pide confirmación.
- Límites configurables: `AIWS_LOG_KEEP=50 ./setup.sh clean` y `AIWS_BACKUP_KEEP=10 ./setup.sh backup`.

### Claves SSH autorizadas

sshd solo lee las claves de `/etc/ssh/authorized_keys/ai`, un archivo de **root** (volumen `ai_ssh_authorized_keys`): el usuario `ai`, y por lo tanto un agente, no puede darse acceso SSH. **`~/.ssh/authorized_keys` ya no se consulta**: una clave agregada ahí a mano no funciona; usa `./setup.sh add-key` en el servidor. `./setup.sh doctor` muestra cuántas claves hay.

Al actualizar desde una versión anterior, el primer arranque copia **una sola vez** las claves válidas de `~/.ssh/authorized_keys` al almacén (si es un enlace simbólico o no es un archivo regular no se copia nada). Desde ese momento el almacén existe, aunque quede vacío, y el arranque no lo vuelve a llenar desde `~/.ssh`: un agente no puede darse acceso. La única excepción es `restore` de un respaldo anterior al almacén, que sí importa las claves del home restaurado porque lo pide el operador (ver la fila `restore`).

### Volúmenes

Los nombres son los de la instancia principal. En una instancia con alias `foo` son `ai-workspace-foo_home`, `ai-workspace-foo_workspace`, etc.

| Volumen | Contenido | Si lo borras… |
|---|---|---|
| `ai_home` | Home del usuario: configuraciones, instalaciones sin root y **datos de PostgreSQL y Redis** (`~/.local/share/devdb`) | Pierdes tu configuración personal y tus bases locales |
| `ai_workspace` | Proyectos | **Pierdes tus proyectos** |
| `ai_ssh_host_keys` | Identidad SSH del servidor | Los clientes verán una alerta de "host key changed" |
| `ai_ssh_authorized_keys` | Claves SSH autorizadas (`/etc/ssh/authorized_keys/ai`, de root). Va en `backup` | Nadie entra por SSH hasta `./setup.sh add-key` |
| `ai_ts_state` | Identidad del nodo en Tailscale | Se crea un nodo nuevo y el script vuelve a pedir la key o el login |
| `ai_mssql_data` | Datos de SQL Server (si lo usas) | **Pierdes esas bases** |
