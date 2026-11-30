targetScope = 'resourceGroup'

@description('Name of the scenario-owned Foundry account.')
param accountName string

@minLength(1)
@maxLength(64)
@description('Stable model deployment name used in inference requests.')
param deploymentName string

@minLength(1)
@description('Versioned model URI from the Foundry azure-huggingface registry.')
param modelId string

@minLength(1)
@description('Compatible versioned deployment template URI from the model catalog.')
param deploymentTemplateId string

@allowed([
  'A100_80GB'
  'H100_80GB'
  'H200_141GB'
  'MI300_192GB'
])
@description('Accelerator family supported by the selected deployment template and quota.')
param acceleratorType string

@minValue(1)
@description('Number of model instances, not TPM or number of GPUs. Each instance is billed hourly.')
param instanceCount int = 1

resource account 'Microsoft.CognitiveServices/accounts@2026-05-01' existing = {
  name: accountName
}

resource deployment 'Microsoft.CognitiveServices/accounts/managedComputeDeployments@2026-05-15-preview' = {
  parent: account
  name: deploymentName
  sku: {
    name: 'GlobalManagedCompute'
    capacity: instanceCount
  }
  properties: {
    model: modelId
    deploymentTemplate: deploymentTemplateId
    acceleratorType: acceleratorType
  }
}

output id string = deployment.id
output name string = deployment.name
output endpoint string = 'https://${accountName}.services.ai.azure.com/openai/v1'
