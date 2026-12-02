# Feature: split-image (agent CLIs live in the user volume; version bumps stop rebuilding the whole image)
Branch: feat/split-image · Runner: bash tests/run-all.sh (Linux; entrypoint tests need Docker) · Delivery: one PR (ask-on-risk).

## Specs
- S1 Every pinned-version / component ARG is declared right before the first RUN that uses it, and layers are ordered by how often they change, so bumping one tool version no longer invalidates apt, Node, uv/mise or Playwright layers (Docker: "all RUN instructions following an ARG instruction use the ARG variable implicitly ... can cause a cache miss"). `^ARG KEY=value` lines keep working with scripts/update-pins.sh and the pins tests.
- S2 Claude Code, Pi and opencode are no longer installed in /usr/local. The image ships `/etc/ai-workspace/tools.lock` (`bin|npm-package|version`, only enabled ones), generated from the same ARGs in one of the last layers.
- S3 `ws-tools sync` (runs as "ai", no root) installs every lock entry into `$NPM_CONFIG_PREFIX` (~/.npm-global) when it is missing, broken (package.json unreadable) or older than the pinned version; a newer version the user updated to is kept (never downgraded); malformed lock lines never reach npm. One sync at a time (flock). Log in ~/.config/ai-workspace/tools-sync.log. `ws-tools status` lists bin, pinned, installed, state.
- S4 The entrypoint runs `ws-tools sync` in the background as "ai" with a clean env and a time limit, so sshd is never delayed and a failed sync (no network) never blocks boot; next boot or `ws-tools sync` retries.
- S5 ws-doctor reports a pinned CLI that is not installed yet with the hint `ws-tools sync`. Docs, AGENTS.md and the Dockerfile header describe where the agent CLIs live.

## Tasks
- [x] T1 S1 inline — Dockerfile ARG placement and layer order · RED pins.test.sh on main (PG_MAJOR and others) -> GREEN
- [x] T2 S2-S5 inline — tools.lock + ws-tools + entrypoint + ws-doctor + docs · RED ws-tools.test.sh (no script) -> GREEN 31/0; entrypoint.test.sh 48/0 on the built image

## Log
- L1 "si dale, arranca con el punto 1" (2026-12-02). Point 1 = split the image: base image with what rarely changes; AI CLIs installed in the user volume from a pinned manifest at first boot.
- L2 Evidence: fix commits 6c08588, 0c63ed7, 4db00a3, 7e1ea4a (self-updating tools vs root-owned /usr/local), bea44ba (Pi package rename). Docker docs (context7 /docker/docs) confirm top-level ARGs invalidate every later RUN.
- L3 Scope decision: Playwright (+ browsers), pnpm and NPM_EXTRA_PACKAGES stay in the image (browser revisions are tied to the baked playwright-core; that is point 2). gentle-ai/herdr keep their existing user-copy mechanism.
- L4 S3 revised (2026-12-02): an interrupted npm install leaves a dir without a readable package.json; keeping it (as the entrypoint does for binaries) would leave the CLI broken forever, so it is reinstalled.
- L5 Verification (2026-12-02, Docker 29.7.2, local): `docker build` OK; rebuild with `--build-arg CLAUDE_CODE_VERSION=2.1.294` rebuilt only steps 31-33 (tools.lock, AGENTS.md, WORKDIR), everything else CACHED, export 0.1s. Real `ws-tools sync` as ai in the image: claude 2.1.296 + pi 1.6.0 in 18s; second sync no-op; ws-doctor shows "pendiente" before and the ~/.npm-global path after. tests/run-all.sh in debian:13-slim (non-root, --init): 22/22; shellcheck warning level clean; entrypoint.test.sh 48/0 (incl. --network none boot). Environment notes: lock.test.sh hangs if PID 1 does not reap zombies (use --init); entrypoint tests must run from a Linux docker CLI container (Git Bash rewrites container paths). npm 12 prints "install-scripts" warnings for pi deps (@google/genai, protobufjs); pi --version works.
- L6 Next: point 2 (Playwright browsers on demand) after measuring with `docker image history`.
