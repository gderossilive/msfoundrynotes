# Application

The `basic-setup` family owns the prompt agent manifest in [agent.json](agent.json), shared by lanes `01a-basic-setup`
and `01c-basic-setup`.
After provisioning, both lanes create `foundrylab-01-agent` with their own deployed model.
The agent has instructions but no tools or external knowledge sources; no hosted runtime is deployed.

The same directory holds two local Python prompt-agent companions, documented in
[prompt-agents.md](prompt-agents.md): an order-status agent with a client-side function tool, and a comparison of the
default runtime with the Microsoft Copilot harness. They are not lanes and create their own agents.

See [agent creation](../../../../docs/agent-creation.md) for authentication, private-network execution,
version reuse, outputs and recovery commands.