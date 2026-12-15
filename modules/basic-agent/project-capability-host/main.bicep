targetScope = 'resourceGroup'

@description('Name of the Microsoft Foundry account that owns the project.')
param accountName string

@description('Name of the Microsoft Foundry project that owns the capability host.')
param projectName string

@description('Name of the project capability host.')
param capabilityHostName string = 'agents'

@description('Whether to create an account-scope capability host. Network injection creates it automatically.')
param createAccountCapabilityHost bool = true

resource account 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' existing = {
  name: accountName
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-04-01-preview' existing = {
  parent: account
  name: projectName
}

resource accountCapabilityHost 'Microsoft.CognitiveServices/accounts/capabilityHosts@2025-04-01-preview' = if (createAccountCapabilityHost) {
  parent: account
  name: capabilityHostName
  properties: {
    capabilityHostKind: 'Agents'
  }
}

resource capabilityHost 'Microsoft.CognitiveServices/accounts/projects/capabilityHosts@2025-04-01-preview' = {
  parent: project
  name: capabilityHostName
  dependsOn: [
    accountCapabilityHost
  ]
  properties: {
  }
}

output capabilityHostId string = capabilityHost.id
output capabilityHostName string = capabilityHost.name
