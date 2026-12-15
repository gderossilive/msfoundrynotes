# Prompt Agent Creation

Both implemented lanes in layer `01` (`01a-basic-setup` and `01c-basic-setup`) create a real, named
prompt agent in Microsoft Foundry (new). The layer 00 lanes (`00a-foundry-core`, `00c-foundry-core`)
create no agent and include local model clients. The capability host named `agents` is still an
infrastructure resource, not the application agent.

## Deployment

After `azd provision` completes the Bicep deployment, the lane's `postprovision` hook runs
[create-agent.sh](../scripts/create-agent.sh). Its `create_agent` function calls the Foundry
project's REST API `v1`, using `POST /agents/<name>/versions`. This is the equivalent of
`AIProjectClient.agents.create_version` in the current SDK, not the classic
`AgentsClient.create_agent` / assistants API.

The family owns the name and instructions in `app/agent.json`; both lanes share this manifest.
The model comes from the selected lane's `AZURE_AI_MODEL_DEPLOYMENT_NAME`, not from a hardcoded
model or another deployment. The agent name is `foundrylab-01-agent`, set in the manifest.
Different lanes have independent Foundry projects and therefore independent agents.

On a sequential rerun, the script discovers the existing agent, compares its latest version's
kind, model, instructions and tools, and reuses an unchanged prompt agent. A changed manifest or
model creates a new version under the same name. Do not run concurrent deployments against the
same project. Changing the manifest's name creates a separate agent; it does not delete the old one.
The manifest is authoritative for model, instructions and the absence of tools: a rerun can replace
portal edits to these fields with a new version.

The lane-local azd environment receives these non-secret values after a successful API call:

- `AZURE_AI_PROJECT_ENDPOINT`
- `AZURE_AI_AGENT_NAME`
- `AZURE_AI_AGENT_VERSION`

Agent creation does not invoke the model or create a conversation. The agent has no attached tools,
file search or knowledge sources, and no hosted-agent container or custom tool implementation is
introduced.

## Prerequisites

- Bash, Azure CLI, Azure Developer CLI (`azd`) and `jq` on the machine running the hook.
- Azure CLI authenticated to the deployment tenant with access to the selected subscription.
  An `azd` login alone does not authenticate `az rest`.
- The Azure CLI caller needs **Foundry User (formerly Azure AI User)**, or an equivalent role with
  agent data-plane permissions, on the Foundry project or an inherited scope. The built-in role ID
  is `53ca6127-db72-4b80-b1b0-d745d6d5456d`. Resource Contributor alone is not sufficient. Arrange
  the assignment through an authorized administrator; the hook does not grant itself permissions.
- Connectivity to `https://<account>.services.ai.azure.com/api/projects/<project>` and a model
  deployment supported by prompt agents in the selected region.

The caller identity is separate from the project's system-assigned identity. Likewise, the jumpbox
identity does not automatically inherit the project's permissions.

## Existing Deployments And Recovery

You do not need to provision infrastructure again to add the agent. From the selected lane:

```bash
azd env select <environment-name>
bash ../../../../scripts/create-agent.sh .
azd env get-value AZURE_AI_AGENT_NAME
azd env get-value AZURE_AI_AGENT_VERSION
```

When `AZURE_ENV_NAME` is exported, the script explicitly targets that environment within the lane.
Otherwise it uses the lane's selected environment. Ensure an exported name agrees with your
selection, or unset it first. The ignored root `.env` is not read by this script.

An authentication, RBAC or connectivity failure fails the hook. Bicep resources might already
exist; resolve the error and rerun the script. A freshly granted role can take time to propagate.
The script does not interpret a failed lookup as a missing agent or proceed with creation after it.

## Private Lane

For the private lane `01c-basic-setup` (network letter `c`, BYO VNet), run the hook from a machine
with private DNS resolution and connectivity to the Foundry private endpoint, such as a
VNet-connected runner or a suitably configured jumpbox. The hook never enables public access or
changes firewall settings.

To provision infrastructure from outside the VNet and explicitly defer agent creation:

```bash
azd env set AZURE_SKIP_AGENT_CREATION true
azd provision
```

This is an incomplete application deployment: no agent is created by the skipped hook. From a
connected machine with the repository, the same lane-local azd environment/outputs, the required
tools and an authorized Azure CLI identity, complete the deployment:

```bash
azd env set AZURE_SKIP_AGENT_CREATION false
bash ../../../../scripts/create-agent.sh .
```

Do not copy credentials or tokens between machines. Authenticate the connected machine normally.
If `AZURE_SKIP_AGENT_CREATION` was exported in the shell, unset it or set it to `false` as well.

## Verification And Cleanup

Run `bash scripts/test-create-agent.sh` from the repository root for offline regression tests;
the `scripts/test-all-scenarios.sh --static` runner includes them. These tests mock Azure
calls and do not prove deployment, model compatibility or inference.

After real creation, open the project in the **new Foundry** portal and locate the saved agent name
and version in **Agents**. Send a short message in the playground to verify inference; this can
incur model usage charges. Infrastructure-only live checks do not replace this verification.

`azd down --force --purge` removes the containing project/resources and its agent data. Do not delete
agents merely to rerun the hook. If you rename an agent, separately review whether the old agent
should be deleted.

## References

- [Create an agent in Foundry (new)](https://learn.microsoft.com/azure/foundry/agents/concepts/runtime-components#create-an-agent)
- [Foundry project REST API](https://learn.microsoft.com/rest/api/microsoft-foundry/aiproject#agents)
