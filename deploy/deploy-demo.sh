#!/usr/bin/env bash
# Creates (or updates) the Codegrove demo site on Azure and deploys the current working tree.
# Safe to run again: the infrastructure step is idempotent, and each run redeploys the code.
#
# Needs: Azure CLI (logged in: az login), .NET 10 SDK, Node 22, zip.
#
# Usage:
#   DEMO_PASSWORD='pick-a-password' deploy/deploy-demo.sh [resource-group] [location]
#   APP_SKU=F1 DEMO_PASSWORD=... deploy/deploy-demo.sh    (plan size; default B1)
#
# DEMO_PASSWORD is what you'll share with people trying the demo (PixelFox42, ByteRunner,
# parent@example.com). It only applies to accounts created on the first run.
set -euo pipefail

RG="${1:-codegrove-demo-rg}"
LOCATION="${2:-centralus}"
APP_SKU="${APP_SKU:-B1}"
: "${DEMO_PASSWORD:?Set DEMO_PASSWORD (8+ characters) to the password for the demo accounts.}"
if [[ ${#DEMO_PASSWORD} -lt 8 ]]; then echo "DEMO_PASSWORD needs 8+ characters." >&2; exit 2; fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
for tool in az dotnet node zip; do
  command -v "$tool" >/dev/null || { echo "$tool isn't installed." >&2; exit 1; }
done
az account show --query name -o tsv >/dev/null || { echo "Run az login first." >&2; exit 1; }
echo "Subscription: $(az account show --query name -o tsv)"

echo "==> Resource group $RG ($LOCATION)"
az group create -n "$RG" -l "$LOCATION" -o none

# The SQL password is generated on the first run. On later runs it's read back from the app's
# connection string, so a rerun doesn't change it under the running app.
SQL_PASSWORD=""
EXISTING_APP="$(az webapp list -g "$RG" --query "[?starts_with(name, 'codegrove-demo-')].name | [0]" -o tsv 2>/dev/null || true)"
if [[ -n "$EXISTING_APP" ]]; then
  CONN="$(az webapp config connection-string list -g "$RG" -n "$EXISTING_APP" \
    --query "[?name=='Default'].value.value | [0]" -o tsv 2>/dev/null || true)"
  SQL_PASSWORD="$(printf '%s' "$CONN" | sed -n 's/.*Password=\([^;]*\);.*/\1/p')"
fi
[[ -n "$SQL_PASSWORD" ]] || SQL_PASSWORD="Cg1-$(openssl rand -hex 16)"

echo "==> Infrastructure (a few minutes on the first run)"
az deployment group create -g "$RG" -n codegrove-demo \
  --template-file "$ROOT/deploy/azure/main.bicep" \
  --parameters location="$LOCATION" sqlAdminPassword="$SQL_PASSWORD" demoPassword="$DEMO_PASSWORD" appSku="$APP_SKU" \
  -o none
out() { az deployment group show -g "$RG" -n codegrove-demo --query "properties.outputs.$1.value" -o tsv; }
WEB_APP="$(out webAppName)"; APP_HOST="$(out appHost)"
PREVIEW_NAME="$(out previewName)"; PREVIEW_HOST="$(out previewHost)"
echo "App:     https://$APP_HOST"
echo "Preview: https://$PREVIEW_HOST"

"$ROOT/deploy/package.sh" "https://$APP_HOST" "https://$PREVIEW_HOST" --demo

echo "==> Uploading the preview origin"
TOKEN="$(az staticwebapp secrets list -n "$PREVIEW_NAME" -g "$RG" --query properties.apiKey -o tsv)"
npx -y @azure/static-web-apps-cli@2 deploy "$ROOT/deploy/out/preview" \
  --swa-config-location "$ROOT/deploy/out/preview" \
  --deployment-token "$TOKEN" --env production

echo "==> Uploading the app (it restarts, migrates and seeds; first start takes a few minutes)"
az webapp deploy -g "$RG" -n "$WEB_APP" --src-path "$ROOT/deploy/out/api.zip" --type zip -o none

echo "==> Waiting for https://$APP_HOST/api/health"
DEADLINE=$((SECONDS + 600))
while (( SECONDS < DEADLINE )); do
  if curl -fsS -m 10 "https://$APP_HOST/api/health" >/dev/null 2>&1; then
    echo "Up. Open https://$APP_HOST and log in as PixelFox42, ByteRunner or parent@example.com."
    exit 0
  fi
  sleep 10
done
echo "Not answering after 10 minutes. Logs: az webapp log tail -g $RG -n $WEB_APP" >&2
exit 1
