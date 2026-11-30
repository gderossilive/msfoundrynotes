targetScope = 'resourceGroup'

param accountName string
param deploymentName string
param modelId string
param deploymentTemplateId string
param acceleratorType string
param instanceCount int
param deployerPrincipalId string

resource account 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' existing = {
  name: accountName
}

module model '../../../../modules/managed-compute/model-deployment/main.bicep' = {
  name: 'managed-compute-model'
  params: {
    accountName: accountName
    deploymentName: deploymentName
    modelId: modelId
    deploymentTemplateId: deploymentTemplateId
    acceleratorType: acceleratorType
    instanceCount: instanceCount
  }
}

// Managed Compute inference needs Foundry User at account scope; the OpenAI User role only covers Azure OpenAI deployments.
resource deployerFoundryUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(account.id, deployerPrincipalId, 'Foundry User')
  scope: account
  properties: {
    principalId: deployerPrincipalId
    principalType: 'User'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '53ca6127-db72-4b80-b1b0-d745d6d5456d')
  }
}

output deploymentId string = model.outputs.id
output deploymentName string = model.outputs.name
output endpoint string = model.outputs.endpoint
