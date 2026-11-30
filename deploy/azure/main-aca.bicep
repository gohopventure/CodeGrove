// Codegrove demo site on Azure Container Apps: the alternative to main.bicep for subscriptions
// without App Service quota (new subscriptions often start at 0 B1 instances).
//
//   App + API      https://<app>.<env-domain>.azurecontainerapps.io   Container Apps (consumption)
//   Preview origin https://<random>.azurestaticapps.net                Static Web Apps (as main.bicep)
//   Database       Azure SQL Basic                                      (as main.bicep)
//   Images         Azure Container Registry Basic, pulled with a managed identity
//
// Deployed in two passes by deploy/deploy-demo-aca.sh: first without `image` (creates everything
// except the app, so the image can be built into the registry), then with it.
//
// Demo tradeoffs, on top of main.bicep's: one replica (data protection keys live in the container,
// so a restart signs everyone out, and more replicas would need shared keys).

param baseName string = 'codegrove-demo'
param location string = resourceGroup().location

@allowed(['centralus', 'eastus2', 'westus2', 'westeurope', 'eastasia'])
param previewLocation string = 'centralus'

param sqlAdminLogin string = 'cgadmin'

@secure()
param sqlAdminPassword string

@secure()
@minLength(8)
param demoPassword string

@description('Container image to run, e.g. <registry>.azurecr.io/codegrove:20261130-1200. Empty = first pass, no app yet.')
param image string = ''

@description('1 keeps the app warm (no slow first visit); 0 lets it sleep when idle to save money.')
@allowed([0, 1])
param minReplicas int = 1

var suffix = uniqueString(resourceGroup().id)
var appName = '${baseName}-${suffix}'
var sqlServerName = '${baseName}-sql-${suffix}'

resource preview 'Microsoft.Web/staticSites@2023-12-01' = {
  name: '${baseName}-preview'
  location: previewLocation
  sku: { name: 'Free', tier: 'Free' }
  properties: {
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

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: replace('cg${baseName}${suffix}', '-', '')
  location: location
  sku: { name: 'Basic' }
  properties: { adminUserEnabled: false }
}

resource pullIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: '${baseName}-pull'
  location: location
}

// AcrPull, so the app can pull its image without registry passwords.
resource acrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(registry.id, pullIdentity.id, 'acrpull')
  scope: registry
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '7f951dda-4ed3-4680-a7ca-43fe172d538d')
    principalId: pullIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource env 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: '${baseName}-env'
  location: location
  properties: {}
}

var appHost = '${appName}.${env.properties.defaultDomain}'

resource app 'Microsoft.App/containerApps@2024-03-01' = if (!empty(image)) {
  name: appName
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${pullIdentity.id}': {} }
  }
  dependsOn: [acrPull]
  properties: {
    managedEnvironmentId: env.id
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: true
        targetPort: 8080
        transport: 'auto'
        allowInsecure: false
      }
      registries: [
        { server: registry.properties.loginServer, identity: pullIdentity.id }
      ]
      secrets: [
        {
          name: 'sql-conn'
          value: 'Server=tcp:${sqlServer.properties.fullyQualifiedDomainName},1433;Database=${db.name};User ID=${sqlAdminLogin};Password=${sqlAdminPassword};Encrypt=True;TrustServerCertificate=False;Connection Timeout=60;'
        }
        { name: 'demo-password', value: demoPassword }
      ]
    }
    template: {
      containers: [
        {
          name: 'api'
          image: image
          resources: { cpu: json('0.5'), memory: '1Gi' }
          env: [
            { name: 'ASPNETCORE_ENVIRONMENT', value: 'Demo' }
            { name: 'ConnectionStrings__Default', secretRef: 'sql-conn' }
            { name: 'Demo__Password', secretRef: 'demo-password' }
            { name: 'App__BaseUrl', value: 'https://${appHost}' }
            { name: 'App__PreviewOrigin', value: 'https://${preview.properties.defaultHostname}' }
            { name: 'App__MediaOrigin', value: 'https://${appHost}' }
          ]
          probes: [
            // The first start applies migrations and seeds all 14 courses before it listens:
            // allow up to about 10 minutes.
            {
              type: 'Startup'
              httpGet: { path: '/api/health', port: 8080 }
              initialDelaySeconds: 10
              periodSeconds: 60
              timeoutSeconds: 5
              failureThreshold: 10
            }
            {
              type: 'Liveness'
              httpGet: { path: '/api/health', port: 8080 }
              periodSeconds: 30
              timeoutSeconds: 5
              failureThreshold: 3
            }
          ]
        }
      ]
      scale: { minReplicas: minReplicas, maxReplicas: 1 }
    }
  }
}

output appName string = appName
output appHost string = appHost
output registryName string = registry.name
output registryServer string = registry.properties.loginServer
output previewName string = preview.name
output previewHost string = preview.properties.defaultHostname
