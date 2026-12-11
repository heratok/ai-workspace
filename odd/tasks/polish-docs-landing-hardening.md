# Feature: polish-docs-landing-hardening (backlog: docs, landing, Tailscale sidecar, automatic pin bumps)
Branch: feat/polish-docs-landing-hardening · Runner: bash tests/run-all.sh (Linux, debian:13-slim + git, uid 1000 with passwd entry) · landing: `npm run build` in landing/ · Delivery: one PR, one commit per task. T3 is high risk (item 2, container privileges) and T4 (item 5, CI) -> independent verify.

## Specs
Source: `odd/tasks/priority3-backlog.md` (quoted verbatim).
- S1 "`docs/desarrollo.md` module table omits `lib/tools.sh` (add a docs test against `MODULES`)".
- S2 "`purge` and `self-update` aliases undocumented".
- S3 "Dependabot coverage described incompletely".
- S4 "Landing: no meta description / Open Graph / canonical / favicon (`layouts/Base.astro`)".
- S5 "tabs do not follow the ARIA tabs pattern (`pages/index.astro`, `components/Diagrama.astro`)".
- S6 "Google Fonts render-blocking without `preconnect` to `fonts.gstatic.com`".
- S7 "Tailscale sidecar not hardened (`no-new-privileges`, `mem_limit`, `pids_limit`, `cap_drop: ALL` + `NET_ADMIN`/`NET_RAW`); `TS_AUTHKEY` stays visible in `docker inspect` until the container is recreated; docs recommend a reusable key (prefer one-off, short-lived, tagged)."
- S8 Automatic pin bumps: when the daily `latest` workflow (image built with the latest version of every tool) passes and versions differ from the pins, open (or update) one pull request that bumps the pins with `scripts/update-pins.sh`. Token: `secrets.PINS_BOT_TOKEN` when set (the PR triggers CI), else `GITHUB_TOKEN` (CI must be started by hand); documented.

## Tasks
- [x] T1 S1-S3 worker (8ed3f73) — docs/desarrollo.md, docs/operacion.md, tests/docs.test.sh
- [x] T2 S4-S6 worker (21f4b1c) — landing/src/**, landing/public/**
- [x] T3 S7 worker (38b4779) — docker-compose.yml, tests/hardening.test.sh, docs/configuracion.md, README.md, env.example · Risk item 2
- [x] T4 S8 worker (5d2a36f) — .github/workflows/latest.yml, scripts/update-pins.sh, tests (update-pins/ci), docs/desarrollo.md · Risk item 5
- [ ] T5 verify T3+T4, full suite, PR

## Log
- L1 "si dale sigue con eso para ir mejorando mas el proyecto" (2026-12-11), answering the proposal: docs/landing pending items, cap_drop for the Tailscale sidecar and automatic npm version bumps.
- L2 Decisions (2026-12-11): Tailscale -> "Sí, probalo local y lo valido en la VPS" (local proof stops at tailscaled starting and asking for login; the user validates the real connection on the VPS after merge). Pin bump token -> user asked "que me recomiendas?"; recommendation applied: PINS_BOT_TOKEN (fine-grained PAT scoped to the repo, Contents + Pull requests RW) when present, GITHUB_TOKEN fallback.
- L3 T1 done (2026-12-11), S1-S3. S1: `tests/docs.test.sh` now has `t_module_table_lists_every_module_setup_loads`, which derives the real module list from the `source .../lib/*.sh` lines of `setup.sh` and checks both directions against the table in `docs/desarrollo.md`; RED 94 ok / 2 fallos (`lib/tools.sh`, `lib/image.sh` missing), then the table got both rows (plus the "add a module" note now names the table) -> GREEN 98 ok / 0. S2: `docs/operacion.md` documents `self-update` (= `upgrade`; setup.sh only, `aiws self-update` says command unknown) and `purge` (= `uninstall --all`, also via `aiws purge`). S3: the Dependabot paragraph now covers the four weekly ecosystems with their commit prefixes, the intentional Debian major ignore (patches still arrive), landing minor/patch grouped in one PR with security updates separate, and that images pinned in `run:` (shellcheck/hadolint/trivy) are bumped by hand. Evidence: `bash $TMPDIR/lt.sh docs modules` -> docs 98 ok / 0 fallos, modules 148 ok / 0 fallos (debian:13-slim, uid 1000).
- L4 T2 (21f4b1c): no landing test suite; RED = built dist/index.html had 0 description/og/icon/gstatic/tabpanel/aria-controls; GREEN = `npm run build` OK and all tags present (role=tablist 2, tabpanel 9, aria-controls 8). Browser proof with playwright-cli (gentle-browser not installed): ArrowLeft/Right/Home/End move focus + aria-selected with roving tabindex on both tablists, click on diagram nodes preserved, 0 console errors. Open question: no site URL configured anywhere, so canonical/og:url are emitted only when `site` is set in landing/astro.config.mjs; no og:image asset exists.
- L5 T3 (38b4779): RED hardening.test.sh 24 ok/10 fails -> GREEN 34/0 (local and debian:13-slim); docs 98/0. Functional (Docker Desktop, throwaway project, no auth key): hardened sidecar reaches NeedsLogin, tailscale0 up, iptables OK, CapEff 0x3000, 23 MiB/256 MiB, 38/256 pids. Leave-one-out: without NET_RAW iptables fails (Permission denied); without NET_ADMIN tailscaled never starts; CHOWN/DAC_OVERRIDE/SETUID/SETGID/FOWNER/KILL not needed. Pending: real login validated by the user on the VPS (L2). Pre-existing doc inconsistency: docs/configuracion.md says TS_IMAGE_TAG defaults to `stable` while compose pins v1.104.1.
- L6 T1 (8ed3f73): RED docs 94/2 (lib/tools.sh and lib/image.sh missing from the table) -> GREEN docs 98/0, modules 148/0.
- L7 T4 (5d2a36f): new job `pins` in latest.yml (needs smoke success; contents+pull-requests write only there; token `secrets.PINS_BOT_TOKEN || github.token`; fixed branch bot/pin-bump; one PR created or edited) and `update-pins.sh --report`. RED update-pins 217/12, security 188/3 -> GREEN update-pins 229/0, security 218/0, ci-changes 36/0, docs 98/0, pins 182/0, smoke 31/0; actionlint and shellcheck clean; differential old vs new update-pins.sh on 11 untouched commands: 0 differences; PR logic run against a local bare repo with stubbed gh. Open design point for the verifier: pins job recomputes "latest" after the smoke run.
- L8 Slice boundary: 476 authored lines in 4 commits (T2 21f4b1c, T3 38b4779, T1 8ed3f73, T4 5d2a36f), past the ~400-line slice. Each commit is one independent work unit and reviewable alone; T3 and T4 are the high-risk ones.
