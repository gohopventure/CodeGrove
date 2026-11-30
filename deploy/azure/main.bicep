// Codegrove demo site on Azure, using the default hostnames (no custom domains yet):
//
//   App + API      https://<app>.azurewebsites.net        App Service (Linux, .NET 10), serves the SPA too
//   Preview origin https://<random>.azurestaticapps.net   Static Web Apps: runner.html, csharp-runner/, sql-runner/
//   Database       Azure SQL (Basic tier: always on, about $5 a month)
//
// The two hostnames are different sites, so learner code (on the preview origin) can never reach
// the app's cookies or API: the same isolation the custom domains will give later.
//
// Deployed by deploy/deploy-demo.sh. Tradeoffs for a demo, to revisit before real families:
//   - SQL authentication with a generated password kept in App Service settings (production:
//     managed identity + Key Vault).
//   - Migrations run at startup (Database:MigrateOnStartup in appsettings.Demo.json; production:
//     a migrations bundle run from CI).
//   - One B1 instance, no staging slot, no Application Insights.

@description('Short name used for every resource, e.g. codegrove-demo.')
param baseName string = 'codegrove-demo'

@description('Region for the App Service and database.')
param location string = resourceGroup().location

@description('Static Web Apps is only offered in a few regions.')
@allowed(['centralus', 'eastus2', 'westus2', 'westeurope', 'eastasia'])
param previewLocation string = 'centralus'

@description('SQL administrator login.')
param sqlAdminLogin string = 'cgadmin'

@description('App Service plan size. B1 is the default; F1 is free but limited to 60 CPU minutes a day and has no Always On (use it only while waiting for B1 quota).')
@allowed(['F1', 'B1', 'B2', 'S1', 'P0v3'])
param appSku string = 'B1'

@secure()
@description('SQL administrator password (the deploy script generates one).')
param sqlAdminPassword string

@secure()
@minLength(8)
@description('Password for the seeded demo accounts (PixelFox42, ByteRunner, parent@example.com).')
param demoPassword string

// Globally unique names: the App Service name becomes its hostname.
var suffix = uniqueString(resourceGroup().id)
var webAppName = '${baseName}-${suffix}'
var sqlServerName = '${baseName}-sql-${suffix}'
var appHost = '${webAppName}.azurewebsites.net'

resource preview 'Microsoft.Web/staticSites@2023-12-01' = {
  name: '${baseName}-preview'
  location: previewLocation
  sku: { name: 'Free', tier: 'Free' }
  properties: {
    // Content is uploaded by the deploy script with a deployment token, not from a repo.
    allowConfigFileUpdates: true
    stagingEnvironmentPolicy: 'Disabled'
  }
}

resource sqlServer 'Microsoft.Sql/servers@2023-08-01-preview' = {
  name: sqlServerName
  location: location
  properties: {
    administratorLogin: sqlAdminLogin
    administratorLoginPassword: sqlAdminPassword
    minimalTlsVersion: '1.2'
    publicNetworkAccess: 'Enabled'
  }
}

// 0.0.0.0 to 0.0.0.0 is Azure's "allow Azure services" rule, so the App Service can connect.
resource allowAzure 'Microsoft.Sql/servers/firewallRules@2023-08-01-preview' = {
  parent: sqlServer
  name: 'AllowAzureServices'
  properties: { startIpAddress: '0.0.0.0', endIpAddress: '0.0.0.0' }
}

resource db 'Microsoft.Sql/servers/databases@2023-08-01-preview' = {
  parent: sqlServer
  name: 'Codegrove'
  location: location
  sku: { name: 'Basic', tier: 'Basic', capacity: 5 }
  properties: {
    collation: 'SQL_Latin1_General_CP1_CI_AS'
    maxSizeBytes: 2147483648
  }
}

resource plan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: '${baseName}-plan'
  location: location
  kind: 'linux'
  sku: { name: appSku }
  properties: { reserved: true }
}

resource web 'Microsoft.Web/sites@2023-12-01' = {
  name: webAppName
  location: location
  kind: 'app,linux'
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'DOTNETCORE|10.0'
      alwaysOn: appSku != 'F1' // the Free tier doesn't allow Always On
      http20Enabled: true
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      healthCheckPath: '/api/health'
      appSettings: [
        { name: 'ASPNETCORE_ENVIRONMENT', value: 'Demo' }
        { name: 'Demo__Password', value: demoPassword }
        { name: 'App__BaseUrl', value: 'https://${appHost}' }
        { name: 'App__PreviewOrigin', value: 'https://${preview.properties.defaultHostname}' }
        { name: 'App__MediaOrigin', value: 'https://${appHost}' }
        // First start applies migrations and seeds all 14 courses; give it time.
        { name: 'WEBSITES_CONTAINER_START_TIME_LIMIT', value: '600' }
      ]
      connectionStrings: [
        {
          name: 'Default'
          type: 'SQLAzure'
          connectionString: 'Server=tcp:${sqlServer.properties.fullyQualifiedDomainName},1433;Database=${db.name};User ID=${sqlAdminLogin};Password=${sqlAdminPassword};Encrypt=True;TrustServerCertificate=False;Connection Timeout=60;'
        }
      ]
    }
  }
}

output webAppName string = web.name
output appHost string = appHost
output previewName string = preview.name
output previewHost string = preview.properties.defaultHostname
