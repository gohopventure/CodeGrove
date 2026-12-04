#!/usr/bin/env bash
# Builds the two deployable pieces of Codegrove into deploy/out/:
#
#   deploy/out/api/      dotnet publish of the API, with the SPA in wwwroot/   → App Service
#   deploy/out/preview/  runner.html, csharp-runner/, sql-runner/ and the
#                        Static Web Apps config, with the app's origin filled in → Static Web Apps
#
# Usage: deploy/package.sh <app-origin> <preview-origin> [--demo]
#   e.g. deploy/package.sh https://codegrove-demo-abc.azurewebsites.net https://red-sky-123.azurestaticapps.net --demo
#
# Learner code must never be served from the app's origin, so the runner files go ONLY to the
# preview package, and the API package gets everything else.
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <app-origin> <preview-origin> [--demo]" >&2
  exit 2
fi
APP_ORIGIN="${1%/}"
PREVIEW_ORIGIN="${2%/}"
DEMO="${3:-}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/deploy/out"
rm -rf "$OUT"
mkdir -p "$OUT/api" "$OUT/preview"

echo "==> Building the web app (preview origin $PREVIEW_ORIGIN)"
cd "$ROOT/web"
[[ -d node_modules ]] || npm ci
# The C# runner's .NET files aren't committed; build them if they're missing.
[[ -f public/csharp-runner/_framework/dotnet.js ]] || npm run build:csharp
VITE_PREVIEW_ORIGIN="$PREVIEW_ORIGIN" \
VITE_DEMO="$([[ "$DEMO" == "--demo" ]] && echo true || echo false)" \
  npm run build

DIST="$ROOT/web/dist"
for f in runner.html csharp-runner/_framework/dotnet.js sql-runner/worker.js sql-runner/sql-wasm.wasm; do
  [[ -e "$DIST/$f" ]] || { echo "Missing $DIST/$f after the build." >&2; exit 1; }
done

echo "==> Preview package"
cp "$DIST/runner.html" "$OUT/preview/"
cp -R "$DIST/csharp-runner" "$DIST/sql-runner" "$OUT/preview/"
# Static Web Apps won't deploy a folder without an index.html. Visitors still get a 404 for it
# (the config's catch-all route), so it never shows anything.
printf '<!doctype html><title>Codegrove preview</title>\n' > "$OUT/preview/index.html"
# The committed config has placeholder origins; only the app may frame the runners.
sed -e "s#https://app.codegrove.example#$APP_ORIGIN#g" \
    -e "s#https://media.codegrove.example#$APP_ORIGIN#g" \
    "$ROOT/deploy/preview-host/staticwebapp.config.json" > "$OUT/preview/staticwebapp.config.json"
if grep -q "codegrove.example" "$OUT/preview/staticwebapp.config.json"; then
  echo "A placeholder origin is left in staticwebapp.config.json." >&2; exit 1
fi

echo "==> API package"
cd "$ROOT"
dotnet publish src/Codegrove.Api -c Release -o "$OUT/api" --nologo -v q
mkdir -p "$OUT/api/wwwroot"
# Everything from dist except the runners (and source maps, which only help us, not learners).
(cd "$DIST" && find . -type f \
  ! -path './runner.html' ! -path './csharp-runner/*' ! -path './sql-runner/*' ! -name '*.map' \
  -exec sh -c 'mkdir -p "$0/$(dirname "$1")" && cp "$1" "$0/$1"' "$OUT/api/wwwroot" {} \;)
rm -f "$OUT/api/codegrove-dev.db" "$OUT/api"/*.db

(cd "$OUT/api" && zip -qr ../api.zip .)

echo "==> Done"
du -sh "$OUT/api.zip" "$OUT/preview"
