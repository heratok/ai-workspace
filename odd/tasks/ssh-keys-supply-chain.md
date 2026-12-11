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
- [ ] T1 S1 worker · Risk item 2 (SSH access guard), item 1 (keys could be lost on migration)
- [ ] T2 S2-S4 worker · Risk item 5 (image build / installers)
- [ ] T3 S5-S6 (after T2, same Dockerfile) · Risk item 5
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
