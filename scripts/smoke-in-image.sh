#!/usr/bin/env bash
# =============================================================================
# smoke-in-image.sh - checks a built image from the inside, as the "ai" user with a login shell:
#
#   docker run --rm --user ai -v "$PWD/scripts/smoke-in-image.sh:/tmp/smoke.sh:ro" --entrypoint zsh IMAGE \
#     -lc 'bash /tmp/smoke.sh'
#
# 1. every tool in SMOKE_REQUIRED is on the PATH
# 2. "ws-tools sync" installs the agent CLIs of tools.lock and the browsers of browsers.lock (what first boot does)
# 3. each agent CLI answers --version (a new version can install fine and still not start)
# 4. Chromium really launches: headless-shell through the playwright library, full Chromium through playwright-cli
#
# Used by .github/workflows/latest.yml, which builds the image with the latest version of every tool.
# Prints "FALTA: x" / "FALLA: x" for each problem and exits 1 if there was any.
# =============================================================================
set -uo pipefail

TOOLS_LOCK="${AIWS_TOOLS_LOCK:-/etc/ai-workspace/tools.lock}"
BROWSERS_LOCK="${AIWS_BROWSERS_LOCK:-/etc/ai-workspace/browsers.lock}"
PW_LIB="${SMOKE_PLAYWRIGHT_LIB:-/usr/local/lib/node_modules/playwright}"
read -ra REQUIRED <<< "${SMOKE_REQUIRED:-node npm pnpm git gh psql uv mise devdb ws-doctor ws-tools playwright playwright-cli playwright-mcp herdr doppler gentle-ai}"

failed=0
problem() { echo "$*"; failed=1; }

echo "== herramientas"
for c in "${REQUIRED[@]}"; do
  if command -v "$c" >/dev/null; then echo "ok $c"; else problem "FALTA: $c"; fi
done

echo "== ws-tools sync (CLIs de agentes y navegadores, como en el primer arranque)"
ws-tools sync || problem "FALLA: ws-tools sync (detalle en ~/.config/ai-workspace/tools-sync.log)"
ws-tools status || true

echo "== CLIs de agentes"
if [[ -r "$TOOLS_LOCK" ]]; then
  while IFS='|' read -r bin _; do
    [[ -z "$bin" || "$bin" == \#* ]] && continue
    if out="$(timeout 60 "$bin" --version 2>&1)"; then echo "ok $bin ${out%%$'\n'*}"; else problem "FALLA: $bin --version: ${out%%$'\n'*}"; fi
  done < "$TOOLS_LOCK"
fi

if [[ -s "$BROWSERS_LOCK" ]]; then
  echo "== Chromium"
  js="const {chromium}=require(process.argv[1]);
chromium.launch().then(async b=>{const p=await b.newPage();await p.setContent('<h1>ok</h1>');
if(await p.textContent('h1')!=='ok')throw new Error('contenido inesperado');await b.close()})
.catch(e=>{console.error(e.message);process.exit(1)});"
  if timeout 120 node -e "$js" "$PW_LIB"; then echo "ok chromium (librería playwright, headless-shell)"
  else problem "FALLA: la librería playwright no abre Chromium"; fi
  dir="$(mktemp -d)"
  if (cd "$dir" && timeout 120 playwright-cli open 'data:text/html,<title>smoke</title>' >/dev/null); then echo "ok chromium (playwright-cli)"
  else problem "FALLA: playwright-cli no abre Chromium"; fi
  (cd "$dir" && timeout 30 playwright-cli close >/dev/null 2>&1) || true
  rm -rf "$dir"
fi

exit "$failed"
