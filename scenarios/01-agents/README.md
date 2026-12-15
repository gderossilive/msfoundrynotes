# Layer 01 (Agents)

Microsoft Foundry Agent Service, organized on the three axes of the
[Agent Service documentation](https://learn.microsoft.com/azure/foundry/agents/overview):

1. **Setup** (the family): it decides where the agent data lives (platform-managed or your own Storage, Cosmos DB and
   Azure AI Search). This repository contains **Basic Setup**, where the platform manages agent data.
2. **Network** (the letter of the lane): `a` public, `b` managed-vnet, `c` byo-vnet, as in layer 00.
3. **Agent type**: prompt agent, voice-based prompt agent, hosted agent or the Responses API. A prompt agent needs no
   extra infrastructure, so it is a companion in the `app/` of a family.

The family owns one agent manifest in `app/agent.json`, shared by its lanes and created by the post-provision hook
through [`scripts/create-agent.sh`](../../scripts/create-agent.sh). See [agent creation](../../docs/agent-creation.md)
for prerequisites, private-network execution and recovery.

## Lanes: setup × network

The lane name is `<layer><letter>-<family>`; the letter selects the network and never the family. Each lane is
independently deployable and requires no deployment of another lane.

| Family | `01a` public | `01b` managed-vnet | `01c` byo-vnet |
| --- | --- | --- | --- |
| [basic-setup](basic-setup/README.md): capability hosts and a prompt agent; platform-managed agent data | [`01a-basic-setup`](basic-setup/01a-basic-setup/README.md) | not planned: no Microsoft template | [`01c-basic-setup`](basic-setup/01c-basic-setup/README.md) |

The Microsoft documentation offers a Basic Setup only with public networking or with a BYO virtual network. Standard
Setup (your own Storage, Cosmos DB and Azure AI Search) is not part of this repository.

## Prompt-agent companions

| Agent type | Where it lives | Status |
| --- | --- | --- |
| Prompt agent, default runtime | Companion in [`basic-setup/app/`](basic-setup/app/prompt-agents.md) | Live verified on `01a-basic-setup`: 7/7 checks with `gpt-4.1-mini`; 6/7 with `gpt-5.4-mini` (2026-12-15) |
| Prompt agent with the Microsoft Copilot harness (preview) | Companion in [`basic-setup/app/`](basic-setup/app/prompt-agents.md) | Live verified on `01a-basic-setup` with `gpt-5.4-mini`: delays 2/2 turns; FX returned a correct CSV in 2/3 runs (2026-12-15) |

The companions are not lanes: they have no `azure.yaml` or `scenario.json`. They accept the azd environment of
`01a-basic-setup` or of `00a-foundry-core`, where they were originally measured, and create and delete their own agents.
See their [validation results and model-specific limits](basic-setup/app/prompt-agents.md).

No episode of this layer is published yet. The code is available on `main`; when an episode is published it is pinned
to a release tag and listed in the [repository README](../../README.md#published-episodes).
