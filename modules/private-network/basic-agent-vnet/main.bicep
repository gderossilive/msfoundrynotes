targetScope = 'resourceGroup'

@description('Azure region for the virtual network.')
param location string

@minLength(3)
@description('Prefix used to produce deterministic resource names.')
param namePrefix string

@description('Address space for the virtual network.')
param vnetAddressSpace string = '10.10.0.0/16'

@description('CIDR range for the Foundry agent subnet.')
param agentSubnetPrefix string = '10.10.0.0/24'

@description('Create an agent-delegated subnet. Model-only Private Link and managed agent networks do not need it.')
param enableAgentSubnet bool = true

@description('CIDR range for the private endpoint subnet.')
param privateEndpointSubnetPrefix string = '10.10.1.0/24'

@description('Whether to create a dedicated subnet for the private test jumpbox.')
param enableJumpbox bool = false

@description('CIDR range for the private test jumpbox subnet.')
param jumpboxSubnetPrefix string = '10.10.2.0/24'

@description('Whether to create a delegated subnet and network security group for API Management v2 virtual network integration.')
param enableApimSubnet bool = false

@description('CIDR range for the API Management integration subnet. Minimum /27.')
param apimSubnetPrefix string = '10.10.4.0/24'

@description('Whether to create a delegated subnet for Azure Functions Flex Consumption virtual network integration.')
param enableFunctionsSubnet bool = false

@description('CIDR range for the Azure Functions integration subnet. Minimum /27.')
param functionsSubnetPrefix string = '10.10.5.0/26'

@description('Whether to create a delegated subnet for an internal Container Apps environment.')
param enableContainerAppsSubnet bool = false

@description('CIDR range for the Container Apps infrastructure subnet. Minimum /27.')
param containerAppsSubnetPrefix string = '10.10.6.0/26'

var vnetName = '${namePrefix}-vnet'

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: vnetName
  location: location
  properties: {
    addressSpace: {
      addressPrefixes: [
        vnetAddressSpace
      ]
    }
  }
}

resource agentSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enableAgentSubnet) {
  parent: vnet
  name: 'agent'
  properties: {
    addressPrefix: agentSubnetPrefix
    delegations: [
      {
        name: 'Microsoft.App-environments'
        properties: {
          serviceName: 'Microsoft.App/environments'
        }
      }
    ]
  }
}

resource privateEndpointSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  parent: vnet
  name: 'private-endpoints'
  dependsOn: [
    agentSubnet
  ]
  properties: {
    addressPrefix: privateEndpointSubnetPrefix
    privateEndpointNetworkPolicies: 'Disabled'
  }
}

resource jumpboxSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enableJumpbox) {
  parent: vnet
  name: 'jumpbox'
  dependsOn: [
    privateEndpointSubnet
  ]
  properties: {
    addressPrefix: jumpboxSubnetPrefix
  }
}

// API Management v2 virtual network integration requires the subnet to have an NSG attached.
resource apimNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = if (enableApimSubnet) {
  name: '${namePrefix}-apim-nsg'
  location: location
  properties: {
    securityRules: [
      {
        name: 'allow-outbound-key-vault'
        properties: {
          priority: 100
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'AzureKeyVault'
          destinationPortRange: '443'
        }
      }
    ]
  }
}

resource apimSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enableApimSubnet) {
  parent: vnet
  name: 'apim'
  dependsOn: [
    privateEndpointSubnet
    jumpboxSubnet
  ]
  properties: {
    addressPrefix: apimSubnetPrefix
    networkSecurityGroup: {
      id: apimNsg.id
    }
    delegations: [
      {
        name: 'Microsoft.Web-serverFarms'
        properties: {
          serviceName: 'Microsoft.Web/serverFarms'
        }
      }
    ]
  }
}

resource functionsSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enableFunctionsSubnet) {
  parent: vnet
  name: 'functions'
  dependsOn: [
    privateEndpointSubnet
    jumpboxSubnet
    apimSubnet
  ]
  properties: {
    addressPrefix: functionsSubnetPrefix
    delegations: [
      {
        name: 'Microsoft.App-environments'
        properties: {
          serviceName: 'Microsoft.App/environments'
        }
      }
    ]
  }
}

resource containerAppsSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enableContainerAppsSubnet) {
  parent: vnet
  name: 'container-apps'
  dependsOn: [
    privateEndpointSubnet
    jumpboxSubnet
    apimSubnet
    functionsSubnet
  ]
  properties: {
    addressPrefix: containerAppsSubnetPrefix
    delegations: [
      {
        name: 'Microsoft.App-environments'
        properties: {
          serviceName: 'Microsoft.App/environments'
        }
      }
    ]
  }
}

output vnetId string = vnet.id
output vnetName string = vnet.name
output agentSubnetId string = enableAgentSubnet ? agentSubnet.id : ''
output privateEndpointSubnetId string = privateEndpointSubnet.id
output jumpboxSubnetId string = enableJumpbox ? jumpboxSubnet.id : ''
output apimSubnetId string = enableApimSubnet ? apimSubnet.id : ''
output functionsSubnetId string = enableFunctionsSubnet ? functionsSubnet.id : ''
output containerAppsSubnetId string = enableContainerAppsSubnet ? containerAppsSubnet.id : ''
