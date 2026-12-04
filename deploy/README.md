# Deploying the Codegrove demo site

One command creates the Azure resources and deploys the current working tree:

```bash
az login
DEMO_PASSWORD='choose-a-password' deploy/deploy-demo.sh
```

Optional arguments: resource group (default `codegrove-demo-rg`) and region (default `centralus`).
Run the same command again to redeploy after changes. The first run takes about 10–15 minutes,
mostly the C# runner build and the first start, which applies migrations and seeds all 14 courses.

Needs the Azure CLI, the .NET 10 SDK, Node 22 and `zip` on your Mac (all but the Azure CLI are
already there for local development: `brew install azure-cli`).

## What it creates

| Piece | Azure resource | Address |
| --- | --- | --- |
| App + API (serves the SPA) | App Service B1, Linux, .NET 10 | `https://codegrove-demo-<id>.azurewebsites.net` |
| Preview origin (learner code runs here) | Static Web Apps, Free | `https://<random>.azurestaticapps.net` |
| Database | Azure SQL, Basic (always on) | private to Azure services |

Expected cost: about $18 a month (B1 ~$13, SQL Basic ~$5, Static Web Apps free). Delete it all with
`az group delete -n codegrove-demo-rg`.

The two default hostnames are different sites, so learner code on the preview origin can't reach
the app's cookies or API: the same isolation custom domains will give later.

## Demo mode

The App Service runs with `ASPNETCORE_ENVIRONMENT=Demo` (`src/Codegrove.Api/appsettings.Demo.json`):

- Seeds the demo family: `PixelFox42` (Explorer), `ByteRunner` (Builder), `parent@example.com`,
  `admin@example.com`, all with `DEMO_PASSWORD` (not the README's local password). Changing
  `DEMO_PASSWORD` later doesn't change existing accounts.
- No email is sent, so when a visitor adds an under-13 child the consent link is shown on screen,
  as in Development.
- The web build shows a "Demo site" banner asking visitors not to enter real children's details.
- Migrations run at startup.

**Never use demo mode for real families.** Before that: legal review of the consent flow and
COPPA notices, Azure Communication Services for email, Key Vault + managed identity for secrets,
migrations from CI, custom domains, Application Insights.

## Check it after deploying

1. `https://<app>/api/health` returns `{"status":"ok"}`.
2. Log in as PixelFox42 and finish one challenge of each kind: HTML, CSS, JavaScript (Blocks and Text),
   React, TypeScript, Angular, C#, SQL and a capstone milestone. C# takes a few seconds the first time
   (it downloads .NET).
3. Log in as ByteRunner: Builder lessons and the dark theme.
4. Log in as parent@example.com: both kids show, a child's progress page opens, and adding a new
   under-13 child shows the consent link.
5. In the browser's developer tools, the Console has no "Refused to…" (Content Security Policy) errors.

The same build was checked locally with `deploy/package.sh`, the Demo environment and the
Static Web Apps headers: every challenge kind passed in both bands, with no console errors.

## If something goes wrong

- **Live logs:** `az webapp log tail -g codegrove-demo-rg -n <app>` (turn on with
  `az webapp log config -g codegrove-demo-rg -n <app> --application-logging filesystem`).
- **"Bad Gateway" or the app never starts:** usually the seeder rejecting content, or the database
  not reachable yet. The log says which.
- **Lessons load but code never runs:** the preview origin. Open
  `https://<preview>/csharp-runner/index.html`: it should load (blank page, no 404). The app's CSP
  `frame-src` and the preview's `frame-ancestors` must name each other's exact `https://` origins;
  `package.sh` fills them in from the deployment outputs.
- **Database first-connect timeout:** rerun the deploy, or restart the app:
  `az webapp restart -g codegrove-demo-rg -n <app>`.

## No App Service quota? Use Container Apps

New subscriptions often have 0 App Service (B1) instances, and `deploy-demo.sh` then fails with
`SubscriptionIsOverQuotaForSku`. Request quota (portal: Help + support, Service and subscription
limits, App Service), or deploy the same build to Azure Container Apps instead:

```bash
DEMO_PASSWORD='choose-a-password' deploy/deploy-demo-aca.sh
```

Same database, preview origin and demo mode; the app runs in a container built in Azure
(`az acr build`, no Docker needed locally) from `deploy/container/Dockerfile`, on one replica that stays
warm (`MIN_REPLICAS=0` lets it sleep when idle: cheaper, but the first visit is slow). The address is
`https://codegrove-demo-<id>.<region-id>.azurecontainerapps.io`. Logs:
`az containerapp logs show -g codegrove-demo-rg -n <app> --tail 100`. Templates: `azure/main-aca.bicep`.
Container Apps keeps sign-in keys inside the container, so a restart or redeploy signs everyone out.

## Files

- `azure/main.bicep`: the resources above.
- `package.sh <app-origin> <preview-origin> [--demo]`: builds `deploy/out/api.zip` and
  `deploy/out/preview/` (gitignored). Usable on its own to test a production build locally.
- `deploy-demo.sh`: infrastructure, package, upload, health check.
- `preview-host/staticwebapp.config.json`: the preview origin's headers (placeholders replaced by `package.sh`).
  Only `runner.html`, `csharp-runner/` and `sql-runner/` go to the preview origin, never the app
  (`package.sh` adds an empty `index.html`, because Static Web Apps won't deploy without one; the
  catch-all route answers 404 for it). The header CSP can only tighten each page's own meta CSP.
  `csharp-runner/` and `sql-runner/` get their own CSP because their Web Workers load .wasm from this
  origin and the header is the worker's only CSP. Their file names aren't fingerprinted, so they're
  revalidated (`no-cache`). The file can't hold comments: the Static Web Apps CLI rejects any key
  that isn't in its schema, `$comment` included.
