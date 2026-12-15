targetScope = 'resourceGroup'

@description('Azure region for the Foundry account and project.')
param location string

@minLength(3)
@description('Prefix used to produce deterministic resource names.')
param namePrefix string

@description('Resource ID of the delegated Foundry agent subnet.')
param agentSubnetId string

@description('Resource ID of a user-assigned managed identity. When empty, the account and project use system-assigned identities.')
param userAssignedIdentityResourceId string = ''

@description('Principal ID of the user-assigned managed identity. Required when userAssignedIdentityResourceId is set.')
param userAssignedIdentityPrincipalId string = ''

@description('Name for the Foundry project.')
param projectName string = 'project'

@description('Description of the Foundry project.')
param projectDescription string = 'A private Microsoft Foundry project deployed by FoundryLab.'

@description('Display name of the Foundry project.')
param projectDisplayName string = 'FoundryLab private project'

@description('Model deployment name.')
param modelName string = 'gpt-5-mini'

@description('Model provider format.')
param modelFormat string = 'OpenAI'

@description('Model version.')
param modelVersion string = '2025-08-07'

@description('Model deployment SKU name.')
param modelSkuName string = 'GlobalStandard'

@description('Model deployment capacity in thousands of tokens per minute.')
param modelCapacity int = 30

var compactNamePrefix = toLower(replace(replace(namePrefix, '-', ''), '_', ''))
var resourceToken = uniqueString(subscription().id, resourceGroup().id, namePrefix)
var accountName = take('ai${compactNamePrefix}${resourceToken}', 64)
var resolvedProjectName = take('${projectName}-${resourceToken}', 64)
var useUserAssignedIdentity = !empty(userAssignedIdentityResourceId)
var foundryIdentity = useUserAssignedIdentity ? {
  type: 'UserAssigned'
  userAssignedIdentities: {
    '${userAssignedIdentityResourceId}': {}
  }
} : {
  type: 'SystemAssigned'
}

resource account 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' = {
  name: accountName
  location: location
  kind: 'AIServices'
  sku: {
    name: 'S0'
  }
  identity: foundryIdentity
  properties: {
    allowProjectManagement: true
    customSubDomainName: accountName
    disableLocalAuth: true
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'
      ipRules: []
      virtualNetworkRules: []
    }
    networkInjections: [
      {
        scenario: 'agent'
        subnetArmId: agentSubnetId
        useMicrosoftManagedNetwork: false
      }
    ]
    publicNetworkAccess: 'Disabled'
  }
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-04-01-preview' = {
  parent: account
  name: resolvedProjectName
  location: location
  identity: foundryIdentity
  properties: {
    description: projectDescription
    displayName: projectDisplayName
  }
}

resource modelDeployment 'Microsoft.CognitiveServices/accounts/deployments@2025-04-01-preview' = {
  parent: account
  name: modelName
  dependsOn: [
    project
  ]
  sku: {
    name: modelSkuName
    capacity: modelCapacity
  }
  properties: {
    model: {
      name: modelName
      format: modelFormat
      version: modelVersion
    }
  }
}

output accountId string = account.id
output accountName string = account.name
output projectId string = project.id
output projectName string = project.name
output projectPrincipalId string = useUserAssignedIdentity
  ? userAssignedIdentityPrincipalId
  : project.identity.principalId
output modelDeploymentName string = modelDeployment.name
