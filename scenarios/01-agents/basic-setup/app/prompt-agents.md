# Prompt agent companions

Two Python clients for Microsoft Foundry prompt agents, in the `app/` of the [basic-setup](../README.md) family. They
are companions, not lanes: they have no `azure.yaml`, no infrastructure and no `scenario.json`. Both read the deployment from a provisioned azd environment
of an accepted lane, in the same way as the [Chat Completions sample](../../../00-models/app/README.md), and reject
every other lane. Select the lane with `--lane`:

| `--lane` | Status |
| --- | --- |
| `00a-foundry-core` (default) | The lane the clients were originally measured on |
| `01a-basic-setup` | Both clients verified live on 2026-12-15 in Sweden Central; see the model-specific results and file-return limits below |

| Client | Shows | Runtime |
| --- | --- | --- |
| [`order_status_agent.py`](order_status_agent.py) | A prompt agent is a versioned definition; a client-side function tool and conversation state | Default prompt-agent runtime |
| [`harness_comparison.py`](harness_comparison.py) | The same tasks on the default runtime and on the Microsoft Copilot harness | Default and Copilot harness, compared |

### Files in `app/`

| File | Contents |
| --- | --- |
| [`agent.json`](agent.json) | The manifest of the agent that the lanes of this family create after provisioning (not used by the clients below) |
| [`order_status_agent.py`](order_status_agent.py) | The order-status client and its function tool (`get_order_status`) |
| [`harness_comparison.py`](harness_comparison.py) | The comparison client, the synthetic shipments with their reference answers, the exchange-rate source and function tool (`get_fx_rates`), and the grading |
| [`foundry_project.py`](foundry_project.py) | What both clients share: the deployment of an accepted lane read from azd and the agent-version helpers |
| `test_*.py` | One test module per file above; they mock azd and the Foundry SDK and do not call Azure. `python -m unittest -v` runs all of them |
| [`requirements.txt`](requirements.txt) | `azure-ai-projects` and `azure-identity` |

## Order status agent (`order_status_agent.py`)

A client that shows what a Microsoft Foundry prompt agent is: a versioned definition (model, instructions, tools)
that Foundry runs, with conversation state held by a separate conversation resource. One agent is created in two
versions. Version 1 has instructions only; version 2 adds a client-side function tool, `get_order_status`, backed by
a dictionary of two synthetic orders.

### Runtime: default, without the Copilot harness

Both versions run on the **default prompt-agent runtime**: Foundry coordinates the model and the tools declared in
the definition. The definitions are `kind: prompt` and set no `harness`, so the
[Microsoft Copilot harness](https://learn.microsoft.com/azure/foundry/agents/how-to/use-tools-skills-copilot-harness)
(preview) is **not used**. A unit test keeps it that way. The harness can only be chosen when an agent is
created, so adding it later means creating a new agent, not editing this one. The harness is configured
explicitly, and compared with the default runtime, by [`harness_comparison.py`](#copilot-harness-comparison-harness_comparisonpy).

Do not simply add a harness to these definitions: the harness rejects `strict: true` function schemas, which
[`order_status_agent.py`](order_status_agent.py) sets, and it requires a reasoning-capable model, which
`gpt-4.1-mini` is not.

### What a run does

1. Refuses to start if an agent with the chosen name already exists, then creates version 1 and asks
   *Where is order ORD-1001?*
2. Creates version 2 with the tool and lists the version history.
3. In one conversation asks the same question and a follow-up. In separate conversations it asks about
   a missing order (`ORD-9999`), about an order while the tool simulates an outage, and what was asked before.
4. Runs the tool in your process: the agent returns a `function_call`, the client executes
   [`order_status_agent.py`](order_status_agent.py) (`run_tool`) and submits a `function_call_output` in the same conversation.
5. Deletes the conversations and the agent versions it created, unless `--keep-agent` is set.

The tool has three outcomes: the order, `{"found": false}`, and an `order_service_unavailable` error result.

The run ends with seven structural checks, for example that version 1 made no tool call and that the missing
order and the outage each came from a tool result. They inspect tool use, not the wording of any answer.
The model decides whether to call the tool, so a check can fail on a model that behaves differently; the exit
code is then `1`.

### Prerequisites

1. Bootstrap and provision [`01a-basic-setup`](../01a-basic-setup/README.md) or
   [`00a-foundry-core`](../../../00-models/00a-foundry-core/README.md). The `00a-foundry-core` deployer
   receives the project-scoped Foundry Owner role, which is sufficient to create and invoke agents.
2. Sign in with Azure CLI as that deployer. The client uses `AzureCliCredential`, so the token always belongs to
   the identity the lane authorized.
3. Python 3.10 or later (tested on 3.12) and `azd` on the `PATH`.

The seven-check order-status result below uses `gpt-4.1-mini` (2025-04-14). Both clients use the selected lane's
`AZURE_AI_MODEL_DEPLOYMENT_NAME`; the harness comparison requires a reasoning-capable model instead.

A brand-new project can answer the first agent write with `404` for a while. The client retries only that
status, every 60 seconds for up to 30 attempts, and prints each retry to standard error.

### Run

From this directory:

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
python order_status_agent.py --environment <azd-environment> --lane 01a-basic-setup
```

Options: `--agent-name` (default `order-status-demo`), `--keep-agent`, and `--output <path>` to write the full
JSON run log, which includes the answers, tool calls and token counts. Use synthetic data only. Model calls
can incur charges.

### Test

The unit tests mock azd, identity and the Foundry SDK; they do not call Azure:

```bash
python -m unittest -v test_order_status_agent.py test_foundry_project.py
```

### Cleanup

The client removes what it creates. Remove the lane with `azd down --force --purge` from the selected lane directory
(`01a-basic-setup` or `00a-foundry-core`) when you finish.

### Validation and limits

- Offline: 15 unit tests (`test_order_status_agent.py`) and 13 (`test_foundry_project.py`) passed in a fresh virtual
  environment installed from `requirements.txt`.
- Live, 2026-12-14, lane `00a-foundry-core` in Sweden Central with `gpt-4.1-mini` (2025-04-14, GlobalStandard), in an
  independent environment that was removed and purged afterwards: three runs, each with all seven checks passing
  and no `404` retry. The code blocks of the matching article were also executed unchanged for the three tool
  outcomes.
- Version 1 asked for an email, name or phone number to check or locate the order in all three runs. That is
  model behavior on this model, not a guarantee. The wording of every answer varied between runs.
- Live, 2026-12-15, lane `01a-basic-setup` in Sweden Central, using the current clients and a fresh deployment of
  the lane: one run with `gpt-4.1-mini` (2025-04-14, GlobalStandard) passed all seven checks. A run with
  `gpt-5.4-mini` (2026-03-17, GlobalStandard) passed six: the follow-up called the order tool again and failed
  `follow_up_needs_no_new_tool_call`, despite answering with the correct delivery date. This is model-dependent
  tool use, not a lane or conversation-state failure. The temporary resource group was removed and purged afterwards.
- Not covered: other models or regions, tracing and portal views, the Microsoft Copilot harness (see the next
  section), private networking, other identities than the signed-in user, concurrency, and real data.

## Copilot harness comparison (`harness_comparison.py`)

Runs two tasks on the same synthetic shipments CSV (320 rows, 8 not yet delivered, seeded) with the
same model, instructions and prompts, and grades every answer against a reference computed locally.

| Configuration key | Agent | Tools |
| --- | --- | --- |
| `default_code_interpreter` | Default runtime | Code Interpreter with the CSV |
| `default_function_tool` | Default runtime | Code Interpreter and an application-executed function, `get_fx_rates`; `fx` task only |
| `default_function_tool_guided` | Default runtime | The same, with a tool description that says to read the CSV dates first; `fx` task only |
| `copilot_harness` | **Copilot harness** (`harness.type: microsoft_copilot_preview`) | File read, file write and shell; web and subagents off |

| Task | Turns | Graded deliverable |
| --- | --- | --- |
| `delays` | Worst carrier by late-delivery rate and `late_by_carrier.csv`; then the same without the West region, in the same conversation | The file (counts exact, rates within 0.5 percentage points) and the carrier and rate stated in the answer |
| `fx` | Convert `fee_usd` to euros with the ECB-based daily rates of the [Frankfurter API](https://api.frankfurter.dev), one rate per `ship_date`, and write `fees_eur_by_carrier.csv` | The file (each carrier total within 0.5 EUR). Outcomes: `correct`, `wrong_figures`, `empty_file`, `no_file` |

The harness agent receives the CSV as an `input_file` and returns files by uploading them to Foundry Files with its
own identity. That needs the **Foundry User** role on the project, which `--grant-agent-role` assigns to the agent
identity, then removes afterwards. The reference rates for `fx` are fetched when the run starts, so the machine
running the client needs internet access too, and the harness sandbox must reach `api.frankfurter.dev`.

### Prerequisites

1. Everything under *Order status agent*, with `azure-ai-projects` 2.9.0 or later (the harness classes) and `az` on
   the `PATH`.
2. A model that supports reasoning and tool calling. `gpt-4.1-mini`, the `00a-foundry-core` default, is not one.
   After the bootstrap and before `azd provision`, select one that is available in your region and quota, for
   example `azd env set AZURE_DEFAULT_MODEL gpt-5.4-mini`, `AZURE_DEFAULT_MODEL_VERSION 2026-03-17` and
   `AZURE_DEFAULT_MODEL_CAPACITY 100`, each with `--environment <azd-environment>`.
3. A project in a [region that supports the harness](https://learn.microsoft.com/azure/foundry/agents/concepts/limits-quotas-regions#microsoft-copilot-harness-preview)
   (Sweden Central does), and the harness preview enabled for the subscription. The client sets `allow_preview=True`.
4. Permission to create a role assignment at project scope, for `--grant-agent-role`.

### Run

From this directory:

```bash
python harness_comparison.py --environment <azd-environment> --lane 01a-basic-setup --task all --runs 5 \
  --grant-agent-role --output run.json
```

`--task delays|fx|all`, `--only default|function|guided|harness` (repeatable), `--keep-agent`,
`--role-wait-seconds` (default 240, the documented propagation time is up to five minutes) and `--output` for the full
JSON log, which also records the code, commands and tool results behind every answer. Five runs of every task and
configuration take about 20 minutes. The harness uses tens of thousands of tokens per turn; Code Interpreter sessions
are billed separately. Use synthetic data only.

The client deletes the agent versions, the uploaded and returned Foundry Files and the role assignment unless
`--keep-agent` is set. It does not delete files inside Code Interpreter containers. Remove the lane with
`azd down --force --purge` from the selected lane directory afterwards.

### Test

```bash
python -m unittest -v test_harness_comparison.py test_foundry_project.py
```

### Validation and limits

- Offline: 63 unit tests (all three test modules) passed in a fresh virtual environment installed from
  `requirements.txt`. Mutating five behaviors in a copy (answered calls re-run, the role cleanup, retries on any HTTP
  status, the outage flag, the exchange-rate range limit) made the matching tests fail.
- The live runs below used the code before it was consolidated into the current files. Afterwards, the dataset, prompts,
  instructions, function-tool schemas and every agent definition payload were checked to be byte-identical.
- Live, 2026-12-14, lane `00a-foundry-core` in Sweden Central, `gpt-5.4-mini` (2026-03-17, GlobalStandard), in an independent
  environment that was removed and purged afterwards. Two batches of five runs per task and configuration, plus ten
  runs of the guided function tool. The first batch was re-graded offline with the corrected grader from the answers
  and file contents it recorded; the code, commands and results were recorded only from the second batch on.
  - `delays`, ten runs: the file matched the reference in 10 of 10 turns for both default and harness. The harness
    stated the answer in its final message in 7 of 10 first turns and 10 of 10 second turns; the default agent
    in 10 of 10. Mean tokens per turn: default about 2,100 and 2,500; harness about 45,400 and 34,000.
  - `fx`, ten runs: default 0 of 9 correct (one run was rejected by a service prompt filter, a false positive, and
    is excluded), function tool 3 of 10, guided function tool 10 of 10, harness 10 of 10. In one default run the
    agent wrote invented exchange rates into its code and returned a file of plausible totals without saying so.
    Mean tokens: about 2,600, 8,000, 5,100 and 57,000.
- The guided description was written after reading the first function-tool traces, so that configuration was tuned on
  these data; the harness configuration was not tuned.
- Live, 2026-12-15, lane `01a-basic-setup` in Sweden Central with `gpt-5.4-mini` (2026-03-17, GlobalStandard),
  using the current clients without changing prompts, definitions or graders. The lane passed all 12 live
  infrastructure and provisioned-agent checks. One full comparison plus two additional harness-only `fx` runs:
  - `delays`: both turns returned correct files and stated the correct carrier and rate, on both runtimes.
  - `fx`: the default runtime returned no file because it could not reach the rates API; the function-tool variant
    returned wrong figures; the guided function-tool variant returned a correct CSV.
  - Harness `fx`: all three responses completed, but only two returned a downloadable CSV; both files matched the
    reference within the grader's 0.5 EUR tolerance. The first run fetched the rates and printed correct totals
    in its shell trace, but its answer only named a workspace path without uploading the file. It was graded
    `no_file`, not a pass. A completed response or a zero client exit code alone does not establish a correct deliverable.
  - The demo agents and temporary Foundry User assignments were confirmed removed; the resource group was removed
    and purged afterwards. These are compatibility smoke tests, not a replacement for the larger `00a` measurements.
- Not covered: other models, regions or datasets; tracing and portal views; the harness web, subagent and skill
  features; private networking, egress policies and Code Interpreter network settings; cost in currency; and a
  harness agent without Foundry User on the project. The harness is a preview without an SLA.
