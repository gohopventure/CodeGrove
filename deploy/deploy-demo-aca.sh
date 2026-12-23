#!/usr/bin/env bash
# Creates (or updates) the Codegrove demo site on Azure Container Apps and deploys the current
# working tree. Use this when the subscription has no App Service quota; otherwise deploy-demo.sh.
# Safe to run again: each run builds a new image and rolls the app to it.
#
# Needs: Azure CLI (logged in: az login), .NET 10 SDK, Node 22, zip. No Docker: the image is
# built in Azure with `az acr build`.
#
# Usage:
#   DEMO_PASSWORD='pick-a-password' deploy/deploy-demo-aca.sh [resource-group] [location]
#   MIN_REPLICAS=0 ...   lets the app sleep when idle (cheaper, slow first visit)
set -euo pipefail

RG="${1:-codegrove-demo-rg}"
LOCATION="${2:-centralus}"
MIN_REPLICAS="${MIN_REPLICAS:-1}"
: "${DEMO_PASSWORD:?Set DEMO_PASSWORD (8+ characters) to the password for the demo accounts.}"
if [[ ${#DEMO_PASSWORD} -lt 8 ]]; then echo "DEMO_PASSWORD needs 8+ characters." >&2; exit 2; fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
for tool in az dotnet node zip; do
  command -v "$tool" >/dev/null || { echo "$tool isn't installed." >&2; exit 1; }
done
az account show --query name -o tsv >/dev/null || { echo "Run az login first." >&2; exit 1; }
echo "Subscription: $(az account show --query name -o tsv)"

# The containerapp commands live in a CLI extension; install it up front so nothing prompts.
az extension add --name containerapp --upgrade -o none --only-show-errors

echo "==> Resource providers (once per subscription)"
for ns in Microsoft.App Microsoft.ContainerRegistry Microsoft.ManagedIdentity Microsoft.Sql Microsoft.Web; do
  az provider register --namespace "$ns" --wait -o none
done

echo "==> Resource group $RG ($LOCATION)"
az group create -n "$RG" -l "$LOCATION" -o none

# SQL password: generated on the first run, read back from the app's secret on later runs.
SQL_PASSWORD=""
EXISTING_APP="$(az containerapp list -g "$RG" --query "[?starts_with(name, 'codegrove-demo-')].name | [0]" -o tsv 2>/dev/null || true)"
if [[ -n "$EXISTING_APP" ]]; then
  CONN="$(az containerapp secret show -g "$RG" -n "$EXISTING_APP" --secret-name sql-conn --query value -o tsv 2>/dev/null || true)"
  SQL_PASSWORD="$(printf '%s' "$CONN" | sed -n 's/.*Password=\([^;]*\);.*/\1/p')"
fi
[[ -n "$SQL_PASSWORD" ]] || SQL_PASSWORD="Cg1-$(openssl rand -hex 16)"

deploy() {
  az deployment group create -g "$RG" -n codegrove-demo-aca \
    --template-file "$ROOT/deploy/azure/main-aca.bicep" \
    --parameters location="$LOCATION" sqlAdminPassword="$SQL_PASSWORD" demoPassword="$DEMO_PASSWORD" \
                 minReplicas="$MIN_REPLICAS" image="$1" \
    -o none
}
out() { az deployment group show -g "$RG" -n codegrove-demo-aca --query "properties.outputs.$1.value" -o tsv; }

echo "==> Infrastructure, first pass (a few minutes on the first run)"
CURRENT_IMAGE=""
[[ -n "$EXISTING_APP" ]] && CURRENT_IMAGE="$(az containerapp show -g "$RG" -n "$EXISTING_APP" \
  --query "properties.template.containers[0].image" -o tsv 2>/dev/null || true)"
deploy "$CURRENT_IMAGE"
APP_NAME="$(out appName)"; APP_HOST="$(out appHost)"
REGISTRY="$(out registryName)"; REGISTRY_SERVER="$(out registryServer)"
PREVIEW_NAME="$(out previewName)"; PREVIEW_HOST="$(out previewHost)"
echo "App:     https://$APP_HOST"
echo "Preview: https://$PREVIEW_HOST"

"$ROOT/deploy/package.sh" "https://$APP_HOST" "https://$PREVIEW_HOST" --demo

echo "==> Uploading the preview origin"
TOKEN="$(az staticwebapp secrets list -n "$PREVIEW_NAME" -g "$RG" --query properties.apiKey -o tsv)"
npx -y @azure/static-web-apps-cli@2 deploy "$ROOT/deploy/out/preview" \
  --swa-config-location "$ROOT/deploy/out/preview" \
  --deployment-token "$TOKEN" --env production

echo "==> Building the image in Azure"
TAG="$(date -u +%Y%m%d-%H%M%S)"
cp "$ROOT/deploy/container/Dockerfile" "$ROOT/deploy/out/api/Dockerfile"
az acr build -r "$REGISTRY" -t "codegrove:$TAG" "$ROOT/deploy/out/api" -o none
IMAGE="$REGISTRY_SERVER/codegrove:$TAG"

echo "==> Infrastructure, second pass: the app on $IMAGE"
echo "    (the first start migrates and seeds; this can take several minutes)"
deploy "$IMAGE"

echo "==> Waiting for https://$APP_HOST/api/health"
DEADLINE=$((SECONDS + 600))
while (( SECONDS < DEADLINE )); do
  if curl -fsS -m 10 "https://$APP_HOST/api/health" >/dev/null 2>&1; then
    echo "Up. Open https://$APP_HOST and log in as PixelFox42, ByteRunner or parent@example.com."
    exit 0
  fi
  sleep 10
done
echo "Not answering after 10 minutes. Logs: az containerapp logs show -g $RG -n $APP_NAME --tail 100" >&2
exit 1
