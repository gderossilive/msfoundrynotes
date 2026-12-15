#!/usr/bin/env python3

import argparse
import json
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from typing import Any, Sequence

from chat_completions import (
    ACCOUNT_PATTERN,
    COGNITIVE_SERVICES_SCOPE,
    LANE_DIRECTORIES,
    MODEL_PATTERN,
    TOKEN_SCOPE,
    ConfigurationError,
    create_openai_client,
    request_error_types,
)

ACCELERATOR_PATTERN = re.compile(r"^(A100_80GB|H100_80GB|H200_141GB|MI300_192GB)$")
THINK_BLOCK = re.compile(r"<think>.*?</think>", re.DOTALL)
TOKEN_SCOPES = {"foundry": TOKEN_SCOPE, "cognitiveservices": COGNITIVE_SERVICES_SCOPE}
DEFAULT_PROMPT = "Reply with exactly: Hello from dedicated GPUs."


@dataclass(frozen=True)
class ManagedComputeDeployment:
    account_name: str
    deployment_name: str
    accelerator_type: str
    instance_count: int
    baseline_deployment_name: str

    @property
    def base_url(self) -> str:
        return f"https://{self.account_name}.services.ai.azure.com/openai/v1/"


def load_managed_compute(environment_name: str) -> ManagedComputeDeployment:
    try:
        result = subprocess.run(
            ["azd", "env", "get-values", "--environment", environment_name, "--output", "json"],
            cwd=LANE_DIRECTORIES["00a"],
            capture_output=True,
            check=False,
            text=True,
        )
    except FileNotFoundError as exc:
        raise ConfigurationError("Azure Developer CLI (azd) is required but was not found.") from exc
    if result.returncode != 0:
        detail = result.stderr.strip() or "azd returned no diagnostic output"
        raise ConfigurationError(f'Unable to read azd environment "{environment_name}": {detail}')
    try:
        values = json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise ConfigurationError("azd returned invalid JSON for the selected environment.") from exc
    if not isinstance(values, dict) or values.get("FOUNDRY_SCENARIO_LANE_ID") != "00a-foundry-core":
        raise ConfigurationError(f'azd environment "{environment_name}" is not bound to lane 00a.')
    if values.get("AZURE_MANAGED_COMPUTE_ENABLED") not in (True, "true", "True"):
        raise ConfigurationError(
            "The Managed Compute profile is not enabled. Set AZURE_ENABLE_MANAGED_COMPUTE=true "
            "in the azd environment and provision again."
        )

    account = values.get("AZURE_AI_ACCOUNT_NAME")
    deployment = values.get("AZURE_MANAGED_COMPUTE_DEPLOYMENT_NAME")
    baseline = values.get("AZURE_AI_MODEL_DEPLOYMENT_NAME")
    accelerator = values.get("AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE")
    instances = values.get("AZURE_MANAGED_COMPUTE_INSTANCE_COUNT")
    if not isinstance(account, str) or not ACCOUNT_PATTERN.fullmatch(account):
        raise ConfigurationError("The deployed lane is missing a valid AZURE_AI_ACCOUNT_NAME.")
    if not isinstance(deployment, str) or not MODEL_PATTERN.fullmatch(deployment):
        raise ConfigurationError("The deployed lane is missing a valid AZURE_MANAGED_COMPUTE_DEPLOYMENT_NAME.")
    if not isinstance(baseline, str) or not MODEL_PATTERN.fullmatch(baseline):
        raise ConfigurationError("The deployed lane is missing a valid AZURE_AI_MODEL_DEPLOYMENT_NAME.")
    if not isinstance(accelerator, str) or not ACCELERATOR_PATTERN.fullmatch(accelerator):
        raise ConfigurationError("The deployed lane is missing a valid AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE.")
    try:
        instance_count = int(instances)
    except (TypeError, ValueError) as exc:
        raise ConfigurationError("AZURE_MANAGED_COMPUTE_INSTANCE_COUNT must be an integer.") from exc
    if instance_count < 1:
        raise ConfigurationError("AZURE_MANAGED_COMPUTE_INSTANCE_COUNT must be positive.")
    return ManagedComputeDeployment(account, deployment, accelerator, instance_count, baseline)


def complete_timed(client: Any, model: str, prompt: str, max_tokens: int) -> dict[str, Any]:
    normalized = prompt.strip()
    if not normalized:
        raise ConfigurationError("Prompt must not be empty.")
    started = time.perf_counter()
    completion = client.chat.completions.create(
        model=model,
        messages=[{"role": "user", "content": normalized}],
        max_tokens=max_tokens,
    )
    elapsed = time.perf_counter() - started
    if not completion.choices:
        raise RuntimeError(f"Deployment {model} returned no completion choices.")

    choice = completion.choices[0]
    content = choice.message.content if isinstance(choice.message.content, str) else ""
    text = THINK_BLOCK.sub("", content).strip()
    if not text:
        hint = " Increase --max-tokens: the reasoning budget may have used all output tokens." if (
            choice.finish_reason == "length"
        ) else ""
        raise RuntimeError(f"Deployment {model} returned no answer text.{hint}")

    usage = getattr(completion, "usage", None)
    return {
        "deployment": model,
        "text": text,
        "finish_reason": choice.finish_reason,
        "latency_seconds": round(elapsed, 3),
        "prompt_tokens": getattr(usage, "prompt_tokens", None),
        "completion_tokens": getattr(usage, "completion_tokens", None),
    }


def run(
    deployment: ManagedComputeDeployment,
    client: Any,
    prompt: str,
    max_tokens: int,
    compare: bool,
) -> list[dict[str, Any]]:
    targets = [deployment.deployment_name]
    if compare:
        targets.append(deployment.baseline_deployment_name)
    return [complete_timed(client, target, prompt, max_tokens) for target in targets]


def format_report(deployment: ManagedComputeDeployment, results: list[dict[str, Any]]) -> str:
    lines = [
        f"Managed Compute: {deployment.deployment_name} "
        f"({deployment.instance_count} instance(s), {deployment.accelerator_type})"
    ]
    for result in results:
        lines.append(
            f"[{result['deployment']}] {result['latency_seconds']}s, "
            f"prompt_tokens={result['prompt_tokens']}, completion_tokens={result['completion_tokens']}, "
            f"finish_reason={result['finish_reason']}"
        )
        lines.append(result["text"])
    return "\n".join(lines)


def positive_int(value: str) -> int:
    parsed = int(value)
    if parsed < 1 or parsed > 8192:
        raise argparse.ArgumentTypeError("must be between 1 and 8192")
    return parsed


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Call the open-weight model deployed by the optional 00a Managed Compute profile."
    )
    parser.add_argument("--environment", required=True, help="Name of the provisioned 00a azd environment.")
    parser.add_argument("--max-tokens", type=positive_int, default=1024, help="Output limit per call.")
    parser.add_argument(
        "--compare",
        action="store_true",
        help="Also send the same prompt to the lane's Azure OpenAI deployment for a side-by-side view.",
    )
    parser.add_argument("--json", action="store_true", help="Print machine-readable results.")
    parser.add_argument(
        "--token-scope",
        choices=tuple(TOKEN_SCOPES),
        default="foundry",
        help="Entra audience for the bearer token. Defaults to the documented Foundry scope.",
    )
    parser.add_argument("prompt", nargs="?", default=DEFAULT_PROMPT, help="Single synthetic prompt.")
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        deployment = load_managed_compute(args.environment)
        client = create_openai_client(deployment.base_url, TOKEN_SCOPES[args.token_scope])
        results = run(deployment, client, args.prompt, args.max_tokens, args.compare)
    except ConfigurationError as exc:
        print(f"Configuration error: {exc}", file=sys.stderr)
        return 2
    except request_error_types() as exc:
        print(f"Request error: {exc}", file=sys.stderr)
        return 1
    except RuntimeError as exc:
        print(f"Response error: {exc}", file=sys.stderr)
        return 1

    if args.json:
        print(json.dumps({"deployment": deployment.deployment_name, "results": results}, indent=2))
    else:
        print(format_report(deployment, results))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
