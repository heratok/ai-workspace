# Resolver problemas

[← Volver al README](../README.md)

## Solución de problemas

| Síntoma | Causa y solución |
|---|---|
| Se cayó SSH durante `install` o `update` | La instalación continúa en segundo plano. Reconecta y ejecuta `./setup.sh progress` |
| "Hay otra operación en curso en la instancia …" | Otro comando de `setup.sh` (o `aiws`) está modificando esa instancia, a menudo un `install`/`update`/`upgrade` en segundo plano. No se cambió nada: mira su avance con `./setup.sh progress` y repite el comando cuando termine. `status`, `progress`, `logs` y `doctor` siguen funcionando mientras tanto |
| `aiws: command not found` | `setup.sh install` o `update` crea el enlace, y avisa si `~/.local/bin` no está en tu `PATH`. Agrégalo, o enlázalo a mano: `ln -s ~/ai-workspace/aiws ~/.local/bin/aiws` |
| `aiws` dice "Instancia desconocida" | Revisa los alias con `aiws ls`. `default` (o `principal`) es la principal |
| `aiws upgrade` sale con código 2 | Sin terminal, la confirmación es obligatoria: agrega `--yes` |
| `./setup.sh upgrade` falla sin terminal | Usa `./setup.sh upgrade --yes` |
| `install.sh` creó otra instancia en vez de actualizar | Con la principal ya instalada y sin alias, crea una nueva. Para actualizar usa `./setup.sh upgrade`, `aiws upgrade ALIAS` o `--alias NOMBRE` |
| "El contenedor … lo gestiona otra carpeta" | Una carpeta es una instancia. Usa esa carpeta, o elige otro alias |
| Tras `upgrade`, algo dejó de funcionar | `./setup.sh rollback` vuelve a la versión anterior y reconstruye |
| El `build` falla durante `update` o `upgrade` | El contenedor anterior sigue en pie. Revisa el log con `./setup.sh progress` o `logs/latest.log` |
| Alerta "host key changed" al conectar por SSH | Se borró el volumen `ai_ssh_host_keys`. Quita la entrada vieja de `~/.ssh/known_hosts` |
| El nodo pide auth key otra vez | Se borró el volumen `ai_ts_state`: es un nodo nuevo. Pega una auth key o usa el link de login |
| No entro por SSH | Comprueba `./setup.sh ts-status` y `./setup.sh doctor`. Si no autorizaste tu clave: `./setup.sh add-key` |
| Agregué mi clave a `~/.ssh/authorized_keys` y no entro | sshd ya no lee ese archivo: solo el almacén de root `/etc/ssh/authorized_keys/ai` (así un agente no puede darse acceso). Autorízala con `./setup.sh add-key` en el servidor. Ver [Claves SSH autorizadas](operacion.md#claves-ssh-autorizadas) |
| Restauré un respaldo viejo y no entro por SSH | `restore` importa al almacén las claves válidas del home restaurado, sin duplicarlas, cuando el respaldo es anterior al almacén. Si no había ninguna clave válida en ese home, avisa: autoriza la tuya con `./setup.sh add-key` |
| No entro por SSH: la sesión se cierra justo después de autenticar ("closed by remote host", "Exit status -1") | El log del contenedor muestra `linux_audit_write_entry failed: Operation not permitted` o `cleanup_exit: kill(...): Operation not permitted`: al servicio `workspace` le faltan `AUDIT_WRITE` y `KILL` en `cap_add` (versiones anteriores del compose). Actualiza con `./setup.sh upgrade` y recrea el contenedor con `./setup.sh down && ./setup.sh install` |
| Permisos incorrectos en el home tras cambiar `USER_UID` / `USER_GID` | Pon `FIX_OWNERSHIP=true` una sola vez y ejecuta `./setup.sh update` |
| El frontend no abre en `:3000` / `:5173` | El servidor de desarrollo debe escuchar en `0.0.0.0` (p. ej. `vite --host`) |
| `ERR_CONNECTION_REFUSED` en `localhost:PUERTO` al hacer login de una herramienta | El callback apunta al `localhost` de tu PC. Abre un túnel `ssh -L`: ver [Login OAuth con callback en localhost](herramientas.md#login-oauth-con-callback-en-localhost) |
| `gentle-ai` falla en "Validate the selection and target" con `delegated unit launch probe failed: set XDG_RUNTIME_DIR to your existing /run/user/UID; delegated user manager required` | Elegiste **Separate install (Gentle-Shell)**, que necesita un administrador de usuario de systemd. El contenedor no lo tiene y no se agrega, porque exigiría privilegios que el workspace no da. Vuelve al menú y elige **On my existing Pi**, o ejecuta `gentle-ai install --agent pi`. No se publicó nada, así que puedes reintentar directamente. Ver [Gentle AI](herramientas.md#gentle-ai-y-antigravity-cli-agy) |
| `agy` falla con `Illegal instruction` | El servidor (o su VM) no expone las instrucciones AES de la CPU. Habilítalas en el hipervisor, o no uses agy en ese servidor (desmárcalo en `./setup.sh components` o borra `~/.local/bin/agy`) |
| La suma de `MEM_LIMIT` supera la RAM | Es un aviso, no un error: son topes. Ajusta con `aiws resources ALIAS --mem 4g` si varias instancias usan memoria a la vez |
