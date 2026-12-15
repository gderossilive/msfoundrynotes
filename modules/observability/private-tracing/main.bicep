targetScope = 'resourceGroup'

@description('Azure region for monitoring resources and the private endpoint.')
param location string

@minLength(3)
@description('Prefix used to produce deterministic resource names.')
param namePrefix string

@description('Name of the Foundry account connected to Application Insights.')
param accountName string

@description('Object ID of the Foundry project managed identity.')
param projectPrincipalId string

@description('Resource ID of the virtual network linked to Azure Monitor DNS zones.')
param vnetId string

@description('Resource ID of the private endpoint subnet.')
param privateEndpointSubnetId string

var resourceToken = uniqueString(subscription().id, resourceGroup().id, namePrefix)
var workspaceName = take('law${resourceToken}', 63)
var appInsightsName = take('appi${resourceToken}', 63)
var scopeName = take('ampls${resourceToken}', 63)
var monitorZoneNames = [
  'privatelink.monitor.azure.com'
  'privatelink.oms.opinsights.azure.com'
  'privatelink.ods.opinsights.azure.com'
  'privatelink.agentsvc.azure-automation.net'
]

resource account 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' existing = {
  name: accountName
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: workspaceName
  location: location
  properties: {
    publicNetworkAccessForIngestion: 'Disabled'
    publicNetworkAccessForQuery: 'Disabled'
    retentionInDays: 30
    sku: {
      name: 'PerGB2018'
    }
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: appInsightsName
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: workspace.id
    publicNetworkAccessForIngestion: 'Disabled'
    publicNetworkAccessForQuery: 'Disabled'
  }
}

resource accountConnection 'Microsoft.CognitiveServices/accounts/connections@2025-04-01-preview' = {
  parent: account
  name: '${account.name}-appinsights'
  properties: {
    category: 'AppInsights'
    target: appInsights.id
    authType: 'ApiKey'
    isSharedToAll: true
    credentials: {
      key: appInsights.properties.ConnectionString
    }
    metadata: {
      ApiType: 'Azure'
      ResourceId: appInsights.id
    }
  }
}

resource logAnalyticsReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(appInsights.id, projectPrincipalId, 'Log Analytics Reader')
  scope: appInsights
  properties: {
    principalId: projectPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '73c42c96-874c-492b-b04d-ab87d138a893')
  }
}

resource privilegedMonitoringReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(appInsights.id, projectPrincipalId, 'Privileged Monitoring Data Reader')
  scope: appInsights
  properties: {
    principalId: projectPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'dbc9c667-e97f-4491-aee6-90b9cf960190')
  }
}

resource privateLinkScope 'Microsoft.Insights/privateLinkScopes@2021-07-01-preview' = {
  name: scopeName
  location: 'global'
  properties: {
    accessModeSettings: {
      ingestionAccessMode: 'PrivateOnly'
      queryAccessMode: 'PrivateOnly'
    }
  }
}

resource scopeAppInsights 'Microsoft.Insights/privateLinkScopes/scopedResources@2021-07-01-preview' = {
  parent: privateLinkScope
  name: 'appinsights'
  properties: {
    linkedResourceId: appInsights.id
  }
}

resource scopeWorkspace 'Microsoft.Insights/privateLinkScopes/scopedResources@2021-07-01-preview' = {
  parent: privateLinkScope
  name: 'workspace'
  properties: {
    linkedResourceId: workspace.id
  }
}

resource monitorZones 'Microsoft.Network/privateDnsZones@2020-06-01' = [
  for zoneName in monitorZoneNames: {
    name: zoneName
    location: 'global'
  }
]

resource monitorZoneLinks 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [
  for (zoneName, index) in monitorZoneNames: {
    parent: monitorZones[index]
    name: '${namePrefix}-link'
    location: 'global'
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: vnetId
      }
    }
  }
]

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: '${scopeName}-private-endpoint'
  location: location
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    privateLinkServiceConnections: [
      {
        name: '${scopeName}-connection'
        properties: {
          groupIds: [
            'azuremonitor'
          ]
          privateLinkServiceId: privateLinkScope.id
        }
      }
    ]
  }
  dependsOn: [
    scopeAppInsights
    scopeWorkspace
  ]
}

resource dnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = {
  parent: privateEndpoint
  name: '${scopeName}-dns'
  properties: {
    privateDnsZoneConfigs: [
      for (zoneName, index) in monitorZoneNames: {
        name: replace(zoneName, '.', '-')
        properties: {
          privateDnsZoneId: monitorZones[index].id
        }
      }
    ]
  }
  dependsOn: [
    monitorZoneLinks
  ]
}

output appInsightsId string = appInsights.id
output appInsightsName string = appInsights.name
output workspaceId string = workspace.id
output privateLinkScopeId string = privateLinkScope.id
output privateEndpointId string = privateEndpoint.id
