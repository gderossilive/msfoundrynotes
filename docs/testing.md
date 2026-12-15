# Testing and inference

Run the local checks before provisioning. Live checks and inference require a
separately authorized Azure deployment and can incur costs. The current package
contains the 00a public lane and the independent 00c BYO VNet lane of layer 00 (Models), and the
`01a-basic-setup` and `01c-basic-setup` lanes of layer 01 (Agents).

These technical packages support the Microsoft Foundry Notes episodes listed in
the [repository README](../README.md#published-episodes): the 00a and 00c Foundry
Core foundations, both Chat Completions companions, and the 00a model benchmark,
plus Model Fine-Tuning, Model Monitoring, Public Gateway and Token Governance.
The last three technical companions are released on GitHub before their
LinkedIn articles. Article text and publication images are intentionally outside this
repository; this document validates the reproducible code and infrastructure
only.

## Local static checks

From the repository root:

```bash
bash scripts/test-all-scenarios.sh --static
```

The runner checks bootstrap and scenario metadata with mocked Azure commands,
then compiles every lane and validates their scenario contracts, including the
separately applied 00c gateway policy. It does
not call Azure provisioning APIs. Core has no scenario-local blog requirement.

The 00a static suite also runs the seven Python unit-test modules with Azure
access mocked, including deterministic fine-tuning preparation and job contracts.
To run only those tests from `scenarios/00-models/app`:

```bash
python -m unittest -v \
  test_chat_completions.py \
  test_benchmark_documents.py \
  test_prepare_finetuning_data.py \
  test_fine_tune_documents.py \
  test_monitor_model.py \
  test_token_limit_demo.py \
  test_usage_report.py
```

Install `requirements-monitoring.txt` before validation when tracing SDK
contract coverage is required; otherwise those optional tests report skips.
Static checks also validate the opt-in monitoring/gateway Bicep contracts,
the shared policy and per-caller budget defaults. These checks do not
provision Azure resources or prove live ingestion/enforcement.
See the [monitoring](../scenarios/00-models/app/monitor_model-explained.md),
[gateway](../scenarios/00-models/app/public_gateway-explained.md) and
[token demo](../scenarios/00-models/app/token_limit_demo-explained.md)
guides for historical live evidence and separately authorized reproduction.

`python fine_tune_documents.py prepare` is also local-only. It generates ignored
78-example training and 12-example validation JSONL files, leaving the ten
benchmark documents held out. The tests verify the split, message contract,
encoding, duplicate-submission guard, and checkpoint ranking. They do not prove
current model availability, live API compatibility, training success, deployment
readiness, or production accuracy.

Compile the parameter files as well, using either their defaults or explicitly
exported non-secret model settings:

```bash
for parameters in scenarios/00-models/*/infra/main.bicepparam; do
  az bicep build-params --file "$parameters" --stdout >/dev/null || exit 1
done
```

## Live resource checks

From the lane you actually deployed, set the exact lane-local environment name.
The value below is an example, not a discovered deployment:

```bash
cd scenarios/00-models/00a-foundry-core
export TEST_AZD_ENV=dev
azd env get-value AZURE_RESOURCE_GROUP --environment "$TEST_AZD_ENV"
azd env get-value AZURE_SUBSCRIPTION_ID --environment "$TEST_AZD_ENV"
```

Confirm both values refer to your intended deployment. If outputs are missing
after successful provisioning, refresh that environment with
`azd env refresh --environment "$TEST_AZD_ENV"`, then check them again.

```bash
subscription=$(azd env get-value AZURE_SUBSCRIPTION_ID --environment "$TEST_AZD_ENV")
az account set --subscription "$subscription"
bash test/test-scenario.sh --live
```

Live checks inspect the deployed resources and model. These control-plane checks
do not send an inference request or prove that the caller can reach and use the
model endpoint.

For the repository's Python inference client, setup instructions, and mocked
unit tests, see the
[Chat Completions sample](../scenarios/00-models/app/README.md).

## Caller authorization

For the account-level Azure OpenAI endpoint used below, the calling identity
needs an inference role, for example **Cognitive Services OpenAI User** scoped
to the Foundry resource. See the official
[Cognitive Services OpenAI User role definition](https://learn.microsoft.com/azure/role-based-access-control/built-in-roles/ai-machine-learning#cognitive-services-openai-user).
An administrator with role-assignment permission must grant access if it is not
already present. Assign it to the actual caller, not automatically to the project
identity. Allow time for role propagation.

Lane 00a grants its signed-in human deployer the account inference role and
project-scoped **Foundry Owner**, required by this companion to deploy fine-tuned
checkpoints. Earlier benchmark-only sources granted **Foundry User** on the
project; that remains sufficient for the benchmark, but not checkpoint
deployment. Existing deployments must be checked for the workflow's required
role. Lane 00c grants the
backend inference role to the gateway identity; callers are authorized by its
separately applied policy. `az rest` uses the current Azure CLI identity and
obtains its token internally; do not extract, print, paste or persist bearer
tokens. Do not enable shell tracing (`set -x`) or CLI debug logging for
authentication and inference commands.

## Fine-tuning live workflow

The [fine-tuning guide](../scenarios/00-models/app/README.md#document-classification-fine-tuning-00a)
documents the separately executed baseline, submission, monitoring, checkpoint
validation, final held-out test, and cleanup. None is run by local static tests
or lane provisioning. Obtain approval for training, deployment, inference, and
evaluation costs before executing these commands. Keep job state and reports
out of Git and verify remote jobs before retrying a failed submission.

## Manual keyless inference

The example targets a chat-completions-compatible model such as the lane 00a
`gpt-4.1-mini` deployment. Other model families may require a different API or
request schema. Use only synthetic test input and review token costs first.

From the selected lane directory, with `TEST_AZD_ENV` set and the Azure CLI
signed in as the authorized caller:

```bash
set -euo pipefail
account=$(azd env get-value AZURE_AI_ACCOUNT_NAME --environment "$TEST_AZD_ENV")
model=$(azd env get-value AZURE_AI_MODEL_DEPLOYMENT_NAME --environment "$TEST_AZD_ENV")
body=$(jq -cn --arg model "$model" '{
  model: $model,
  messages: [{role: "user", content: "Reply with a short greeting."}],
  max_completion_tokens: 4096
}')
response=$(az rest --method post \
  --url "https://${account}.openai.azure.com/openai/v1/chat/completions" \
  --resource https://cognitiveservices.azure.com \
  --headers Content-Type=application/json \
  --body "$body")
printf '%s' "$response" | jq -e '
  (.error? == null) and
  (.choices[0].message.content | type == "string" and test("\\S"))
' >/dev/null
printf '%s' "$response" | jq -r '.choices[0].message.content'
```

Success requires both a successful HTTP request and nonempty model text. A
resource ID, an accepted deployment or an empty response is not an inference
result. Reasoning models can consume the output allowance before producing
visible text; inspect the response and model guidance before changing the limit.
Do not retry indefinitely or silently treat errors as success.

For `401` or `403`, check the caller, token audience and role scope. For `404`,
check the endpoint, deployment name and supported API. For `429`, check quota,
rate limits and model capacity. For DNS or timeout failures, check the client's
DNS resolution, outbound HTTPS access and proxy settings. Do not bypass TLS checks.

When finished, follow the [cleanup instructions](../README.md#cleanup) and your
lane's additional notes. No agent outbound test is possible in Core because no
agent is deployed.