# Microsoft Foundry Notes

Independently deployable learning scenarios for **Microsoft Foundry (new)**.
Editorial content is published only on LinkedIn and is not stored in this
repository.

## Included scenarios

Scenarios are grouped in **layers**: [`00-models`](scenarios/00-models/README.md) (Models) and
[`01-agents`](scenarios/01-agents/README.md) (Agents). A **lane** is the infrastructure you deploy:
a Bicep template, a bootstrap step and tests that provision one Foundry configuration. A lane is named
`<layer><letter>-<family>`, and the letter selects the network only: `a` public, `b` managed VNet, `c`
customer-managed VNet. This repository contains four lanes, and each can be deployed on its own. Deploy
exactly one to follow the repository; the lane's README is the entry point.

| Layer | Lane | Configuration | Primary purpose |
| --- | --- | --- | --- |
| 00 Models | [00a-foundry-core](scenarios/00-models/00a-foundry-core/README.md) | Public Foundry endpoint with Entra ID authentication; optional Basic v2 gateway, monitoring and Managed Compute | Chat Completions, benchmark, fine-tuning, model monitoring, Managed Compute and public gateway boundaries |
| 00 Models | [00c-foundry-core](scenarios/00-models/00c-foundry-core/README.md) | Private Foundry endpoint in a customer-managed VNet, reached through API Management Developer | Private networking, gateway validation, per-caller token governance and usage attribution |
| 01 Agents | [01a-basic-setup](scenarios/01-agents/basic-setup/01a-basic-setup/README.md) | Public Foundry endpoint, capability hosts and a prompt agent created after provisioning; agent data managed by the platform | Prompt agent with a client-side function tool, and a comparison with the Microsoft Copilot harness (preview) |
| 01 Agents | [01c-basic-setup](scenarios/01-agents/basic-setup/01c-basic-setup/README.md) | Private Foundry endpoint, network-injected agent runtime and private tracing in a customer-managed VNet; optional jumpbox | Private agent runtime and tracing |

Each lane provisions its own resources and can be deployed independently. The layer 00 lanes create no agent; the
layer 01 lanes create one prompt agent with instructions and no tools. No retrieval system, business-data source or
VPN is included, and Azure Bastion appears only as the optional jumpbox of `01c-basic-setup`.
The lanes are listed above once; the episodes below build on them.

### Identifiers and earlier layout

Earlier versions of this repository named the layer directory `scenarios/00-foundry-core` and identified its lanes as
`00a` and `00c`. Published episodes keep the identifiers they were released with.

| Earlier | Current |
| --- | --- |
| `scenarios/00-foundry-core/` | `scenarios/00-models/` |
| `00a`, directory `00a-foundry-core-public` | `00a-foundry-core` |
| `00c`, directory `00c-foundry-core-byo-vnet` | `00c-foundry-core` |

Every release tag below keeps the layout it was created with, so its pinned links still resolve. The current scripts
reject a local azd environment created for the earlier lane IDs: bootstrap a new one with
`scripts/bootstrap-scenario-env.sh`.

## Published episodes

An **episode** is a LinkedIn article that explains one step of the series. It
does not add a new deployment: every episode runs on top of a lane above, either
by deploying that lane or by running a local client or test against it. Several
episodes can share the same lane (00a has seven technical companions, 00c has four), and an episode
may need only the code that runs against a lane you already deployed.

Each article is published only on LinkedIn. This repository holds the
reproducible technical material for it; the **Lane** column links to the scenario to deploy first (episode titles keep
the short identifier they were published with: `00a` and `00c`), and the other columns link to the
guide and the exact version the article was written against. All eleven layer 00 technical episodes listed
below are published on LinkedIn, along with the introduction and the unnumbered
Special. These two editorial articles have no lane and no technical companion:
their rows only index the articles. The two layer 01 rows at the end are drafts: they have no LinkedIn article and no
pinned version yet. Their [companion code](scenarios/01-agents/basic-setup/app/prompt-agents.md) is available on `main` and
will be pinned to a release when each article is published.

| Episode | Lane | LinkedIn article | Technical material on `main` | Pinned version |
| --- | --- | --- | --- | --- |
| Introduction — From AI Ambition to Architecture Decisions | None (editorial introduction) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-from-ai-ambition-architecture-de-rossi-kcffe/) | None: no code, lab or release | None |
| 00a Foundry Core — Three Resources, One Model, No Agent Yet | [00a-foundry-core](scenarios/00-models/00a-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-three-resources-one-model-agent-de-rossi-srsde/) | [Lane README](scenarios/00-models/00a-foundry-core/README.md) and [Bicep guide](scenarios/00-models/00a-foundry-core/infra/main.md) | [`episode-00a-foundry-core-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00a-foundry-core-v1.0.0) |
| 00a Chat Completions — One Prompt, One Role, One Response | [00a-foundry-core](scenarios/00-models/00a-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-00a-chat-completions-one-prompt-de-rossi-kifbe/) | [Chat Completions client](scenarios/00-models/app/README.md#run) and [script walkthrough](scenarios/00-models/app/chat_completions-explained.md) | [`episode-00a-chat-completions-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00a-chat-completions-v1.0.0) |
| 00c Foundry Core — Private by Design, Reachable by Gateway | [00c-foundry-core](scenarios/00-models/00c-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/private-design-reachable-gateway-gianluca-de-rossi-owy8e/) | [Lane README](scenarios/00-models/00c-foundry-core/README.md) and [private Foundry module guide](modules/core/private-foundry-scenario/main.md) | [`episode-00c-foundry-core-byo-vnet-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00c-foundry-core-byo-vnet-v1.0.0) |
| 00c Chat Completions — One Blocked Call, One Policy, One Response | [00c-foundry-core](scenarios/00-models/00c-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-00c-chat-completions-one-blocked-de-rossi-gwlve/) | [Direct test, APIM policy and gateway test](scenarios/00-models/00c-foundry-core/README.md#verify) with the [shared client](scenarios/00-models/app/README.md#run) | [`episode-00c-chat-completions-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00c-chat-completions-v1.0.0) |
| 00a Model Benchmark — Valid JSON, Wrong Priority | [00a-foundry-core](scenarios/00-models/00a-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-00a-model-benchmark-valid-json-de-rossi-qpuwf/) | [Ten-document benchmark](scenarios/00-models/app/README.md#document-classification-benchmark-00a) with Foundry Evaluation graders and a [script walkthrough](scenarios/00-models/app/benchmark_documents-explained.md) | [`episode-00a-model-benchmark-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00a-model-benchmark-v1.0.0) |
| 00a Model Fine-Tuning — 60% to 100%, Still Not Production | [00a-foundry-core](scenarios/00-models/00a-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-00a-model-fine-tuning-60-100-still-de-rossi-wkhwf/) | [Fine-tuning guide](scenarios/00-models/app/README.md#document-classification-fine-tuning-00a) and [script walkthrough](scenarios/00-models/app/fine_tune_documents-explained.md) | [`episode-00a-model-fine-tuning-v1.0.1`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00a-model-fine-tuning-v1.0.1) |
| 00a Model Monitoring — Metrics, Traces and Evaluations, Without an Agent | [00a-foundry-core](scenarios/00-models/00a-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-00a-model-monitoring-metrics-traces-de-rossi-aqwnf/) | [Monitoring commands](scenarios/00-models/app/README.md#model-monitoring-00a) and [Italian walkthrough](scenarios/00-models/app/monitor_model-explained.md) | [`episode-00a-model-monitoring-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00a-model-monitoring-v1.0.0) |
| 00a Public Gateway — An Extra Door, Not the Only One | [00a-foundry-core](scenarios/00-models/00a-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-00a-public-gateway-extra-door-de-rossi-apaff/) | [Optional Basic v2 gateway](scenarios/00-models/00a-foundry-core/README.md#optional-public-gateway-api-management-basic-v2) and [Italian walkthrough](scenarios/00-models/app/public_gateway-explained.md) | [`episode-00a-public-gateway-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00a-public-gateway-v1.0.0) |
| 00c Token Governance — The 429 Is Not the Bug | [00c-foundry-core](scenarios/00-models/00c-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-00c-token-governance-429-bug-de-rossi-vo9cf/) | [Per-caller budget](scenarios/00-models/00c-foundry-core/README.md#per-caller-token-limit-opt-in) and [Italian script walkthrough](scenarios/00-models/app/token_limit_demo-explained.md) | [`episode-00c-token-governance-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00c-token-governance-v1.0.0) |
| 00c Usage Attribution — A Budget Says How Much, a Ledger Says Who | [00c-foundry-core](scenarios/00-models/00c-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-00c-usage-attribution-budget-de-rossi-n3gnf/) | [Per-caller usage metrics](scenarios/00-models/00c-foundry-core/README.md#per-caller-usage-metrics-opt-in), [report commands](scenarios/00-models/app/README.md#per-caller-usage-attribution-00c) and [Italian script walkthrough](scenarios/00-models/app/usage_report-explained.md) | [`episode-00c-usage-attribution-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00c-usage-attribution-v1.0.0) |
| 00a Managed Compute — Open Weights, Dedicated GPUs, No Cluster | [00a-foundry-core](scenarios/00-models/00a-foundry-core/README.md) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-00a-managed-compute-open-weights-de-rossi-ckf8f/) | [Optional Managed Compute profile](scenarios/00-models/00a-foundry-core/README.md#optional-managed-compute-open-weight-model-on-dedicated-gpus), [application commands](scenarios/00-models/app/README.md#managed-compute-model-00a) and [Italian script walkthrough](scenarios/00-models/app/managed_compute_model-explained.md) | [`episode-00a-managed-compute-v1.0.0`](https://github.com/gderossilive/msfoundrynotes/releases/tag/episode-00a-managed-compute-v1.0.0) |
| Special — Eleven Episodes, One Hill-Climbing Machine | None (editorial special) | [Read on LinkedIn](https://www.linkedin.com/pulse/microsoft-foundry-notes-special-eleven-episodes-one-machine-de-rossi-dr8jf/) | None: no code, lab or release | None |
| 01a Prompt Agents — The Version That Promised, The Tool That Delivered | [01a-basic-setup](scenarios/01-agents/basic-setup/01a-basic-setup/README.md) | Not yet published | [Order-status prompt agent](scenarios/01-agents/basic-setup/app/prompt-agents.md#order-status-agent-order_status_agentpy) with a client-side function tool | None yet |
| 01a Copilot Harness — It Didn't Get Smarter, It Got Reach | [01a-basic-setup](scenarios/01-agents/basic-setup/01a-basic-setup/README.md) | Not yet published | [Copilot harness comparison](scenarios/01-agents/basic-setup/app/prompt-agents.md#copilot-harness-comparison-harness_comparisonpy) (preview) against the default runtime | None yet |

`main` always contains the current source. A pinned version is the exact source
the article was written against; use it to reproduce the article's results.
Versions pinned before the fine-tuning release predate the broader project role
described below. Do not add an `articles/` directory or editorial assets here; the root
`.gitignore` protects that boundary.

**Lane 00a permissions and costs.** Current 00a provisioning grants the human
deployer **Foundry Owner at project scope**, needed to deploy fine-tuned
checkpoints, and **Cognitive Services OpenAI User at account scope** for
inference. This is broader than the earlier benchmark-only Foundry User role;
review it before provisioning. Fine-tuning, checkpoint deployments, and
evaluations are separate explicit commands and can incur charges. Nothing is
trained by provisioning or by the local tests.

## Episode plan

### Layer 00 (Models)

This diagram shows the eleven layer 00 technical episodes by lane, in editorial
order. All are published on LinkedIn as of 2026-12-12. The introduction and the
unnumbered Special are editorial articles and are not counted in the diagram.
Lane 00b has no episode in this repository yet.

![Level 00 episode plan as of 2026-12-12. All eleven technical episodes are published on LinkedIn: seven on lane 00a, including Managed Compute, and four on lane 00c. Lane 00b has no episode yet. The introduction and unnumbered Special are published editorial articles outside the diagram.](docs/images/level-00-episodes-map.png)

The diagram is also available as an editable
[SVG](docs/images/level-00-episodes-map.svg).

### Layer 01 (Agents)

This diagram maps layer 01 by setup (rows) and network (columns) as of 2026-12-15. This repository contains the
Basic Setup family: lane `01a-basic-setup`, verified live on 2026-12-15, lane `01c-basic-setup`, and the two
prompt-agent clients (Prompt Agents and Copilot Harness) that run on the public lane. No layer 01 episode is published
yet. The Standard Setup rows and the proposed episodes belong to the maintained plan and are not part of this
repository.

![Layer 01 episode plan as of 2026-12-15. Basic Setup has lanes 01a-basic-setup, verified live on 2026-12-15, and 01c-basic-setup, and no managed-vnet lane. Its app folder holds the Prompt Agents and Copilot Harness clients, which run on the public lane. The Standard Setup and Standard Setup with UAMI rows and the proposed episodes (voice agents, hosted agents, Responses API, publishing, A2A and three provisional proposals) are planned or proposed, not part of this repository. No layer 01 episode is published yet.](docs/images/level-01-episodes-map.png)

The diagram is also available as an editable
[SVG](docs/images/level-01-episodes-map.svg).

## Prerequisites

- Bash on Linux, macOS or WSL, standard shell utilities, `jq`, and Git.
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli),
  [Azure Developer CLI](https://learn.microsoft.com/azure/developer/azure-developer-cli/install-azd),
  and Bicep through Azure CLI.
- An Azure subscription with the required resource-creation and role-assignment
  permissions, registered providers, regional model availability, and quota.
- For lane 00c-foundry-core, API Management Developer capacity; for the optional 00a gateway,
  Basic v2 capacity. Both require the Entra object IDs of intended callers.
- For layer 01, an Azure CLI identity with **Foundry User** on the project (agent data-plane access), and for
  `01c-basic-setup` a host with private DNS and network access to the Foundry endpoint. See
  [prompt agent creation](docs/agent-creation.md).

Review Azure pricing and organizational policy before provisioning. The
templates are learning assets, not production-ready or compliance-certified
systems. Use synthetic data for the included tests.

## Configure and deploy

Clone the complete repository because all lanes depend on shared modules and
scripts:

```bash
git clone https://github.com/gderossilive/msfoundrynotes.git
cd msfoundrynotes
chmod +x scripts/*.sh scenarios/*/*/test/test-scenario.sh scenarios/*/*/*/test/test-scenario.sh
cp .env.example .env
```

Set the tenant, subscription, region, and environment name in the ignored
`.env`. Lane 00c-foundry-core also requires the API Management publisher contact and a JSON
array of allowed Entra object IDs. Do not add keys, tokens, passwords,
certificates, or connection strings.

Sign in to Azure CLI and Azure Developer CLI, then deploy exactly one lane:

```bash
lane=00-models/00a-foundry-core
# Or: lane=00-models/00c-foundry-core
# Or: lane=01-agents/basic-setup/01a-basic-setup
# Or: lane=01-agents/basic-setup/01c-basic-setup
bash scripts/bootstrap-scenario-env.sh "$lane"
cd "scenarios/$lane"
azd provision --environment "$AZURE_ENV_NAME"
```

Lane 00a-foundry-core bootstrap pins its own model, `gpt-4.1-mini` (`2025-04-14`), regardless of
the model values in `.env`; SKU and capacity still come from `.env`. The other lanes use
the `.env` model values. After provisioning lane 00c-foundry-core, its API Management policy is
applied as a separate step: follow the [lane README](scenarios/00-models/00c-foundry-core/README.md#verify).
The layer 01 lanes create their prompt agent in a post-provision hook; see
[prompt agent creation](docs/agent-creation.md) for the permissions, the private-network case and recovery.

Bootstrap binds the azd environment to one lane and creates or selects its
resource group. It applies the lab tag `SecurityControl=Ignore`; this is not an
Azure Policy exemption and must be reviewed with the policy owner.

## Test

Run all local static checks without provisioning:

```bash
bash scripts/test-all-scenarios.sh --static
```

The checks compile every lane, validate the separate 00c-foundry-core API Management policy,
exercise mocked bootstrap and agent-creation behavior, and run the scenario contracts. The Python
unit tests mock Azure access:

```bash
cd scenarios/00-models/app
python -m unittest -v \
  test_chat_completions.py \
  test_benchmark_documents.py \
  test_prepare_finetuning_data.py \
  test_fine_tune_documents.py \
  test_monitor_model.py \
  test_token_limit_demo.py \
  test_usage_report.py

cd ../../01-agents/basic-setup/app
python -m unittest -v \
  test_order_status_agent.py \
  test_harness_comparison.py \
  test_foundry_project.py
```

See [Testing and inference](docs/testing.md) for live checks and the
[application guide](scenarios/00-models/app/README.md) for Chat
Completions, benchmark, fine-tuning, monitoring and gateway demonstrations. The
[prompt-agent guide](scenarios/01-agents/basic-setup/app/prompt-agents.md) covers the layer 01 clients.
Tracing contract coverage requires the optional
`requirements-monitoring.txt`; without it, those tests explicitly report skips.

## Cleanup

From the selected lane directory, verify the environment and resource group,
then remove the deployment:

```bash
azd env get-value AZURE_RESOURCE_GROUP --environment "$AZURE_ENV_NAME"
azd down --environment "$AZURE_ENV_NAME" --force --purge
```

Confirm the resource group is gone. Lane 00c-foundry-core includes an always-on API
Management Developer instance that remains billable until deleted. An enabled
00a Basic v2 gateway is also always billed, and so is the optional `01c-basic-setup`
jumpbox with Azure Bastion. Turning an optional profile off does
not delete resources from earlier incremental deployments.

## Layout

```text
scenarios/00-models/            Layer 00 lanes and shared Python application
  00a-foundry-core/             Public lane, with a Bicep learning guide in infra/main.md
  00c-foundry-core/             Private lane with API Management gateway
  app/                          Chat Completions, benchmark, and fine-tuning clients,
                                with script walkthroughs (*-explained.md)
  data/                         Synthetic 100-document source
scenarios/01-agents/            Layer 01 (Agents)
  basic-setup/                  Basic Setup family
    01a-basic-setup/            Public lane
    01c-basic-setup/            Private lane with optional jumpbox
    app/                        Agent manifest and the prompt-agent clients
modules/                        Shared Foundry, network, agent, and gateway modules
scripts/                        Bootstrap, policy, metadata, agent creation, and test helpers
docs/testing.md                 Static, live, and inference guidance
docs/agent-creation.md          Prompt agent creation, permissions, and recovery
docs/images/                    Level 00 and layer 01 episode plan diagrams (SVG and PNG)
```

Technical names containing `FoundryLab` are retained to preserve the deployment
and test contracts. Local environment state, private memory, credentials,
editorial content, and the source repository history are excluded.

## License

Licensed under the [MIT License](LICENSE).
