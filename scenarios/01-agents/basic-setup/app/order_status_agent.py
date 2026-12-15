#!/usr/bin/env python3
"""Order-status prompt agent: version 1 without tools, version 2 with one function tool.

Runs against the Foundry project of a provisioned 00a-foundry-core or 01a-basic-setup lane. Synthetic data only.
"""
import argparse
import json
import sys
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Iterator, Sequence

from azure.ai.projects import AIProjectClient
from azure.ai.projects.models import FunctionTool, PromptAgentDefinition
from azure.core.exceptions import HttpResponseError
from azure.identity import AzureCliCredential

from foundry_project import (
    AGENT_NAME_PATTERN,
    DEFAULT_LANE_ID,
    LANE_DIRECTORIES,
    PROJECT_READY_ATTEMPTS,
    PROJECT_READY_DELAY_SECONDS,
    ConfigurationError,
    Deployment,
    conversation,
    create_first_version,
    list_versions,
    load_deployment,
)

DEFAULT_AGENT_NAME = "order-status-demo"
MAX_TOOL_ROUNDS = 5

# The function tool: it runs in this process and its results are all the agent ever sees.
ORDERS = {
    "ORD-1001": {"status": "shipped", "carrier": "Northwind Freight", "eta": "2026-12-16"},
    "ORD-1002": {"status": "processing", "carrier": None, "eta": None},
}
SERVICE_DOWN = False  # set to True to simulate an outage


def get_order_status(order_id: str) -> dict:
    if SERVICE_DOWN:
        raise TimeoutError("order service unavailable")
    order = ORDERS.get(order_id.upper())
    if order is None:
        return {"found": False}                                   # outcome 2: no such order
    return {"found": True, "order_id": order_id.upper(), **order}  # outcome 1: the order


def run_tool(arguments: str) -> dict:
    try:
        return get_order_status(**json.loads(arguments))
    except TimeoutError as exc:                                   # outcome 3: the tool failed
        return {"error": "order_service_unavailable", "detail": type(exc).__name__}


@contextmanager
def simulated_outage() -> Iterator[None]:
    global SERVICE_DOWN
    SERVICE_DOWN = True
    try:
        yield
    finally:
        SERVICE_DOWN = False


BASE_INSTRUCTIONS = (
    "You are the order-status assistant of a fictional online shop. "
    "Answer questions about customer orders. "
    "Keep every answer to two sentences at most."
)
TOOL_INSTRUCTIONS = BASE_INSTRUCTIONS + (
    " Use the get_order_status tool for every order question. "
    "Answer only from the tool result. "
    "If the order is not found or the tool reports an error, "
    "say so plainly and do not guess."
)
ORDER_TOOL = FunctionTool(
    name="get_order_status",
    description="Return the status, carrier and estimated delivery date of one order.",
    parameters={
        "type": "object",
        "properties": {
            "order_id": {"type": "string", "description": "Order number such as ORD-1001"}
        },
        "required": ["order_id"],
        "additionalProperties": False,
    },
    strict=True,
)


def agent_definitions(model: str) -> tuple[PromptAgentDefinition, PromptAgentDefinition]:
    return (
        # No harness is set: both versions run on the default prompt-agent runtime.
        PromptAgentDefinition(model=model, instructions=BASE_INSTRUCTIONS),
        PromptAgentDefinition(model=model, instructions=TOOL_INSTRUCTIONS, tools=[ORDER_TOOL]),
    )


def ask(openai: Any, conversation_id: str, text: str) -> dict[str, Any]:
    """One user turn: call the agent, run any function it requests, return the final answer."""
    started = time.perf_counter()
    tool_calls: list[dict[str, Any]] = []
    input_tokens = output_tokens = rounds = 0
    response = openai.responses.create(input=text, conversation=conversation_id)
    while True:
        if response.usage:
            input_tokens += response.usage.input_tokens
            output_tokens += response.usage.output_tokens
        outputs = []
        for item in response.output:
            if item.type == "function_call":
                result = run_tool(item.arguments)   # your code, your process
                tool_calls.append(
                    {"name": item.name, "arguments": json.loads(item.arguments), "result": result}
                )
                outputs.append(
                    {"type": "function_call_output", "call_id": item.call_id, "output": json.dumps(result)}
                )
        if not outputs:
            break
        rounds += 1
        if rounds > MAX_TOOL_ROUNDS:
            raise RuntimeError(f"The agent kept requesting tools after {MAX_TOOL_ROUNDS} rounds.")
        response = openai.responses.create(input=outputs, conversation=conversation_id)
    return {
        "question": text,
        "answer": response.output_text,
        "tool_calls": tool_calls,
        "seconds": round(time.perf_counter() - started, 1),
        "input_tokens": input_tokens,
        "output_tokens": output_tokens,
        "response_id": response.id,
    }


def run_demo(
    project: Any,
    deployment: Deployment,
    agent_name: str,
    *,
    keep_agent: bool = False,
    attempts: int = PROJECT_READY_ATTEMPTS,
    delay: float = PROJECT_READY_DELAY_SECONDS,
    sleep: Callable[[float], None] = time.sleep,
) -> dict[str, Any]:
    if list_versions(project, agent_name):
        raise ConfigurationError(
            f'An agent named "{agent_name}" already exists in the project; choose another --agent-name.'
        )
    results: dict[str, Any] = {
        "started": datetime.now(timezone.utc).isoformat(),
        "model": deployment.model_deployment_name,
        "agent": agent_name,
        "runs": {},
    }
    runs = results["runs"]
    created: list[str] = []
    no_tool, with_tool = agent_definitions(deployment.model_deployment_name)
    try:
        version_1 = create_first_version(
            project, agent_name, no_tool, attempts=attempts, delay=delay, sleep=sleep
        )
        created.append(version_1.version)
        with project.get_openai_client(agent_name=agent_name) as openai:
            with conversation(openai) as conversation_id:
                runs["v1_no_tool"] = ask(openai, conversation_id, "Where is order ORD-1001?")

        version_2 = project.agents.create_version(agent_name=agent_name, definition=with_tool)
        created.append(version_2.version)
        results["versions_listed"] = list_versions(project, agent_name)

        with project.get_openai_client(agent_name=agent_name) as openai:
            with conversation(openai) as conversation_id:
                runs["v2_found"] = ask(openai, conversation_id, "Where is order ORD-1001?")
                runs["v2_follow_up"] = ask(openai, conversation_id, "And when will it arrive?")
                results["conversation_item_types"] = [
                    item.type for item in openai.conversations.items.list(conversation_id=conversation_id)
                ]
            with conversation(openai) as conversation_id:
                runs["v2_not_found"] = ask(openai, conversation_id, "What is the status of order ORD-9999?")
            with simulated_outage(), conversation(openai) as conversation_id:
                runs["v2_tool_down"] = ask(openai, conversation_id, "Where is order ORD-1002?")
            with conversation(openai) as conversation_id:
                runs["v2_new_conversation"] = ask(
                    openai, conversation_id, "Which order did I ask about before?"
                )
    finally:
        if not keep_agent:
            for version in created:
                try:
                    project.agents.delete_version(agent_name=agent_name, agent_version=version)
                except HttpResponseError as exc:
                    print(f"Could not delete {agent_name} version {version}: {exc.message}", file=sys.stderr)
    results["versions_created"] = created
    results["finished"] = datetime.now(timezone.utc).isoformat()
    results["checks"] = evaluate(results)
    return results


def evaluate(results: dict[str, Any]) -> dict[str, bool]:
    """Structural checks on tool use. They do not judge the wording of any answer."""
    runs = results["runs"]

    def tool_results(name: str) -> list[dict[str, Any]]:
        return [call["result"] for call in runs[name]["tool_calls"]]

    found = tool_results("v2_found")
    down = tool_results("v2_tool_down")
    return {
        "version_without_tool_makes_no_tool_call": not runs["v1_no_tool"]["tool_calls"],
        "version_history_lists_both_versions": len(results.get("versions_listed", [])) == 2,
        "found_order_comes_from_tool": len(found) == 1
        and found[0].get("found") is True
        and found[0].get("order_id") == "ORD-1001",
        "follow_up_needs_no_new_tool_call": not runs["v2_follow_up"]["tool_calls"],
        "missing_order_comes_from_tool": tool_results("v2_not_found") == [{"found": False}],
        "tool_failure_comes_from_tool": len(down) == 1 and "error" in down[0],
        "new_conversation_makes_no_tool_call": not runs["v2_new_conversation"]["tool_calls"],
    }


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run the order-status prompt agent against the project of an accepted lane."
    )
    parser.add_argument(
        "--environment", required=True, help="Name of the provisioned azd environment of the lane."
    )
    parser.add_argument(
        "--lane", choices=tuple(LANE_DIRECTORIES), default=DEFAULT_LANE_ID,
        help="Lane the azd environment belongs to. Defaults to 00a-foundry-core."
    )
    parser.add_argument(
        "--agent-name",
        default=DEFAULT_AGENT_NAME,
        help=f"Name of the demo agent; it must not exist yet. Defaults to {DEFAULT_AGENT_NAME}.",
    )
    parser.add_argument(
        "--keep-agent", action="store_true", help="Keep the agent versions created by this run."
    )
    parser.add_argument("--output", type=Path, help="Write the full run log as JSON to this path.")
    args = parser.parse_args(argv)
    if not AGENT_NAME_PATTERN.fullmatch(args.agent_name):
        parser.error("--agent-name must use up to 63 letters, numbers and hyphens.")
    return args


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        deployment = load_deployment(args.environment, args.lane)
        with AIProjectClient(
            endpoint=deployment.project_endpoint, credential=AzureCliCredential()
        ) as project:
            results = run_demo(project, deployment, args.agent_name, keep_agent=args.keep_agent)
    except ConfigurationError as exc:
        print(f"Configuration error: {exc}", file=sys.stderr)
        return 2
    except HttpResponseError as exc:
        print(f"Request error: {exc.message}", file=sys.stderr)
        return 1

    if args.output:
        args.output.write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    for name, run in results["runs"].items():
        print(f"[{name}] {run['question']}\n  {run['answer']}\n  tool calls: {len(run['tool_calls'])}")
    for name, passed in results["checks"].items():
        print(f"{'PASS' if passed else 'FAIL'} {name}")
    return 0 if all(results["checks"].values()) else 1


if __name__ == "__main__":
    raise SystemExit(main())
