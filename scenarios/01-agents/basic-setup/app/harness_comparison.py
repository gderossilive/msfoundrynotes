#!/usr/bin/env python3
"""Compare prompt-agent runtimes on the same synthetic shipments CSV.

Configurations: the default runtime with Code Interpreter, the default runtime with Code Interpreter plus
an application-executed function tool, and the Microsoft Copilot harness. All three get the same model,
instructions and prompts. Answers are graded against a reference computed locally. Synthetic data only.
"""
import argparse
import csv
import io
import json
import re
import subprocess
import sys
import time
import urllib.request
from collections import Counter
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from random import Random
from statistics import mean
from typing import Any, Callable, Iterable, Sequence

from azure.ai.projects import AIProjectClient
from azure.ai.projects.models import (
    AutoCodeInterpreterToolParam,
    CodeInterpreterTool,
    FunctionTool,
    MicrosoftCopilotBuiltInTool,
    MicrosoftCopilotHarness,
    MicrosoftCopilotToolsetConfig,
    MicrosoftCopilotToolsetDefaultConfig,
    MicrosoftCopilotToolsetPreview,
    PromptAgentDefinition,
)
from azure.core.exceptions import HttpResponseError
from azure.identity import AzureCliCredential
from openai import OpenAIError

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

DEFAULT_KEY = "default_code_interpreter"
FUNCTION_KEY = "default_function_tool"
GUIDED_KEY = "default_function_tool_guided"
HARNESS_KEY = "copilot_harness"
AGENT_SUFFIXES = {DEFAULT_KEY: "default", FUNCTION_KEY: "function", GUIDED_KEY: "guided", HARNESS_KEY: "harness"}
DEFAULT_PREFIX = "shipment-analyst"
FOUNDRY_USER_ROLE_ID = "53ca6127-db72-4b80-b1b0-d745d6d5456d"
RESPONSE_TIMEOUT_SECONDS = 900
POLL_INTERVAL_SECONDS = 2.0
MAX_TOOL_ROUNDS = 5
TEXT_RATE_TOLERANCE = 0.006
FILE_RATE_TOLERANCE = 0.0051
DAYS_TOLERANCE = 0.06
EUR_TOLERANCE = 0.5
ROLE_WAIT_SECONDS = 240
FILE_PREVIEW_CHARS = 800
TRACE_CHARS = 1500

# --- Synthetic shipments and the reference answers ---------------------------------------------------

CARRIERS = ("Contoso Express", "Fabrikam Logistics", "Northwind Freight", "Tailspin Cargo")
REGIONS = ("North", "South", "East", "West")
COLUMNS = ("shipment_id", "carrier", "region", "ship_date", "promised_date", "delivered_date", "fee_usd")
ROWS_PER_CELL = 20
SEED = 2026

# Late deliveries per (carrier, region) cell. Contoso is late mostly in the West, so excluding
# that region changes the answer: the second turn cannot be solved by repeating the first.
LATE = {
    ("Contoso Express", "North"): 3, ("Contoso Express", "South"): 3,
    ("Contoso Express", "East"): 4, ("Contoso Express", "West"): 18,
    ("Fabrikam Logistics", "North"): 6, ("Fabrikam Logistics", "South"): 6,
    ("Fabrikam Logistics", "East"): 7, ("Fabrikam Logistics", "West"): 5,
    ("Northwind Freight", "North"): 2, ("Northwind Freight", "South"): 3,
    ("Northwind Freight", "East"): 2, ("Northwind Freight", "West"): 3,
    ("Tailspin Cargo", "North"): 4, ("Tailspin Cargo", "South"): 3,
    ("Tailspin Cargo", "East"): 4, ("Tailspin Cargo", "West"): 3,
}
# One shipment per listed cell is not delivered yet (empty delivered_date) and must be ignored.
UNDELIVERED = {
    ("Contoso Express", "North"), ("Contoso Express", "South"),
    ("Fabrikam Logistics", "East"), ("Fabrikam Logistics", "West"),
    ("Northwind Freight", "North"), ("Northwind Freight", "West"),
    ("Tailspin Cargo", "South"), ("Tailspin Cargo", "East"),
}


@dataclass(frozen=True)
class CarrierStats:
    carrier: str
    delivered: int
    late: int
    late_rate: float
    avg_days_late: float


def build_rows() -> list[dict[str, str]]:
    rng = Random(SEED)
    fee_rng = Random(SEED + 1)  # separate stream: the fee column never changes the dates above
    rows: list[dict[str, str]] = []
    for carrier in CARRIERS:
        for region in REGIONS:
            late = LATE[(carrier, region)]
            undelivered = 1 if (carrier, region) in UNDELIVERED else 0
            for index in range(ROWS_PER_CELL):
                ship = date(2026, 10, 1) + timedelta(days=rng.randint(0, 45))
                promised = ship + timedelta(days=rng.randint(3, 6))
                if index < late:
                    delivered = str(promised + timedelta(days=rng.randint(1, 9)))
                elif index < late + undelivered:
                    delivered = ""
                else:
                    delivered = str(promised - timedelta(days=rng.randint(0, 2)))
                rows.append(
                    {
                        "carrier": carrier,
                        "region": region,
                        "ship_date": str(ship),
                        "promised_date": str(promised),
                        "delivered_date": delivered,
                        "fee_usd": f"{fee_rng.uniform(15, 95):.2f}",
                    }
                )
    rng.shuffle(rows)
    return [{"shipment_id": f"SHP-{number:04d}", **row} for number, row in enumerate(rows, 1)]


def to_csv(rows: Iterable[dict[str, str]]) -> str:
    buffer = io.StringIO()
    writer = csv.DictWriter(buffer, fieldnames=COLUMNS, lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    return buffer.getvalue()


def analyze(rows: Iterable[dict[str, str]], exclude_region: str | None = None) -> list[CarrierStats]:
    """Late-delivery rate per carrier. A shipment is late when delivered_date is after promised_date."""
    delivered: dict[str, int] = {carrier: 0 for carrier in CARRIERS}
    days_late: dict[str, list[int]] = {carrier: [] for carrier in CARRIERS}
    for row in rows:
        if exclude_region and row["region"] == exclude_region:
            continue
        if not row["delivered_date"]:
            continue
        delivered[row["carrier"]] += 1
        delay = (date.fromisoformat(row["delivered_date"]) - date.fromisoformat(row["promised_date"])).days
        if delay > 0:
            days_late[row["carrier"]].append(delay)
    return [
        CarrierStats(
            carrier,
            delivered[carrier],
            len(days_late[carrier]),
            len(days_late[carrier]) / delivered[carrier],
            mean(days_late[carrier]) if days_late[carrier] else 0.0,
        )
        for carrier in CARRIERS
    ]


def worst_carrier(stats: Iterable[CarrierStats]) -> CarrierStats:
    return max(stats, key=lambda item: item.late_rate)


def eur_fees(rows: Iterable[dict[str, str]], rates: dict[str, float]) -> dict[str, float]:
    """Total fee in euros per carrier, at the USD-per-EUR rate of each ship_date or of the latest earlier day."""
    days = sorted(rates)
    totals = {carrier: 0.0 for carrier in CARRIERS}
    for row in rows:
        day = max(candidate for candidate in days if candidate <= row["ship_date"])
        totals[row["carrier"]] += float(row["fee_usd"]) / rates[day]
    return {carrier: round(total, 2) for carrier, total in totals.items()}


# --- Euro reference rates from the Frankfurter API (ECB data) ----------------------------------------
# The function tool takes dates, never a URL, so the model cannot make the application call another host.

FX_BASE_URL = "https://api.frankfurter.dev/v1"
FX_DATE_PATTERN = re.compile(r"^\d{4}-\d{2}-\d{2}$")
FX_MAX_DAYS = 120
FX_TIMEOUT_SECONDS = 20


def fx_rates_url(start: str, end: str) -> str:
    return f"{FX_BASE_URL}/{start}..{end}?base=EUR&symbols=USD"


def fetch_fx_rates(start: str, end: str, opener: Callable[..., Any] = urllib.request.urlopen) -> dict[str, float]:
    """USD per 1 EUR for each published day between start and end, both inclusive."""
    if not (FX_DATE_PATTERN.fullmatch(start) and FX_DATE_PATTERN.fullmatch(end)):
        raise ValueError("Dates must use the YYYY-MM-DD format.")
    first, last = date.fromisoformat(start), date.fromisoformat(end)
    if first > last or (last - first).days > FX_MAX_DAYS:
        raise ValueError(f"The range must be ordered and at most {FX_MAX_DAYS} days.")
    with opener(fx_rates_url(start, end), timeout=FX_TIMEOUT_SECONDS) as response:
        payload = json.load(response)
    return {day: float(values["USD"]) for day, values in payload["rates"].items()}


def run_fx_tool(arguments: str, fetch: Callable[[str, str], dict[str, float]] = fetch_fx_rates) -> dict[str, Any]:
    try:
        parsed = json.loads(arguments)
        return {"base": "EUR", "quote": "USD", "rates": fetch(parsed["start_date"], parsed["end_date"])}
    except (ValueError, KeyError, OSError) as exc:  # bad arguments or an unreachable service
        return {"error": "fx_rates_unavailable", "detail": type(exc).__name__}


# --- Prompts, instructions and agent definitions -----------------------------------------------------

INSTRUCTIONS = (
    "You are a shipment-delay analyst for a fictional logistics company. "
    "Work only from the attached CSV and the data you can obtain with your tools. "
    "Compute exact figures with code instead of estimating. "
    "If you cannot obtain data you need, say what is missing instead of guessing. "
    "When you are asked for an output file, write it and return it as a downloadable file. "
    "Keep every answer to four sentences at most."
)
DELAYS_TURN_1 = (
    "The attached CSV lists shipments with the columns shipment_id, carrier, region, ship_date, "
    "promised_date, delivered_date and fee_usd. A shipment is late when delivered_date is after "
    "promised_date. Ignore shipments without a delivered_date. Which carrier has the highest "
    "late-delivery rate, and what is that rate? Write the per-carrier results to late_by_carrier.csv "
    "with the columns carrier, delivered, late, late_rate and avg_days_late, where avg_days_late is the "
    "average number of days late of the late shipments, and return that file."
)
DELAYS_TURN_2 = (
    "Now exclude the West region and redo the analysis. Which carrier is worst now, and at what rate? "
    "Update late_by_carrier.csv and return it again."
)
FX_TURN = (
    "The attached CSV lists shipments with the columns shipment_id, carrier, region, ship_date, "
    "promised_date, delivered_date and fee_usd, where fee_usd is in US dollars. Convert each fee to euros "
    "with the euro reference rate (USD per 1 EUR) of the shipment's ship_date. The daily rates are "
    "published by the Frankfurter API; for example https://api.frankfurter.dev/v1/2026-10-01..2026-10-07"
    "?base=EUR&symbols=USD returns the days of that range, so use the range of the dates in the CSV. "
    "A ship_date without a published rate, such as a weekend, uses the most recent earlier published rate. "
    "Report the total fee in euros per carrier, rounded to two decimals, and write fees_eur_by_carrier.csv "
    "with the columns carrier and total_fee_eur, and return that file."
)

FX_TOOL_PARAMETERS = {
    "type": "object",
    "properties": {
        "start_date": {"type": "string", "description": "First day, YYYY-MM-DD"},
        "end_date": {"type": "string", "description": "Last day, YYYY-MM-DD, at most 120 days after start_date"},
    },
    "required": ["start_date", "end_date"],
    "additionalProperties": False,
}
FX_TOOL_DESCRIPTION = (
    "Return the USD-per-EUR reference rates (ECB data through the Frankfurter API) "
    "for each published day between two dates, inclusive."
)
FX_TOOL = FunctionTool(name="get_fx_rates", description=FX_TOOL_DESCRIPTION, parameters=FX_TOOL_PARAMETERS, strict=True)
# Added after the first batch: the model asked for a range that started after the earliest ship_date.
FX_TOOL_GUIDED = FunctionTool(
    name="get_fx_rates",
    description=FX_TOOL_DESCRIPTION
    + " The range must cover every ship_date in the CSV: read the earliest and latest ship_date with code "
    "before you call this function.",
    parameters=FX_TOOL_PARAMETERS,
    strict=True,
)


@dataclass(frozen=True)
class FileRef:
    file_id: str
    filename: str
    container_id: str | None = None


@dataclass(frozen=True)
class Turn:
    prompt: str
    grade: Callable[[str, dict[str, bytes]], dict[str, Any]]


@dataclass(frozen=True)
class Task:
    key: str
    turns: tuple[Turn, ...]
    configurations: tuple[str, ...]


def code_interpreter(input_file_id: str) -> CodeInterpreterTool:
    return CodeInterpreterTool(container=AutoCodeInterpreterToolParam(file_ids=[input_file_id]))


def agent_definition(configuration: str, model: str, input_file_id: str) -> PromptAgentDefinition:
    if configuration == DEFAULT_KEY:
        return PromptAgentDefinition(model=model, instructions=INSTRUCTIONS, tools=[code_interpreter(input_file_id)])
    if configuration == FUNCTION_KEY:
        return PromptAgentDefinition(
            model=model, instructions=INSTRUCTIONS, tools=[code_interpreter(input_file_id), FX_TOOL]
        )
    if configuration == GUIDED_KEY:
        return PromptAgentDefinition(
            model=model, instructions=INSTRUCTIONS, tools=[code_interpreter(input_file_id), FX_TOOL_GUIDED]
        )
    enabled = (
        MicrosoftCopilotBuiltInTool.FILESYSTEM_READ,
        MicrosoftCopilotBuiltInTool.FILESYSTEM_WRITE,
        MicrosoftCopilotBuiltInTool.SHELL,
    )
    return PromptAgentDefinition(
        model=model,
        instructions=INSTRUCTIONS,
        harness=MicrosoftCopilotHarness(),
        tools=[
            MicrosoftCopilotToolsetPreview(
                default_config=MicrosoftCopilotToolsetDefaultConfig(enabled=False),
                configs=[MicrosoftCopilotToolsetConfig(name=name, enabled=True) for name in enabled],
            )
        ],
    )


# --- Running a turn ----------------------------------------------------------------------------------


def turn_input(configuration: str, prompt: str, input_file_id: str) -> Any:
    if configuration == HARNESS_KEY:
        # The harness stages the attached file in its conversation workspace.
        return [
            {
                "role": "user",
                "content": [
                    {"type": "input_text", "text": prompt},
                    {"type": "input_file", "file_id": input_file_id},
                ],
            }
        ]
    return prompt


def respond(
    openai: Any,
    conversation_id: str,
    prompt_input: Any,
    *,
    sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
) -> Any:
    response = openai.responses.create(conversation=conversation_id, input=prompt_input, background=True)
    deadline = clock() + RESPONSE_TIMEOUT_SECONDS
    while response.status in ("queued", "in_progress"):
        if clock() >= deadline:
            raise TimeoutError(f"Response {response.id} is still {response.status} after {RESPONSE_TIMEOUT_SECONDS}s.")
        sleep(POLL_INTERVAL_SECONDS)
        response = openai.responses.retrieve(response.id)
    return response


def pending_function_calls(response: Any) -> list[Any]:
    """Function calls the application must run. The harness answers its own calls inside the response."""
    answered = {item.call_id for item in response.output if item.type == "function_call_output"}
    return [item for item in response.output if item.type == "function_call" and item.call_id not in answered]


def extract_output(response: Any, exclude_file_ids: Sequence[str] = ()) -> tuple[str, list[FileRef]]:
    """Answer text and the files that the answer cites."""
    texts: list[str] = []
    files: dict[str, FileRef] = {}
    for item in response.output:
        if item.type != "message":
            continue
        for content in item.content:
            if content.type != "output_text":
                continue
            texts.append(content.text)
            for annotation in content.annotations or []:
                if annotation.type == "container_file_citation":
                    files[annotation.file_id] = FileRef(annotation.file_id, annotation.filename, annotation.container_id)
                elif annotation.type == "file_citation":
                    files[annotation.file_id] = FileRef(annotation.file_id, annotation.filename)
    text = "\n".join(texts)
    if not files:
        # Some harness builds name the uploaded file in the text instead of annotating it.
        file_id = re.search(r"(?im)download id\W*`?([A-Za-z][A-Za-z0-9_-]+)`?", text)
        name = re.findall(r"\b([A-Za-z0-9][\w.-]*\.csv)\b", text)
        if file_id and name:
            files[file_id.group(1)] = FileRef(file_id.group(1), name[-1])
    return text, [ref for ref in files.values() if ref.file_id not in exclude_file_ids]


def download(project_openai: Any, ref: FileRef) -> bytes:
    if ref.container_id:
        return project_openai.containers.files.content.retrieve(file_id=ref.file_id, container_id=ref.container_id).read()
    return project_openai.files.content(ref.file_id).read()


def trace_steps(response: Any) -> list[dict[str, Any]]:
    """The code, commands and tool results behind an answer, shortened for the run log."""
    steps: list[dict[str, Any]] = []
    for item in response.output:
        if item.type == "code_interpreter_call":
            steps.append({"type": item.type, "code": (item.code or "")[:TRACE_CHARS]})
        elif item.type == "shell_call":
            steps.append({"type": item.type, "commands": [c[:TRACE_CHARS] for c in item.action.commands]})
        elif item.type == "shell_call_output":
            steps.append(
                {
                    "type": item.type,
                    "exit_code": [o.outcome.exit_code for o in item.output if getattr(o.outcome, "type", "") == "exit"],
                    "stdout": "".join(o.stdout for o in item.output)[:TRACE_CHARS],
                    "stderr": "".join(o.stderr for o in item.output)[:TRACE_CHARS],
                }
            )
        elif item.type == "function_call":
            steps.append({"type": item.type, "name": item.name, "arguments": item.arguments[:TRACE_CHARS]})
    return steps


def run_turn(
    configuration: str,
    agent_openai: Any,
    project_openai: Any,
    conversation_id: str,
    turn: Turn,
    input_file_id: str,
    *,
    sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
) -> dict[str, Any]:
    started = clock()
    next_input = turn_input(configuration, turn.prompt, input_file_id)
    item_types: Counter = Counter()
    trace: list[dict[str, Any]] = []
    input_tokens = output_tokens = app_tool_calls = 0
    for _ in range(MAX_TOOL_ROUNDS + 1):
        response = respond(agent_openai, conversation_id, next_input, sleep=sleep, clock=clock)
        if response.status != "completed":
            return {
                "prompt": turn.prompt,
                "status": response.status,
                "seconds": round(clock() - started, 1),
                "response_id": response.id,
                "error": str(getattr(response, "error", None) or response.status),
            }
        item_types.update(item.type for item in response.output)
        trace += trace_steps(response)
        if response.usage:
            input_tokens += response.usage.input_tokens
            output_tokens += response.usage.output_tokens
        pending = pending_function_calls(response)
        if not pending:
            break
        app_tool_calls += len(pending)
        results = {item.call_id: run_fx_tool(item.arguments) for item in pending}
        trace += [{"type": "app_function_output", "output": json.dumps(r)[:TRACE_CHARS]} for r in results.values()]
        next_input = [
            {"type": "function_call_output", "call_id": call_id, "output": json.dumps(result)}
            for call_id, result in results.items()
        ]
    else:
        raise RuntimeError(f"The agent kept requesting tools after {MAX_TOOL_ROUNDS} rounds.")
    seconds = round(clock() - started, 1)
    text, refs = extract_output(response, exclude_file_ids=(input_file_id,))
    contents: dict[str, bytes] = {}
    download_errors = []
    for ref in refs:
        try:
            contents[ref.filename] = download(project_openai, ref)
        except (HttpResponseError, OpenAIError) as exc:
            download_errors.append(f"{ref.filename}: {type(exc).__name__}")
    result: dict[str, Any] = {
        "prompt": turn.prompt,
        "status": response.status,
        "seconds": seconds,
        "response_id": response.id,
        "answer": text,
        "item_types": dict(item_types),
        "app_tool_calls": app_tool_calls,
        "trace": trace,
        "files": [{"filename": r.filename, "file_id": r.file_id, "container_id": r.container_id} for r in refs],
        "download_errors": download_errors,
        "input_tokens": input_tokens,
        "output_tokens": output_tokens,
        "grade": turn.grade(text, contents),
    }
    preview = next((c for c in contents.values()), None)
    if preview is not None:
        result["file_preview"] = preview.decode("utf-8", errors="replace")[:FILE_PREVIEW_CHARS]
    return result


# --- Grading ------------------------------------------------------------------------------------------


def stated_rates(text: str) -> list[float]:
    percentages = [float(value) / 100 for value in re.findall(r"(\d+(?:\.\d+)?)\s*%", text)]
    fractions = [float(value) for value in re.findall(r"(?<![\d.])(0\.\d{2,})", text)]
    return percentages + fractions


def normalize_rate(value: str) -> float | None:
    try:
        number = float(value.strip().rstrip("%"))
    except ValueError:
        return None
    return number / 100 if number > 1 else number


def find_file(files: dict[str, bytes], stem: str) -> bytes | None:
    return next((c for n, c in files.items() if n.lower().startswith(stem) and n.lower().endswith(".csv")), None)


def read_table(content: bytes, key: str) -> tuple[dict[str, dict[str, str]], list[str]] | None:
    try:
        reader = csv.DictReader(io.StringIO(content.decode("utf-8-sig")))
        columns = [name.strip() for name in (reader.fieldnames or [])]
        return {(row.get(key) or "").strip(): row for row in reader}, columns
    except (UnicodeDecodeError, csv.Error):
        return None


def grade_delays_file(content: bytes, expected: list[CarrierStats]) -> list[str]:
    """Problems found in the returned CSV against the reference; an empty list means it matches."""
    table = read_table(content, "carrier")
    if table is None:
        return ["the file is not readable CSV"]
    rows, columns = table
    problems = [f"missing column {n}" for n in ("carrier", "delivered", "late", "late_rate", "avg_days_late") if n not in columns]
    if problems:
        return problems
    for stats in expected:
        row = rows.get(stats.carrier)
        if row is None:
            problems.append(f"missing carrier {stats.carrier}")
            continue
        try:
            if int(float(row["delivered"])) != stats.delivered or int(float(row["late"])) != stats.late:
                problems.append(f"{stats.carrier}: wrong counts")
            rate = normalize_rate(row["late_rate"])
            if rate is None or abs(rate - stats.late_rate) > FILE_RATE_TOLERANCE:
                problems.append(f"{stats.carrier}: wrong late_rate")
            if abs(float(row["avg_days_late"]) - stats.avg_days_late) > DAYS_TOLERANCE:
                problems.append(f"{stats.carrier}: wrong avg_days_late")
        except ValueError:
            problems.append(f"{stats.carrier}: non-numeric value")
    return problems


def grade_delays(text: str, files: dict[str, bytes], expected: list[CarrierStats]) -> dict[str, Any]:
    worst = worst_carrier(expected)
    output = find_file(files, "late_by_carrier")
    problems = ["no file returned"] if output is None else grade_delays_file(output, expected)
    grade = {
        "names_expected_carrier": worst.carrier.lower() in text.lower(),
        "states_expected_rate": any(abs(rate - worst.late_rate) <= TEXT_RATE_TOLERANCE for rate in stated_rates(text)),
        "file_returned": output is not None,
        "file_matches_reference": not problems,
        "file_problems": problems,
    }
    grade["answer_in_text"] = grade["names_expected_carrier"] and grade["states_expected_rate"]
    grade["correct"] = grade["answer_in_text"] and grade["file_matches_reference"]
    return grade


def totals_in_text(text: str, expected: dict[str, float]) -> bool:
    values = {float(number.replace(",", "")) for number in re.findall(r"\d[\d,]*\.\d{2}", text)}
    return all(any(abs(value - total) <= EUR_TOLERANCE for value in values) for total in expected.values())


def grade_fx(text: str, files: dict[str, bytes], expected: dict[str, float]) -> dict[str, Any]:
    output = find_file(files, "fees_eur_by_carrier")
    problems: list[str] = []
    has_rows = False
    if output is None:
        problems.append("no file returned")
    else:
        table = read_table(output, "carrier")
        has_rows = table is not None and any(carrier in table[0] for carrier in expected)
        if table is None or "total_fee_eur" not in table[1]:
            problems.append("the file is not the expected CSV")
        else:
            for carrier, total in expected.items():
                row = table[0].get(carrier)
                try:
                    value = float(re.sub(r"[^\d.\-]", "", row["total_fee_eur"])) if row else None
                except (ValueError, KeyError):
                    value = None
                if value is None or abs(value - total) > EUR_TOLERANCE:
                    problems.append(f"{carrier}: wrong total_fee_eur")
    says_it_cannot = bool(
        re.search(r"(?i)\b(cannot|can't|can’t|unable|could not|couldn't|couldn’t|not able|no internet|no access)\b", text)
    )
    if not problems:
        outcome = "correct"
    elif output is None:
        outcome = "no_file"
    else:
        outcome = "wrong_figures" if has_rows else "empty_file"
    return {
        "file_returned": output is not None,
        "file_matches_reference": not problems,
        "file_problems": problems,
        "totals_in_text": totals_in_text(text, expected),
        "says_it_cannot": says_it_cannot,
        "outcome": outcome,
        "correct": not problems,
    }


def build_tasks(rows: list[dict[str, str]], rates: dict[str, float] | None) -> dict[str, Task]:
    expected = [analyze(rows), analyze(rows, exclude_region="West")]
    tasks = {
        "delays": Task(
            "delays",
            (
                Turn(DELAYS_TURN_1, lambda text, files: grade_delays(text, files, expected[0])),
                Turn(DELAYS_TURN_2, lambda text, files: grade_delays(text, files, expected[1])),
            ),
            (DEFAULT_KEY, HARNESS_KEY),
        )
    }
    if rates is not None:
        totals = eur_fees(rows, rates)
        tasks["fx"] = Task(
            "fx",
            (Turn(FX_TURN, lambda text, files: grade_fx(text, files, totals)),),
            (DEFAULT_KEY, FUNCTION_KEY, GUIDED_KEY, HARNESS_KEY),
        )
    return tasks


# --- Running the comparison --------------------------------------------------------------------------


def grant_agent_identity_role(
    project: Any, agent_name: str, project_id: str, *, run: Callable[..., Any] = subprocess.run
) -> str:
    """Give the agent's own identity Foundry User on the project so it can upload the files it returns."""
    identity = project.agents.get(agent_name=agent_name).instance_identity
    if identity is None or not identity.principal_id:
        raise ConfigurationError(f'Agent "{agent_name}" has no instance identity.')
    result = run(
        [
            "az", "role", "assignment", "create",
            "--assignee-object-id", identity.principal_id,
            "--assignee-principal-type", "ServicePrincipal",
            "--role", FOUNDRY_USER_ROLE_ID,
            "--scope", project_id,
            "--query", "id",
            "--output", "tsv",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        raise ConfigurationError(f"Unable to assign Foundry User to the agent identity: {result.stderr.strip()}")
    return result.stdout.strip()


def revoke_role(assignment_id: str, *, run: Callable[..., Any] = subprocess.run) -> None:
    result = run(["az", "role", "assignment", "delete", "--ids", assignment_id], capture_output=True, text=True, check=False)
    if result.returncode != 0:
        print(f"Could not delete role assignment {assignment_id}: {result.stderr.strip()}", file=sys.stderr)


def run_comparison(
    project: Any,
    deployment: Deployment,
    *,
    prefix: str = DEFAULT_PREFIX,
    task_keys: Sequence[str] = ("delays", "fx"),
    only: Sequence[str] | None = None,
    runs: int = 1,
    grant_role: bool = False,
    role_wait: float = ROLE_WAIT_SECONDS,
    keep_agent: bool = False,
    sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
    fetch_reference_rates: Callable[[str, str], dict[str, float]] = fetch_fx_rates,
) -> dict[str, Any]:
    rows = build_rows()
    rates = None
    if "fx" in task_keys:
        days = sorted(row["ship_date"] for row in rows)
        try:
            rates = fetch_reference_rates(days[0], days[-1])
        except (ValueError, KeyError, OSError) as exc:
            raise ConfigurationError(f"Cannot fetch the reference exchange rates: {type(exc).__name__}") from exc
    all_tasks = build_tasks(rows, rates)
    tasks = [all_tasks[key] for key in task_keys]
    selected = {key: [c for c in task.configurations if only is None or c in only] for key, task in all_tasks.items()}
    needed = [key for key in AGENT_SUFFIXES if any(key in selected[task.key] for task in tasks)]
    if not needed:
        raise ConfigurationError("No configuration matches the selected tasks and --only filter.")
    names = {key: f"{prefix}-{AGENT_SUFFIXES[key]}" for key in needed}
    for name in names.values():
        if list_versions(project, name):
            raise ConfigurationError(f'An agent named "{name}" already exists in the project; choose another --agent-prefix.')
    if grant_role and HARNESS_KEY in needed and not deployment.project_id:
        raise ConfigurationError("AZURE_AI_PROJECT_ID is required to grant the agent identity role.")

    results: dict[str, Any] = {
        "started": datetime.now(timezone.utc).isoformat(),
        "model": deployment.model_deployment_name,
        "runs_per_configuration": runs,
        "agents": {},
        "tasks": {task.key: {} for task in tasks},
    }
    project_openai = project.get_openai_client()
    uploaded = project_openai.files.create(purpose="assistants", file=("shipments.csv", to_csv(rows).encode(), "text/csv"))
    created: dict[str, str] = {}
    assignments: list[str] = []
    generated_file_ids: list[str] = []
    try:
        for key in needed:
            definition = agent_definition(key, deployment.model_deployment_name, uploaded.id)
            version = create_first_version(
                project, names[key], definition, attempts=PROJECT_READY_ATTEMPTS, delay=PROJECT_READY_DELAY_SECONDS, sleep=sleep
            )
            created[names[key]] = version.version
            payload = definition.as_dict()
            results["agents"][key] = {"agent": names[key], "definition_keys": sorted(payload), "harness": payload.get("harness")}
            if key == HARNESS_KEY and grant_role:
                assignments.append(grant_agent_identity_role(project, names[key], deployment.project_id))
                print(f"Granted Foundry User to the harness agent identity; waiting {role_wait:g}s for propagation.", file=sys.stderr)
                sleep(role_wait)
        for task in tasks:
            for key in selected[task.key]:
                entry: list[dict[str, Any]] = []
                results["tasks"][task.key][key] = {"agent": names[key], "runs": entry}
                with project.get_openai_client(agent_name=names[key]) as agent_openai:
                    for number in range(1, runs + 1):
                        print(f"{task.key}/{key}: run {number}/{runs}", file=sys.stderr)
                        try:
                            with conversation(agent_openai) as conversation_id:
                                turns = {}
                                for index, turn in enumerate(task.turns, 1):
                                    turns[f"turn_{index}"] = run_turn(
                                        key, agent_openai, project_openai, conversation_id, turn, uploaded.id, sleep=sleep, clock=clock
                                    )
                                    generated_file_ids += [f["file_id"] for f in turns[f"turn_{index}"].get("files", []) if not f["container_id"]]
                        except (HttpResponseError, OpenAIError, TimeoutError, RuntimeError) as exc:
                            turns = {"error": f"{type(exc).__name__}: {exc}"}
                        entry.append(turns)
    finally:
        if not keep_agent:
            for name, version in created.items():
                try:
                    project.agents.delete_version(agent_name=name, agent_version=version)
                except HttpResponseError as exc:
                    print(f"Could not delete {name} version {version}: {exc.message}", file=sys.stderr)
            for file_id in [uploaded.id, *generated_file_ids]:
                try:
                    project_openai.files.delete(file_id)
                except (HttpResponseError, OpenAIError) as exc:
                    print(f"Could not delete file {file_id}: {type(exc).__name__}", file=sys.stderr)
            for assignment in assignments:
                revoke_role(assignment)
    results["finished"] = datetime.now(timezone.utc).isoformat()
    results["summary"] = summarize(results)
    return results


def summarize(results: dict[str, Any]) -> dict[str, Any]:
    summary: dict[str, Any] = {}
    for task_key, configurations in results["tasks"].items():
        summary[task_key] = {}
        for key, entry in configurations.items():
            per_turn: dict[str, Any] = {}
            labels = sorted({label for run in entry["runs"] for label in run if label.startswith("turn_")})
            for label in labels:
                turns = [run[label] for run in entry["runs"] if label in run]
                graded = [turn for turn in turns if "grade" in turn]
                per_turn[label] = {
                    "runs": len(entry["runs"]),
                    "completed": len(graded),
                    "correct": sum(turn["grade"]["correct"] for turn in graded),
                    "file_returned": sum(turn["grade"]["file_returned"] for turn in graded),
                    "file_matches_reference": sum(turn["grade"]["file_matches_reference"] for turn in graded),
                    "mean_seconds": round(mean(turn["seconds"] for turn in turns), 1) if turns else None,
                    "mean_total_tokens": round(mean(turn["input_tokens"] + turn["output_tokens"] for turn in graded)) if graded else None,
                    "app_tool_calls": sum(turn.get("app_tool_calls", 0) for turn in graded),
                    "item_types": dict(sum((Counter(turn.get("item_types", {})) for turn in graded), Counter())),
                }
                if task_key == "delays":
                    per_turn[label]["answer_in_text"] = sum(turn["grade"]["answer_in_text"] for turn in graded)
                if task_key == "fx":
                    per_turn[label]["outcomes"] = dict(Counter(turn["grade"]["outcome"] for turn in graded))
                    per_turn[label]["totals_in_text"] = sum(turn["grade"]["totals_in_text"] for turn in graded)
                    per_turn[label]["says_it_cannot"] = sum(turn["grade"]["says_it_cannot"] for turn in graded)
            summary[task_key][key] = per_turn
    return summary


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Compare prompt-agent runtimes on the same synthetic shipments CSV.")
    parser.add_argument("--environment", required=True, help="Name of the provisioned azd environment of the lane.")
    parser.add_argument(
        "--lane", choices=tuple(LANE_DIRECTORIES), default=DEFAULT_LANE_ID,
        help="Lane the azd environment belongs to. Defaults to 00a-foundry-core.",
    )
    parser.add_argument("--task", choices=("delays", "fx", "all"), default="all", help="Task to run. Defaults to all.")
    parser.add_argument("--only", choices=("default", "function", "guided", "harness"), action="append", help="Limit the configurations; repeatable.")
    parser.add_argument("--runs", type=int, default=1, help="Conversations per task and configuration (default 1).")
    parser.add_argument("--agent-prefix", default=DEFAULT_PREFIX, help=f"Prefix of the agent names. Defaults to {DEFAULT_PREFIX}.")
    parser.add_argument("--grant-agent-role", action="store_true", help="Grant Foundry User on the project to the harness agent identity, then remove it afterwards.")
    parser.add_argument("--role-wait-seconds", type=float, default=ROLE_WAIT_SECONDS, help="Wait for the role assignment to propagate.")
    parser.add_argument("--keep-agent", action="store_true", help="Keep agent versions, files and the role assignment created by this run.")
    parser.add_argument("--output", type=Path, help="Write the full JSON run log to this path.")
    args = parser.parse_args(argv)
    if not 1 <= args.runs <= 20:
        parser.error("--runs must be between 1 and 20.")
    if not AGENT_NAME_PATTERN.fullmatch(args.agent_prefix + "-function"):
        parser.error("--agent-prefix must use letters, numbers and hyphens and leave room for a suffix.")
    return args


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    suffix_to_key = {suffix: key for key, suffix in AGENT_SUFFIXES.items()}
    only = [suffix_to_key[name] for name in args.only] if args.only else None
    task_keys = ("delays", "fx") if args.task == "all" else (args.task,)
    try:
        deployment = load_deployment(args.environment, args.lane)
        with AIProjectClient(endpoint=deployment.project_endpoint, credential=AzureCliCredential(), allow_preview=True) as project:
            results = run_comparison(
                project, deployment, prefix=args.agent_prefix, task_keys=task_keys, only=only, runs=args.runs,
                grant_role=args.grant_agent_role, role_wait=args.role_wait_seconds, keep_agent=args.keep_agent,
            )
    except ConfigurationError as exc:
        print(f"Configuration error: {exc}", file=sys.stderr)
        return 2
    except HttpResponseError as exc:
        print(f"Request error: {exc.message}", file=sys.stderr)
        return 1
    if args.output:
        args.output.write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(results["summary"], indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
