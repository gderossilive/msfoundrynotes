"""What the two clients share: the deployment of an accepted lane read from azd, and agent-version helpers."""
import json
import re
import subprocess
import sys
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Iterator

from azure.ai.projects.models import PromptAgentDefinition
from azure.core.exceptions import HttpResponseError, ResourceNotFoundError

SCENARIOS_ROOT = Path(__file__).resolve().parents[3]
# Both public lanes are live-verified; model-specific results and limits are in prompt-agents.md.
LANE_DIRECTORIES = {
    "00a-foundry-core": SCENARIOS_ROOT / "00-models" / "00a-foundry-core",
    "01a-basic-setup": SCENARIOS_ROOT / "01-agents" / "basic-setup" / "01a-basic-setup",
}
DEFAULT_LANE_ID = "00a-foundry-core"
ACCOUNT_PATTERN = re.compile(r"^[a-zA-Z0-9-]+$")
NAME_PATTERN = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$")
AGENT_NAME_PATTERN = re.compile(r"^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$")
PROJECT_ID_PATTERN = re.compile(
    r"^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+"
    r"/providers/Microsoft\.CognitiveServices/accounts/[^/]+/projects/[^/]+$"
)
# A brand-new project can answer the first agent write with 404 for a while.
PROJECT_READY_ATTEMPTS = 30
PROJECT_READY_DELAY_SECONDS = 60


class ConfigurationError(RuntimeError):
    pass


@dataclass(frozen=True)
class Deployment:
    account_name: str
    project_name: str
    model_deployment_name: str
    project_id: str | None = None

    @property
    def project_endpoint(self) -> str:
        return f"https://{self.account_name}.services.ai.azure.com/api/projects/{self.project_name}"


def load_deployment(environment_name: str, lane_id: str = DEFAULT_LANE_ID) -> Deployment:
    if lane_id not in LANE_DIRECTORIES:
        raise ConfigurationError(f"Lane must be one of: {', '.join(LANE_DIRECTORIES)}.")
    try:
        result = subprocess.run(
            ["azd", "env", "get-values", "--environment", environment_name, "--output", "json"],
            cwd=LANE_DIRECTORIES[lane_id],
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
    if not isinstance(values, dict):
        raise ConfigurationError("azd environment values must be a JSON object.")
    if values.get("FOUNDRY_SCENARIO_LANE_ID") != lane_id:
        raise ConfigurationError(f'azd environment "{environment_name}" is not bound to lane {lane_id}.')

    account_name = values.get("AZURE_AI_ACCOUNT_NAME")
    project_name = values.get("AZURE_AI_PROJECT_NAME")
    model_name = values.get("AZURE_AI_MODEL_DEPLOYMENT_NAME")
    if not isinstance(account_name, str) or not ACCOUNT_PATTERN.fullmatch(account_name):
        raise ConfigurationError("The deployed lane is missing a valid AZURE_AI_ACCOUNT_NAME.")
    if not isinstance(project_name, str) or not NAME_PATTERN.fullmatch(project_name):
        raise ConfigurationError("The deployed lane is missing a valid AZURE_AI_PROJECT_NAME.")
    if not isinstance(model_name, str) or not NAME_PATTERN.fullmatch(model_name):
        raise ConfigurationError("The deployed lane is missing a valid AZURE_AI_MODEL_DEPLOYMENT_NAME.")
    project_id = values.get("AZURE_AI_PROJECT_ID") or None
    if project_id is not None and not PROJECT_ID_PATTERN.fullmatch(str(project_id)):
        raise ConfigurationError("The deployed lane has an invalid AZURE_AI_PROJECT_ID.")
    return Deployment(account_name, project_name, model_name, project_id)


@contextmanager
def conversation(openai: Any) -> Iterator[str]:
    created = openai.conversations.create()
    try:
        yield created.id
    finally:
        openai.conversations.delete(conversation_id=created.id)


def list_versions(project: Any, agent_name: str) -> list[str]:
    try:
        return [version.version for version in project.agents.list_versions(agent_name=agent_name)]
    except ResourceNotFoundError:
        return []


def create_first_version(
    project: Any,
    agent_name: str,
    definition: PromptAgentDefinition,
    *,
    attempts: int,
    delay: float,
    sleep: Callable[[float], None],
) -> Any:
    for attempt in range(1, attempts + 1):
        try:
            return project.agents.create_version(agent_name=agent_name, definition=definition)
        except HttpResponseError as exc:
            if exc.status_code != 404 or attempt == attempts:
                raise
            print(
                f"Project not ready for agent writes (404); retry {attempt}/{attempts - 1} in {delay:g}s.",
                file=sys.stderr,
            )
            sleep(delay)
    raise AssertionError("unreachable")
