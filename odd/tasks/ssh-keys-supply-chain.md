# Feature: root-owned SSH keys + supply-chain pins
Branch `feat/ssh-keys-supply-chain`. Source: `odd/tasks/priority3-backlog.md` (Image and supply chain).
Goal: an agent running as `ai` can no longer grant itself SSH access, and every downloaded installer,
key or checksum is checked against a value pinned in this repo.

## Specs
- S1 Backlog, verbatim: "`authorized_keys` lives in `~/.ssh` owned by `ai`: an agent can add its own key. Move to a
  root-owned `AuthorizedKeysFile /etc/ssh/authorized_keys/%u` (needs a migration and `add_key`)."
  Design decisions (parent, 2026-12-11):
  - sshd reads only the root-owned store; `.ssh/authorized_keys` is no longer consulted.
  - The store must survive container recreation and be part of `setup.sh backup`/`restore`
    (today only `VOLUMES` = home + workspace are archived; `ssh_host_keys` is not).
  - Migration of existing keys runs as root in the entrypoint at boot: when the store has no file for
    the user and `~/.ssh/authorized_keys` is a regular file, import its valid key lines once (an existing
    store file, even empty, is never overwritten from `~/.ssh`). This also covers restoring old backups.
  - `add_key` writes to the store (root:root, file 0644 or 0600, dir 0755), keeps its current
    validation, dedup and messages; `lib/background.sh` key check and `ws-doctor` use the store.
  - Keys added by hand to `~/.ssh/authorized_keys` stop working: documented in `docs/operacion.md`
    and `docs/solucion-de-problemas.md`.
- S2 Backlog, verbatim: "`mise` installed with `curl https://mise.run | sh` without checksum (Dockerfile ~131)."
  Install the pinned mise release binary and check it against SHA256 values pinned per arch, like Herdr.
- S3 Backlog, verbatim: "Gentle AI and Doppler checksums validated against the same release (pin SHA256 like Herdr)."
- S4 `scripts/update-pins.sh` learns the new SHA pins (S2, S3) generically instead of more Herdr-style special cases;
  `--report`, `apply` and `reset` keep working for every existing pin.
- S5 Backlog, verbatim: "apt repo keys (gh, PGDG, Microsoft) downloaded without fingerprint check."
  Each downloaded key's fingerprint is compared to a pinned fingerprint; the build fails on mismatch.
- S6 Backlog, verbatim: "Base images not pinned by digest; `mcr.microsoft.com/mssql/server:2022-latest` floats."
  Pin `debian:13-slim`, the uv image and the mssql image by digest in a form Dependabot keeps updated.

## Tasks
- [x] T1 S1 worker · Risk item 2 (SSH access guard), item 1 (keys could be lost on migration) · L3, L5; commit e3161dc
- [x] T2 S2-S4 worker · Risk item 5 (image build / installers) · L4; commits 60518d8, 553dcfe
- [x] T2b migration: a `.env` that overrides MISE/GENTLE_AI/DOPPLER `_VERSION` without its `_SHA256_*` must not break
  `./setup.sh update` (treat version + SHA as a group, like migration 003 does for Herdr) · L7; commit 84addac
- [x] T3 S5-S6 (after T2, same Dockerfile) · Risk item 5 · L8; commits 8d68dfc, 4eb914e.
  S5 complete; S6 complete except `uv` (no digest on purpose, L8; parent accepted the exemption, L9).
- [x] T3b `lib/backup.sh` helper image derived from the Dockerfile FROM digest (`helper_image`, L10)
- [ ] T4 independent verify T1-T3, full suite in debian:13-slim, PR

## Log
- L1 "puedes dale continua" (2026-12-11), answering the proposal: "Próxima feature: **`authorized_keys` root-owned +
  supply chain** (checksum de `mise`, digests de base images, fingerprints apt). Es lo que más baja riesgo real:
  hoy un agente puede darse acceso SSH persistente."
- L2 Exploration map (gentle-ai-explore, 2026-12-11): sshd drop-in `config/sshd-ai-workspace.conf` has no
  AuthorizedKeysFile; entrypoint runs as root (`runuser -u ai` for user processes); `add_key` in
  `lib/lifecycle.sh:129-172` writes `/home/$WS_USER/.ssh/authorized_keys` via `docker exec` as root;
  `lib/background.sh:136` checks that path; backups archive only `VOLUMES` (`lib/instances.sh:41`);
  migrations `migrations/NNN-*.sh` (next 006) run on the host. Herdr SHA pin pattern `Dockerfile:159-173`,
  compose `HERDR_SHA256_*`, `update-pins.sh` special-cases Herdr in 5 places; `pins.test.sh:76,209` assert
  `FROM` lines textually.
- L3 T1/S1 (worker, 2026-12-11). Store = new compose-managed named volume `${AIWS_VOL_PREFIX}_ssh_authorized_keys`
  at `/etc/ssh/authorized_keys` (compose only adds the mount + volume lines; Dockerfile untouched). Why a new volume:
  `ssh_host_keys` is root 0700 and sshd reads AuthorizedKeysFile as the user, and backing it up would also start
  restoring host identity. Not `external` (like `ssh_host_keys`): `update`/`resources` run `compose up` without
  `create_volumes`, so an external volume would break existing installs. `lib/instances.sh` adds `BACKUP_VOLUMES`
  (= `VOLUMES` + store, used by `backup`/`validate_backup`); `ALL_VOLUMES` includes it (uninstall --all).
  Old archives lack the store: `restore` only wipes the volumes inside the archive, so current keys survive.
  No host migration needed: entrypoint 4d (root, before any `ai` process) creates the dir root:root 0755 and, when
  `/etc/ssh/authorized_keys/ai` is missing, imports valid lines (`ssh-keygen -l`) of a regular, non-symlinked
  `~/.ssh/authorized_keys` read as `ai`; the store file is ALWAYS created (empty if nothing to import), so `ai`
  cannot plant a key in `~/.ssh` and get it imported on a later boot. `add_key` writes the store (root:root 0644),
  `background.sh` checks it, `ws-doctor` reports the key count (warning, not failure, when empty).
  RED (before code): commands 11 fail, restore 3, instances 4, hardening 3, entrypoint 14 (incl. "la clave que se
  puso ai no entra: obtenido 'dentro'"). GREEN: run-all in debian:13-slim (aiws-test:local) 24/24 suites ok
  (commands 41, restore 91, instances 342, hardening 41, docs 100); entrypoint.test.sh against
  `ai-workspace:latest-smoke` with repo code mounted: 22 tests, 79 ok, 0 fail. Commit: pending (parent).
- L4 T2 done (worker, branch feat/supply-chain-pins; parent committed 60518d8, 553dcfe). mise: pinned binary `mise-v<V>-linux-{x64,arm64}` +
  `MISE_SHA256_AMD64/ARM64`; Gentle AI and Doppler: `<TOOL>_SHA256_AMD64/ARM64`, same-release `checksums.txt` dropped.
  Hashes = GitHub asset `digest` (`gh api`), cross-checked against upstream SHASUMS256.txt / checksums.txt.
  `update-pins.sh`: `sha_spec` table (key + asset per arch) drives set/latest/choose, `apply` validation, `reset`;
  `herdr_digests`/`HERDR_SHA_KEYS` removed. RED: pins 198 ok/46 fail, update-pins 283/44, tools 117/1. GREEN: pins 250/0,
  update-pins 327/0, tools 118/0; `tests/run-all.sh` in debian:13 (aiws-test:local) 24/24 suites. Differential old vs new
  update-pins (28 cases, same inputs): 24 identical (check, list, choose, set/latest herdr+npm+uv+tailscale, --report,
  apply, apply invalid, reset); --help/unknown command differ only in updated help text; `latest all` and
  `set mise` differ only by the new SHA lines/message (intended). Scratch image with the real mise/Gentle/Doppler RUNs
  built for linux/amd64 and linux/arm64 (`sha256sum -c` OK); a wrong `MISE_SHA256_AMD64` fails the build.
  Open: a server `.env` override of MISE/GENTLE_AI/DOPPLER_VERSION without its SHA now fails the build (needs a
  migration like 003's Herdr group); `docs/configuracion.md:143-147` still names only Herdr checksums.
- L5 Parent review of T1 (2026-12-11): `install.sh` alias detection (`aiws_alias_taken`) missed the new volume -> added
  `ssh_authorized_keys` + test (instances RED 342 ok/1 fail without the install.sh change, then GREEN); `docs/instancias.md`
  volume table; SC2088 in `tests/entrypoint.test.sh`; stray `$1` prefix in `tests/instances.test.sh` (pre-existing).
  Full `tests/run-all.sh` in aiws-test:local 24/24 suites ok; shellcheck v0.11.0 `-S warning` clean. Committed e3161dc.
  Entrypoint tests ran on an 8-day-old image with repo code mounted: rerun on a fresh build in T4.
- L6 Slice boundary: 628 authored lines after merging T2 (5 commits). Each commit is one work unit (T1 e3161dc,
  T2 60518d8 + 553dcfe); T1 and T2 are separate high-risk units reviewable alone.
- L7 T2b/S2-S4 migration (worker). `migrations/006-versiones-fijadas-con-checksum.sh`: in mise, Gentle AI and Doppler the
  version and its `_SHA256_AMD64/ARM64` are one group. It drops (a) a version override without both checksums (the case
  L4 opened: `./setup.sh tools` used to write only the version, so the next `update` died at `sha256sum -c`), (b) a
  checksum left without its version, (c) a group whose version equals the repo's (003's Herdr rule). A complete group
  (version ≠ repo + both SHAs) is kept with 003's `warn`. Herdr stays in 003: its group always carried both checksums
  (`tools` wrote them), so 006 ignores `HERDR_*`. Mirrored 003's `repo_default` instead of sharing a helper, because
  003 is already recorded on existing servers and generalizing it would change what servers that have not run it yet
  get; migrations stay standalone per `migrations/README.md`. Docs: `docs/operacion.md` migration list and a group
  paragraph in `docs/configuracion.md`. RED (006 absent): 29 ok / 30 fail in `tests/migrations.test.sh`; GREEN: 63 ok /
  0 fail with 10 new `t_006_*` tests (lone version per tool, complete group kept, repo-default group dropped whole,
  group with only one checksum, orphan checksum, fresh `.env` untouched, idempotent + missing `.env`, `.env` without
  trailing newline, 003→006 order on a server that had not run 003, Herdr untouched). `tests/run-all.sh` in
  aiws-test:local: 24/24 suites ok; shellcheck v0.11.0 `-S warning` clean. Manual path checked: `set_pin` writes version
  + both SHA keys for every `sha_spec` tool and `tests/update-pins.test.sh` asserts it for `--target env set doppler`
  and (through reset) mise; `--target env set gentle-ai` has no explicit test there and that file is outside this
  unit's edit surfaces. Open: HERDR half/orphan groups remain 003's; 006 cannot detect a hand-edited version whose stale
  checksums are not the repo's (offline it cannot know which version a SHA belongs to).
- L8 T3 done (worker, branch feat/supply-chain-pins; parent committed 8d68dfc, 4eb914e).
  **S5 huellas.** Cada clave se baja a `/tmp` y se compara con `gpg --show-keys --with-colons` (huellas de clave
  *primaria*, `$1 == "pub"`); si el conjunto no es exactamente el fijado, el RUN escribe las dos listas y sale 1.
  Huellas reales, bajadas el 2026-12-11 y **cruzadas con la firma de cada repo** (`gpg --verify` de
  `dists/stable/InRelease` de cli.github.com, `trixie-pgdg/InRelease` y `debian/13/prod/…/InRelease`):
  GitHub CLI `2C6106201985B60E6C7AC87323F3D4EA75716059` **y** `7F38BBB59D064DBCB3D84D725612B36462313325` (el keyring
  trae dos claves: la vieja y la que firma hoy; exigir el conjunto exacto también rechaza una clave añadida);
  PGDG `B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8`; Microsoft `AA86F75E427A19DD33346403EE4D7792F748182B`.
  Son constantes del RUN, no ARG: rotan cada muchos años, no son versiones que mueva `update-pins.sh` y como ARG un
  servidor podría sobrescribirlas en su `.env` (justo el valor que protege el build); declararlas ARG obligaría además a
  reenviarlas en compose y documentarlas en `env.example` sin ganar nada.
  **S6 digests** (índice multi-arquitectura, `docker buildx imagetools inspect`): `debian:13-slim@sha256:`
  `8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0` y
  `mcr.microsoft.com/mssql/server:${MSSQL_IMAGE_TAG:-2022-latest@sha256:aa8b3d8c1fcfbc2613c30c9f47df4cdb83cca7d1af3793809be23d9268dc8aff}`
  (manifiesto único amd64). El digest de mssql va **dentro** del valor por defecto: `docker compose config` con
  `MSSQL_IMAGE_TAG=2022-CU20-ubuntu-22.04` da `…:2022-CU20-ubuntu-22.04` y sin la variable da `…:2022-latest@sha256:…`, así
  que fijar la etiqueta en un `.env` sigue funcionando. **`uv` se queda con etiqueta y sin digest** (opción que el padre
  autorizó justificar): en `etiqueta@sha256:` manda el digest, así que un `UV_VERSION` fijado con `./setup.sh tools` en el
  `.env` de un servidor seguiría construyendo con el uv del repo en silencio (rompe la promesa de `tools` que vigila
  `t_ci_checks_that_dotenv_pins_reach_the_build`). Mantener digest coherente exigiría acoplar `UV_VERSION`+`UV_IMAGE_DIGEST`
  en Dockerfile/compose/env y resolver el digest de ghcr en `update-pins.sh --target env` (token + manifest), o sea cambiar
  la promesa de `tools`. Decisión: tag+ARG, documentado en Dockerfile y `docs/configuracion.md`; el resto de S6 sí se cumple.
  **Docs.** `docs/configuracion.md` (tabla de pins + párrafos): `mise` con sus dos SHA, Gentle AI y Doppler con sus dos SHA
  (adiós al texto "verificada con su `checksums.txt`"), huellas de repos apt y digests de imágenes base (y por qué uv no
  lleva digest). `.github/dependabot.yml`: comentario de que el `ignore` de debian-major sigue aplicando (solo la etiqueta) y
  los digests llegan igual; `docker` + `docker-compose` ya miran `/`.
  **Pruebas.** RED: `pins.test.sh` 250 ok / 19 fallos (dos pruebas nuevas + `FROM debian:13-slim` textual). GREEN: 269 ok /
  0 fallos. `tests/run-all.sh` en debian:13 (aiws-test:local): 24/24 suites. `shellcheck -S warning` (mismo comando que
  ci.yml): 0. `hadolint --config .hadolint.yaml --failure-threshold error`: 0.
  **Build real (linux/amd64).** Scratch Dockerfile con el `FROM debian:13-slim@sha256:…` real y el RUN de repos copiado
  tal cual del Dockerfile: build OK con `INSTALL_MSSQL_TOOLS=true` (gh 2.107.0, psql 17.12, mssql-tools18 18.7.1.1) y
  keyrings idénticos byte a byte al build del commit base (`githubcli` 6084d5d7…, `pgdg` 8ca1b2fb…, `microsoft`
  b201ab4b…) → el `gpg --dearmor` desde archivo no cambia el resultado. Con la huella de Microsoft modificada el build
  falla: `exit code: 1` + "la clave de Microsoft no es la huella fijada … esperada/descargada". Differential apt stage
  base (HEAD) vs nuevo: mismas versiones instaladas, mismos keyrings; solo se añade la verificación.
  Open: (1) no verificado con una corrida real de Dependabot (razonado: digest update no es semver-major, el ignore solo
  frena la etiqueta); (2) `lib/backup.sh:25,174` usa `debian:13-slim` flotante como helper — debería seguir el digest, pero
  es `lib/` (fuera de T3); (3) sigue pendiente T2b (migración de `.env` con `_VERSION` sin `_SHA256_*`).
- L9 Parent decisions (2026-12-11): accept the uv exemption (tag + `UV_VERSION`; a digest would silently override
  `./setup.sh tools` choices and would need a ghcr manifest resolver in update-pins). Backup helper image -> T3b.
  Dependabot digest updates for debian/mssql to be observed on the first weekly run after merge.
- L10 T3b done (worker). `lib/backup.sh:25` and `extract_backup` no longer fall back to the floating `debian:13-slim`:
  the helper image is **derived, not copied**. `helper_image()` in `lib/common.sh` reads the `FROM debian:…@sha256:<64
  hex>` line of `$SCRIPT_DIR/Dockerfile` (same script-dir variable the other lib functions use to find repo files) and
  prints that reference; both helpers use it only when `docker image inspect "$IMAGE"` fails. Design choice: there is
  **no hardcoded fallback**. A constant would have turned every weekly Dependabot digest bump into a red CI until
  someone edited `lib/`, and any stale copy is exactly the drift being fixed; a floating tag is what we are removing. So
  a missing Dockerfile, or a `FROM` without a digest, `die`s with a clear message ("no usaré una etiqueta flotante para
  el respaldo"), which is safe because `check_files` already refuses to run without a Dockerfile. The call sites resolve
  into a local `img` and use `|| exit 1` so the message is not doubled by the ERR trap (verified by hand: one line,
  rc=1, no `.partial`, no archive). Tests: `tests/pins.test.sh` runs `helper_image` through a real bash sandbox and
  asserts it equals the Dockerfile `FROM` reference, that `lib/backup.sh` contains no literal `debian:13-slim`, and that
  it is called twice (backup + extract); two more tests prove a Dockerfile with another digest changes the value and
  that a missing/undigested `FROM` fails instead of falling back. `tests/restore.test.sh` copies `Dockerfile` into its
  sandbox, fakes a missing workspace image (`$F/no_image` in the fake `docker image`) and asserts both helpers use the
  derived reference, keeps the preserve test (workspace image preferred when present) and adds one test that `backup`
  fails cleanly without a Dockerfile (message, no archive, no container run, no floating tag).
  RED (before the code): pins 273 ok/6 fail, restore 95 ok/7 fail; GREEN: pins 279 ok/0 fail, restore 102 ok/0 fail.
  `tests/run-all.sh` in aiws-test:local (debian:13): 24/24 suites. ShellCheck v0.11.0
  `-x --source-path=SCRIPTDIR -S warning` on `lib/*.sh` and on `tests/pins.test.sh tests/restore.test.sh tests/modules.test.sh`:
  0 warnings. `tests/modules.test.sh` needed no change (no baseline function added or removed). Commit: pending (parent).
- L11 Independent verify T4 (gentle-ai-verify, 2026-12-11, at 0151426): no blockers. S1, S3, S4, S5 met; S2, S6 met with
  advisories. Fresh `docker build` rc=0 (debian FROM by digest, apt check_key gh+PGDG, mise/Herdr/Gentle AI/Doppler
  `sha256sum -c` OK); `entrypoint.test.sh` on the fresh image 79 ok/0; run-all 24/24; shellcheck + hadolint as CI clean.
  Adversarial S1: `ai` cannot grant itself access (legacy file, store write/replace/symlink/chmod, /etc/ssh, sshd drop-in,
  symlinked home ssh dir + restart); store key works and survives recreation; legacy key imported once; old-format
  backup restore leaves the store byte-identical. Advisories: (1) Dependabot may skip the interpolated mssql `image:`
  (digest could freeze silently): confirm on the first weekly run; (2) mise prints a harmless self-update notice;
  (3) Microsoft fingerprint and arm64 not built in this run (covered by L4/L8 scratch builds); (4) a key planted in the
  legacy file before the upgrade is imported once (known, L7). Chained PR branches: feat/ssh-root-keys ->
  feat/checksum-pins -> feat/apt-keys-image-digests (tip tree == feature branch; PR1 and PR1+2 tips run-all 24/24).
- L12 Native review of PR 1 (lineage review-8c8051a49e7b679a, tier high): correction_required on R4-001 (CRITICAL,
  restoring a pre-store backup after the store exists left no authorized key). Fixed in 9c5088d: `restore` imports the
  valid legacy keys through `add_key` when the archive lacks the store and warns to run `./setup.sh add-key` when none
  are found; the boot guard is unchanged. Targeted validator approved; authority burned. Advisory R1-001 (re-import
  when the operator deletes the store volume) left as follow-up. PR 2/3 rebased on the fix (restore.test.sh conflict:
  both sides kept); run-all 24/24 on PR2 and PR3 tips, shellcheck clean. RDD then turned off for this clone by the
  user, so PR 2/3 rely on the independent verify (L11).
- [ ] Follow-up R1-001: mark the legacy import as done outside `ai`'s reach (or neutralize the legacy file) so deleting
  the store volume cannot re-import an agent-planted key.
