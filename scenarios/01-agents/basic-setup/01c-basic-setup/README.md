# Lane 01c-basic-setup: Basic Setup BYO VNet

This lane deploys a private platform-managed Basic Setup foundation. It creates a customer VNet (`10.30.0.0/16` by default), delegated agent subnet, private endpoint subnet, Foundry private DNS zones, Azure Monitor private tracing, and a network-injected Foundry account.

An optional private test jumpbox provides an in-network client for validating Foundry endpoints without enabling public access. It creates a dedicated VM subnet, `AzureBastionSubnet`, Azure Bastion Standard, a Linux VM without a public IP, and a managed identity with the `Cognitive Services OpenAI User` role on the Foundry account.

## Prerequisites

- Azure subscription permissions for AI Services, Network, Private DNS, Azure Monitor, Compute, Bastion, and role assignments.
- The `Microsoft.App`, `Microsoft.CognitiveServices`, `Microsoft.Network`, `Microsoft.Insights`, `Microsoft.OperationalInsights`, and `Microsoft.Compute` resource providers registered in the subscription.
- Model quota for the selected model, SKU, capacity, and region.
- Private network access path, such as a workload inside the VNet, VPN, or ExpressRoute, for post-deployment validation.

## Deploy

`azd provision` also creates the family's [prompt agent](../app/agent.json) through a
post-provision hook. The caller needs agent data-plane permissions and private DNS/VNet
connectivity. Read [agent creation and explicit deferral](../../../../docs/agent-creation.md)
before provisioning from outside the VNet.

From the repository root:

```bash
scripts/bootstrap-scenario-env.sh 01-agents/basic-setup/01c-basic-setup
cd scenarios/01-agents/basic-setup/01c-basic-setup
azd provision
```

## Private Endpoint Test Jumpbox

The jumpbox is disabled by default to avoid the recurring Azure Bastion and VM cost. To enable it, set the following values in `.env` before running the bootstrap script:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/foundrylab-jumpbox -C foundrylab-jumpbox
AZURE_ENABLE_JUMPBOX=true
AZURE_JUMPBOX_SSH_PUBLIC_KEY="$(cat ~/.ssh/foundrylab-jumpbox.pub)"
```

The private key remains only in the environment where the command is run. The deployment sends its public counterpart to `azureuser` on the VM. The VM has no public IP and accepts SSH only through Azure Bastion.

The Bastion Standard instance enables tunneling. To connect from the dev container without copying the private key to the browser host, use the emitted values in one terminal:

```bash
az network bastion tunnel \
	--resource-group "$AZURE_RESOURCE_GROUP" \
	--name "${AZURE_BASTION_ID##*/}" \
	--target-resource-id "$AZURE_JUMPBOX_VM_ID" \
	--resource-port 22 \
	--port 50022
```

In a second terminal, connect as `azureuser` with the matching private key:

```bash
ssh -i ~/.ssh/foundrylab-jumpbox -p 50022 azureuser@127.0.0.1
```

If the private key is lost, generate a new pair and append the new public key without removing the existing keys:

```bash
ssh-keygen -t ed25519 -N '' -f ~/.ssh/foundrylab-jumpbox-recovery -C foundrylab-jumpbox-recovery
az vm user update \
	--resource-group "$AZURE_RESOURCE_GROUP" \
	--name "${AZURE_JUMPBOX_VM_ID##*/}" \
	--username azureuser \
	--ssh-key-value ~/.ssh/foundrylab-jumpbox-recovery.pub
```

From the SSH session, verify that Foundry names resolve to private addresses, obtain a managed-identity token from IMDS, and invoke the model:

```bash
getent hosts <foundry-account>.openai.azure.com
getent hosts <foundry-account>.services.ai.azure.com

TOKEN=$(curl -sS -H Metadata:true \
	'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2019-08-01&resource=https%3A%2F%2Fcognitiveservices.azure.com%2F' \
	| grep -o '"access_token":"[^"]*' | cut -d'"' -f4)

test -n "$TOKEN" && echo 'Managed identity token acquired'

curl --fail-with-body -sS https://<foundry-account>.openai.azure.com/openai/deployments/gpt-5-mini/chat/completions?api-version=2025-04-01-preview \
	-H "Authorization: Bearer $TOKEN" \
	-H 'Content-Type: application/json' \
	-d '{"messages":[{"role":"user","content":"Reply with exactly OK."}],"max_completion_tokens":16}'
```

Use the emitted `AZURE_AI_ACCOUNT_NAME` value in place of `<foundry-account>`. A successful validation resolves the Foundry names to private VNet addresses, acquires the managed-identity token, and returns a `chat.completion` response. The jumpbox is intended for DNS, connectivity, and authenticated data-plane validation only; it is not an application hosting environment.

Use `azd down --force --purge` to remove the scenario resource group when it is no longer needed. If Azure Monitor returns `CannotDeleteWorkspaceWhenLinkedToPrivateLinkScopes`, delete the `appinsights` and `workspace` scoped resources from the scenario's Azure Monitor Private Link Scope, then delete that scope and rerun `azd down --force --purge`.