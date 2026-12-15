# Scenario: Basic Setup

This scenario adds the Foundry Agents capability and a real prompt agent after provisioning.
Both implemented lanes use the family-owned [agent manifest](app/agent.json).
See [agent creation](../../../docs/agent-creation.md) for prerequisites and private-network execution.

| Lane | Status | Focus |
| --- | --- | --- |
| [01a-basic-setup Basic Setup public](01a-basic-setup/README.md) | Implemented; static and live checks passed | Public capability hosts |
| [01c-basic-setup Basic Setup BYO VNet](01c-basic-setup/README.md) | Implemented; static and historical live checks passed | Private runtime and tracing |

The [application directory](app/README.md) holds the agent manifest and two local prompt-agent clients. See the
[layer 01 overview](../README.md) for the lanes of the layer.