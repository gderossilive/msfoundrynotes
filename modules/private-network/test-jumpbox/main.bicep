targetScope = 'resourceGroup'

@description('Azure region for the jumpbox and Azure Bastion resources.')
param location string

@minLength(3)
@description('Prefix used to produce deterministic resource names.')
param namePrefix string

@description('Name of the virtual network that contains the jumpbox subnet.')
param vnetName string

@description('Resource ID of the private jumpbox subnet.')
param subnetId string

@secure()
@minLength(1)
@description('SSH public key for the jumpbox administrator.')
param sshPublicKey string

@description('Linux administrator user name for the jumpbox.')
param adminUsername string = 'azureuser'

@description('Resource ID of the Foundry account to grant the jumpbox identity access to.')
param foundryAccountId string

@description('Grant direct model inference to the jumpbox. Disable when testing gateway-only authorization.')
param grantDirectModelAccess bool = true

@description('CIDR range for the required Azure Bastion subnet.')
param bastionSubnetPrefix string = '10.10.3.0/26'

var resourceToken = uniqueString(subscription().id, resourceGroup().id, namePrefix)
var jumpboxName = take('vm${resourceToken}', 64)
var networkInterfaceName = take('nic${resourceToken}', 80)
var publicIpName = take('pip${resourceToken}', 80)
var bastionName = take('bas${resourceToken}', 80)
var foundryAccountName = last(split(foundryAccountId, '/'))

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: vnetName
}

resource foundryAccount 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' existing = {
  name: foundryAccountName
}

resource bastionSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  parent: vnet
  name: 'AzureBastionSubnet'
  properties: {
    addressPrefix: bastionSubnetPrefix
  }
}

resource bastionPublicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: publicIpName
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource bastion 'Microsoft.Network/bastionHosts@2024-10-01' = {
  name: bastionName
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    enableTunneling: true
    ipConfigurations: [
      {
        name: 'bastion-ip-configuration'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          publicIPAddress: {
            id: bastionPublicIp.id
          }
          subnet: {
            id: bastionSubnet.id
          }
        }
      }
    ]
  }
}

resource networkInterface 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: networkInterfaceName
  location: location
  properties: {
    ipConfigurations: [
      {
        name: 'private-ip-configuration'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: {
            id: subnetId
          }
        }
      }
    ]
  }
}

resource jumpbox 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: jumpboxName
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    hardwareProfile: {
      vmSize: 'Standard_B2s'
    }
    osProfile: {
      computerName: jumpboxName
      adminUsername: adminUsername
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsername}/.ssh/authorized_keys'
              keyData: sshPublicKey
            }
          ]
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: networkInterface.id
          properties: {
            primary: true
          }
        }
      ]
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        createOption: 'FromImage'
        managedDisk: {
          storageAccountType: 'Standard_LRS'
        }
      }
    }
  }
}

resource foundryOpenAiUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (grantDirectModelAccess) {
  name: guid(foundryAccount.id, jumpbox.id, 'Cognitive Services OpenAI User')
  scope: foundryAccount
  properties: {
    principalId: jumpbox.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')
  }
}

output vmId string = jumpbox.id
output vmName string = jumpbox.name
output principalId string = jumpbox.identity.principalId
output bastionId string = bastion.id
output bastionName string = bastion.name
