targetScope = 'resourceGroup'

@description('Azure region for resources in this scenario.')
param location string

@description('azd environment name used to derive resource names.')
param environmentName string

@description('Address space for the virtual network.')
param vnetAddressSpace string = '10.30.0.0/16'

@description('CIDR range for the Foundry agent subnet.')
param agentSubnetPrefix string = '10.30.0.0/24'

@description('CIDR range for the private endpoint subnet.')
param privateEndpointSubnetPrefix string = '10.30.1.0/24'

@description('Whether to create Azure Bastion and a private test jumpbox.')
param enableJumpbox bool = false

@description('CIDR range for the private test jumpbox subnet.')
param jumpboxSubnetPrefix string = '10.30.2.0/24'

@description('CIDR range for the Azure Bastion subnet used with the optional test jumpbox.')
param bastionSubnetPrefix string = '10.30.3.0/26'

@secure()
@description('SSH public key for the jumpbox administrator. Required when enableJumpbox is true.')
param jumpboxSshPublicKey string = ''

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

var normalizedEnvironmentName = toLower(replace(environmentName, '_', '-'))
var namePrefix = length(take(normalizedEnvironmentName, 20)) >= 3
  ? take(normalizedEnvironmentName, 20)
  : 'dev'
var agentSubnetId = resourceId('Microsoft.Network/virtualNetworks/subnets', '${namePrefix}-vnet', 'agent')

module network '../../../../../modules/private-network/basic-agent-vnet/main.bicep' = {
  params: {
    location: location
    namePrefix: namePrefix
    vnetAddressSpace: vnetAddressSpace
    agentSubnetPrefix: agentSubnetPrefix
    privateEndpointSubnetPrefix: privateEndpointSubnetPrefix
    enableJumpbox: enableJumpbox
    jumpboxSubnetPrefix: jumpboxSubnetPrefix
  }
}

module dns '../../../../../modules/private-network/foundry-private-dns/main.bicep' = {
  params: {
    namePrefix: namePrefix
    vnetId: network.outputs.vnetId
  }
}

module foundryProject '../../../../../modules/core/private-foundry-project/main.bicep' = {
  dependsOn: [
    network
  ]
  params: {
    location: location
    namePrefix: namePrefix
    agentSubnetId: agentSubnetId
    projectName: 'private-basic-setup'
    projectDescription: 'A private Basic Setup project deployed by FoundryLab lane 01c-basic-setup.'
    projectDisplayName: 'FoundryLab private basic setup'
    modelName: modelName
    modelFormat: modelFormat
    modelVersion: modelVersion
    modelSkuName: modelSkuName
    modelCapacity: modelCapacity
  }
}

module privateEndpoint '../../../../../modules/private-network/foundry-account-private-endpoint/main.bicep' = {
  params: {
    location: location
    accountName: foundryProject.outputs.accountName
    privateEndpointSubnetId: network.outputs.privateEndpointSubnetId
    privateDnsZones: dns.outputs.zones
  }
}

module basicAgent '../../../../../modules/basic-agent/project-capability-host/main.bicep' = {
  params: {
    accountName: foundryProject.outputs.accountName
    projectName: foundryProject.outputs.projectName
    createAccountCapabilityHost: false
  }
}

module tracing '../../../../../modules/observability/private-tracing/main.bicep' = {
  params: {
    location: location
    namePrefix: namePrefix
    accountName: foundryProject.outputs.accountName
    projectPrincipalId: foundryProject.outputs.projectPrincipalId
    vnetId: network.outputs.vnetId
    privateEndpointSubnetId: network.outputs.privateEndpointSubnetId
  }
}

module jumpbox '../../../../../modules/private-network/test-jumpbox/main.bicep' = if (enableJumpbox) {
  params: {
    location: location
    namePrefix: namePrefix
    vnetName: network.outputs.vnetName
    subnetId: network.outputs.jumpboxSubnetId
    bastionSubnetPrefix: bastionSubnetPrefix
    sshPublicKey: jumpboxSshPublicKey
    foundryAccountId: foundryProject.outputs.accountId
  }
}

output AZURE_AI_ACCOUNT_ID string = foundryProject.outputs.accountId
output AZURE_AI_ACCOUNT_NAME string = foundryProject.outputs.accountName
output AZURE_AI_PROJECT_ID string = foundryProject.outputs.projectId
output AZURE_AI_PROJECT_NAME string = foundryProject.outputs.projectName
output AZURE_AI_PROJECT_PRINCIPAL_ID string = foundryProject.outputs.projectPrincipalId
output AZURE_AI_MODEL_DEPLOYMENT_NAME string = foundryProject.outputs.modelDeploymentName
output AZURE_VNET_ID string = network.outputs.vnetId
output AZURE_AGENT_SUBNET_ID string = network.outputs.agentSubnetId
output AZURE_PRIVATE_ENDPOINT_SUBNET_ID string = network.outputs.privateEndpointSubnetId
output AZURE_JUMPBOX_SUBNET_ID string = network.outputs.jumpboxSubnetId
output AZURE_AI_PRIVATE_ENDPOINT_ID string = privateEndpoint.outputs.privateEndpointId
output AZURE_AI_CAPABILITY_HOST_ID string = basicAgent.outputs.capabilityHostId
output APPLICATIONINSIGHTS_RESOURCE_ID string = tracing.outputs.appInsightsId
output AZURE_MONITOR_PRIVATE_ENDPOINT_ID string = tracing.outputs.privateEndpointId
output AZURE_JUMPBOX_VM_ID string = jumpbox.?outputs.vmId ?? ''
output AZURE_BASTION_ID string = jumpbox.?outputs.bastionId ?? ''
