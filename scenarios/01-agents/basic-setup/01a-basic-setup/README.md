# Lane 01a-basic-setup: Basic Setup public

This lane deploys a public Microsoft Foundry Basic Setup foundation. The platform manages agent data resources; no BYO Search, Storage, or Cosmos DB resources are created.

The account retains public network access but disables local key-based authentication, so callers use
Microsoft Entra ID.

## Prerequisites

- Azure subscription permissions to create AI Services resources.
- Model quota for the selected model, SKU, capacity, and region.

## Deploy

`azd provision` also creates the family's [prompt agent](../app/agent.json) through a
post-provision hook. Read [agent creation prerequisites and recovery](../../../../docs/agent-creation.md)
first: the Azure CLI caller needs agent data-plane permissions on the project.

From the repository root:

```bash
scripts/bootstrap-scenario-env.sh 01-agents/basic-setup/01a-basic-setup
cd scenarios/01-agents/basic-setup/01a-basic-setup
azd provision
```

Use `azd down --force --purge` to remove the scenario resource group when it is no longer needed.

Read [lane 00a-foundry-core](../../../00-models/00a-foundry-core/README.md) for account, project, and model fundamentals.