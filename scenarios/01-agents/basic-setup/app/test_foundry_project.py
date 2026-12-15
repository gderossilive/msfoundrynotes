import json
import subprocess
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from azure.core.exceptions import HttpResponseError, ResourceNotFoundError

import foundry_project as fp


def http_error(status: int) -> HttpResponseError:
    error = HttpResponseError(message=f"HTTP {status}")
    error.status_code = status
    return error


class LoadDeploymentTests(unittest.TestCase):
    @staticmethod
    def completed(values: dict) -> subprocess.CompletedProcess:
        return subprocess.CompletedProcess(args=[], returncode=0, stdout=json.dumps(values), stderr="")

    VALUES = {
        "FOUNDRY_SCENARIO_LANE_ID": "00a-foundry-core",
        "AZURE_AI_ACCOUNT_NAME": "aifoundry123",
        "AZURE_AI_PROJECT_NAME": "core-project",
        "AZURE_AI_MODEL_DEPLOYMENT_NAME": "gpt-4.1-mini",
    }
    PROJECT_ID = (
        "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-foundry"
        "/providers/Microsoft.CognitiveServices/accounts/aifoundry123/projects/core-project"
    )

    @patch("foundry_project.subprocess.run")
    def test_builds_the_project_endpoint_from_the_default_lane(self, run: Mock) -> None:
        run.return_value = self.completed(self.VALUES)

        deployment = fp.load_deployment("dev")

        self.assertEqual(
            deployment.project_endpoint,
            "https://aifoundry123.services.ai.azure.com/api/projects/core-project",
        )
        self.assertIsNone(deployment.project_id)
        self.assertEqual(run.call_args.kwargs["cwd"], fp.LANE_DIRECTORIES["00a-foundry-core"])

    @patch("foundry_project.subprocess.run")
    def test_reads_the_environment_of_the_basic_setup_lane(self, run: Mock) -> None:
        run.return_value = self.completed({**self.VALUES, "FOUNDRY_SCENARIO_LANE_ID": "01a-basic-setup"})

        fp.load_deployment("dev", "01a-basic-setup")

        self.assertEqual(run.call_args.kwargs["cwd"], fp.LANE_DIRECTORIES["01a-basic-setup"])

    def test_rejects_a_lane_it_does_not_accept(self) -> None:
        with self.assertRaisesRegex(fp.ConfigurationError, "Lane must be one of"):
            fp.load_deployment("dev", "01a-standard-setup")

    @patch("foundry_project.subprocess.run")
    def test_rejects_an_environment_of_another_lane(self, run: Mock) -> None:
        run.return_value = self.completed({**self.VALUES, "FOUNDRY_SCENARIO_LANE_ID": "01a-basic-setup"})

        with self.assertRaisesRegex(fp.ConfigurationError, "not bound to lane 00a-foundry-core"):
            fp.load_deployment("dev")

    @patch("foundry_project.subprocess.run")
    def test_rejects_a_missing_project_name(self, run: Mock) -> None:
        values = {k: v for k, v in self.VALUES.items() if k != "AZURE_AI_PROJECT_NAME"}
        run.return_value = self.completed(values)

        with self.assertRaisesRegex(fp.ConfigurationError, "AZURE_AI_PROJECT_NAME"):
            fp.load_deployment("dev")

    @patch("foundry_project.subprocess.run")
    def test_returns_the_project_resource_id_when_the_lane_exposes_one(self, run: Mock) -> None:
        run.return_value = self.completed({**self.VALUES, "AZURE_AI_PROJECT_ID": self.PROJECT_ID})

        self.assertEqual(fp.load_deployment("dev").project_id, self.PROJECT_ID)

    @patch("foundry_project.subprocess.run")
    def test_rejects_a_malformed_project_resource_id(self, run: Mock) -> None:
        run.return_value = self.completed({**self.VALUES, "AZURE_AI_PROJECT_ID": "/subscriptions/x/projects/p"})

        with self.assertRaisesRegex(fp.ConfigurationError, "AZURE_AI_PROJECT_ID"):
            fp.load_deployment("dev")


class CreateFirstVersionTests(unittest.TestCase):
    def test_retries_only_while_the_project_answers_404(self) -> None:
        project = Mock()
        project.agents.create_version.side_effect = [http_error(404), http_error(404), "created"]
        sleep = Mock()

        result = fp.create_first_version(project, "demo", Mock(), attempts=5, delay=60, sleep=sleep)

        self.assertEqual(result, "created")
        self.assertEqual(sleep.call_count, 2)

    def test_does_not_retry_an_authorization_error(self) -> None:
        project = Mock()
        project.agents.create_version.side_effect = http_error(403)
        sleep = Mock()

        with self.assertRaises(HttpResponseError):
            fp.create_first_version(project, "demo", Mock(), attempts=5, delay=60, sleep=sleep)

        sleep.assert_not_called()

    def test_gives_up_after_the_last_attempt(self) -> None:
        project = Mock()
        project.agents.create_version.side_effect = http_error(404)

        with self.assertRaises(HttpResponseError):
            fp.create_first_version(project, "demo", Mock(), attempts=2, delay=1, sleep=Mock())

        self.assertEqual(project.agents.create_version.call_count, 2)


class ListVersionsTests(unittest.TestCase):
    def test_lists_the_versions_of_an_agent(self) -> None:
        project = Mock()
        project.agents.list_versions.return_value = [SimpleNamespace(version="1"), SimpleNamespace(version="2")]

        self.assertEqual(fp.list_versions(project, "demo"), ["1", "2"])

    def test_treats_an_unknown_agent_as_having_no_versions(self) -> None:
        project = Mock()
        project.agents.list_versions.side_effect = ResourceNotFoundError("no such agent")

        self.assertEqual(fp.list_versions(project, "demo"), [])


class ConversationTests(unittest.TestCase):
    def test_deletes_the_conversation_even_when_the_body_fails(self) -> None:
        openai = Mock()
        openai.conversations.create.return_value = SimpleNamespace(id="conv-1")

        with self.assertRaises(RuntimeError), fp.conversation(openai):
            raise RuntimeError("boom")

        openai.conversations.delete.assert_called_once_with(conversation_id="conv-1")


if __name__ == "__main__":
    unittest.main()
