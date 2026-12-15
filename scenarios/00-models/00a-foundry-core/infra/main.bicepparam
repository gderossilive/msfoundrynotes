using './main.bicep'

param location = readEnvironmentVariable('AZURE_LOCATION', 'italynorth')
param environmentName = readEnvironmentVariable('AZURE_ENV_NAME', 'dev')
param modelName = readEnvironmentVariable('AZURE_DEFAULT_MODEL', 'gpt-4.1-mini')
param modelVersion = readEnvironmentVariable('AZURE_DEFAULT_MODEL_VERSION', '2025-04-14')
param modelSkuName = readEnvironmentVariable('AZURE_DEFAULT_MODEL_SKU', 'GlobalStandard')
param modelCapacity = int(readEnvironmentVariable('AZURE_DEFAULT_MODEL_CAPACITY', '30'))
param enableMonitoring = bool(readEnvironmentVariable('AZURE_ENABLE_MONITORING', 'false'))
param enableManagedCompute = bool(readEnvironmentVariable('AZURE_ENABLE_MANAGED_COMPUTE', 'false'))
// azd stores the outputs of a disabled profile as empty strings under these same names, so empty means the default.
param managedComputeDeploymentName = empty(readEnvironmentVariable('AZURE_MANAGED_COMPUTE_DEPLOYMENT_NAME', '')) ? 'qwen3-32b' : readEnvironmentVariable('AZURE_MANAGED_COMPUTE_DEPLOYMENT_NAME', '')
param managedComputeModelId = empty(readEnvironmentVariable('AZURE_MANAGED_COMPUTE_MODEL_ID', '')) ? 'azureml://registries/azure-huggingface/models/qwen--qwen3-32b/versions/4' : readEnvironmentVariable('AZURE_MANAGED_COMPUTE_MODEL_ID', '')
param managedComputeDeploymentTemplateId = empty(readEnvironmentVariable('AZURE_MANAGED_COMPUTE_DEPLOYMENT_TEMPLATE_ID', '')) ? 'azureml://registries/azure-huggingface/deploymenttemplates/qwen--qwen3-32b--40k-nvidia-a100/labels/latest' : readEnvironmentVariable('AZURE_MANAGED_COMPUTE_DEPLOYMENT_TEMPLATE_ID', '')
param managedComputeAcceleratorType = empty(readEnvironmentVariable('AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE', '')) ? 'A100_80GB' : readEnvironmentVariable('AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE', '')
param managedComputeInstanceCount = int(readEnvironmentVariable('AZURE_MANAGED_COMPUTE_INSTANCE_COUNT', '1')) < 1 ? 1 : int(readEnvironmentVariable('AZURE_MANAGED_COMPUTE_INSTANCE_COUNT', '1'))
param enableGateway = bool(readEnvironmentVariable('AZURE_ENABLE_GATEWAY', 'false'))
param gatewaySkuName = readEnvironmentVariable('AZURE_GATEWAY_APIM_SKU', 'BasicV2')
param gatewayPublisherEmail = readEnvironmentVariable('AZURE_APIM_PUBLISHER_EMAIL', 'platform-team@example.com')
param gatewayPublisherName = readEnvironmentVariable('AZURE_APIM_PUBLISHER_NAME', 'FoundryLab platform team')
// The bootstrap script replaces this non-assignable sentinel with the signed-in user's Object ID.
param deployerPrincipalId = readEnvironmentVariable('AZURE_DEPLOYER_PRINCIPAL_ID', '00000000-0000-0000-0000-000000000000')
