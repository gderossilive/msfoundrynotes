import json
import unittest
from types import SimpleNamespace
from unittest.mock import MagicMock, Mock, patch

import order_status_agent as agent
from foundry_project import ConfigurationError, Deployment


def message(text: str, input_tokens: int = 10, output_tokens: int = 5) -> SimpleNamespace:
    return SimpleNamespace(
        id=f"resp-{text[:6]}",
        output=[SimpleNamespace(type="message")],
        output_text=text,
        usage=SimpleNamespace(input_tokens=input_tokens, output_tokens=output_tokens),
    )


def function_call(order_id: str, call_id: str = "call-1") -> SimpleNamespace:
    item = SimpleNamespace(
        type="function_call",
        name="get_order_status",
        arguments=json.dumps({"order_id": order_id}),
        call_id=call_id,
    )
    return SimpleNamespace(id="resp-call", output=[item], output_text="", usage=None)


class FakeOpenAI:
    """Replays scripted responses and records every request."""

    def __init__(self, script: list) -> None:
        self.script = list(script)
        self.requests: list[dict] = []
        self.created = 0
        self.deleted = 0
        self.responses = SimpleNamespace(create=self._create)
        self.conversations = SimpleNamespace(
            create=self._create_conversation,
            delete=self._delete_conversation,
            items=SimpleNamespace(
                list=lambda conversation_id: [SimpleNamespace(type="message")] * 2
            ),
        )

    def _create(self, input, conversation):
        self.requests.append({"input": input, "conversation": conversation})
        item = self.script.pop(0)
        if isinstance(item, Exception):
            raise item
        return item

    def _create_conversation(self):
        self.created += 1
        return SimpleNamespace(id=f"conv-{self.created}")

    def _delete_conversation(self, conversation_id):
        self.deleted += 1

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


FULL_SCRIPT = [
    message("Please give me your email."),
    function_call("ORD-1001"),
    message("Order ORD-1001 shipped."),
    message("It arrives on 2026-12-16."),
    function_call("ORD-9999"),
    message("Order ORD-9999 was not found."),
    function_call("ORD-1002"),
    message("The service timed out."),
    message("You have not asked about any order."),
]


def fake_project(openai: FakeOpenAI, listed=None) -> Mock:
    project = Mock()
    versions = iter([SimpleNamespace(version="1"), SimpleNamespace(version="2")])
    project.agents.create_version.side_effect = lambda **kwargs: next(versions)
    project.agents.list_versions.side_effect = (
        [[], [SimpleNamespace(version="1"), SimpleNamespace(version="2")]]
        if listed is None
        else listed
    )
    project.get_openai_client.return_value = openai
    return project


DEPLOYMENT = Deployment("aifoundry123", "core-project", "gpt-4.1-mini")


class OrderToolTests(unittest.TestCase):
    def test_returns_the_order_for_a_known_id_in_any_case(self) -> None:
        self.assertEqual(
            agent.run_tool(json.dumps({"order_id": "ord-1001"})),
            {
                "found": True,
                "order_id": "ORD-1001",
                "status": "shipped",
                "carrier": "Northwind Freight",
                "eta": "2026-12-16",
            },
        )

    def test_reports_an_unknown_order_as_not_found(self) -> None:
        self.assertEqual(agent.run_tool(json.dumps({"order_id": "ORD-9999"})), {"found": False})

    def test_reports_an_outage_as_an_error_result_without_raising(self) -> None:
        with agent.simulated_outage():
            result = agent.run_tool(json.dumps({"order_id": "ORD-1002"}))

        self.assertEqual(result, {"error": "order_service_unavailable", "detail": "TimeoutError"})
        self.assertFalse(agent.SERVICE_DOWN)


class AgentDefinitionTests(unittest.TestCase):
    def test_both_versions_use_the_default_runtime_without_a_copilot_harness(self) -> None:
        for definition in agent.agent_definitions("gpt-4.1-mini"):
            payload = definition.as_dict()
            self.assertEqual(payload["kind"], "prompt")
            self.assertNotIn("harness", payload)


class AskTests(unittest.TestCase):
    def test_submits_the_tool_output_in_the_same_conversation(self) -> None:
        openai = FakeOpenAI([function_call("ORD-1001", "call-7"), message("Shipped.", 20, 8)])

        run = agent.ask(openai, "conv-1", "Where is order ORD-1001?")

        second = openai.requests[1]
        self.assertEqual(second["conversation"], "conv-1")
        self.assertEqual(second["input"][0]["type"], "function_call_output")
        self.assertEqual(second["input"][0]["call_id"], "call-7")
        self.assertEqual(json.loads(second["input"][0]["output"])["status"], "shipped")
        self.assertEqual(run["answer"], "Shipped.")
        self.assertEqual(run["tool_calls"][0]["arguments"], {"order_id": "ORD-1001"})
        self.assertEqual((run["input_tokens"], run["output_tokens"]), (20, 8))

    def test_answers_without_a_tool_call_in_one_request(self) -> None:
        openai = FakeOpenAI([message("Hello.")])

        run = agent.ask(openai, "conv-1", "Hi")

        self.assertEqual(len(openai.requests), 1)
        self.assertEqual(run["tool_calls"], [])

    def test_stops_an_agent_that_keeps_requesting_tools(self) -> None:
        openai = FakeOpenAI([function_call("ORD-1001")] * (agent.MAX_TOOL_ROUNDS + 1))

        with self.assertRaisesRegex(RuntimeError, "kept requesting tools"):
            agent.ask(openai, "conv-1", "Loop")


class RunDemoTests(unittest.TestCase):
    def test_runs_the_full_scenario_and_removes_what_it_created(self) -> None:
        openai = FakeOpenAI(FULL_SCRIPT)
        project = fake_project(openai)

        results = agent.run_demo(project, DEPLOYMENT, "demo", sleep=Mock())

        self.assertTrue(all(results["checks"].values()), results["checks"])
        self.assertEqual(results["versions_created"], ["1", "2"])
        self.assertEqual(
            [call.kwargs["agent_version"] for call in project.agents.delete_version.call_args_list],
            ["1", "2"],
        )
        self.assertEqual(openai.created, openai.deleted)
        self.assertFalse(agent.SERVICE_DOWN)

    def test_keeps_the_versions_on_request(self) -> None:
        project = fake_project(FakeOpenAI(FULL_SCRIPT))

        agent.run_demo(project, DEPLOYMENT, "demo", keep_agent=True, sleep=Mock())

        project.agents.delete_version.assert_not_called()

    def test_cleans_up_and_resets_the_outage_flag_when_a_request_fails(self) -> None:
        failing = list(FULL_SCRIPT[:6]) + [RuntimeError("model unavailable")]
        openai = FakeOpenAI(failing)
        project = fake_project(openai)

        with self.assertRaisesRegex(RuntimeError, "model unavailable"):
            agent.run_demo(project, DEPLOYMENT, "demo", sleep=Mock())

        self.assertEqual(project.agents.delete_version.call_count, 2)
        self.assertEqual(openai.created, openai.deleted)
        self.assertFalse(agent.SERVICE_DOWN)

    def test_refuses_to_reuse_an_existing_agent_name(self) -> None:
        project = fake_project(FakeOpenAI([]), listed=[[SimpleNamespace(version="3")]])

        with self.assertRaisesRegex(ConfigurationError, "already exists"):
            agent.run_demo(project, DEPLOYMENT, "demo", sleep=Mock())

        project.agents.create_version.assert_not_called()


class EvaluateTests(unittest.TestCase):
    def test_flags_a_follow_up_that_called_the_tool_again(self) -> None:
        openai = FakeOpenAI(
            FULL_SCRIPT[:3] + [function_call("ORD-1001"), message("Again.")] + FULL_SCRIPT[4:]
        )

        results = agent.run_demo(fake_project(openai), DEPLOYMENT, "demo", sleep=Mock())

        self.assertFalse(results["checks"]["follow_up_needs_no_new_tool_call"])
        self.assertTrue(results["checks"]["found_order_comes_from_tool"])


class ParseArgsTests(unittest.TestCase):
    def test_rejects_an_invalid_agent_name(self) -> None:
        with self.assertRaises(SystemExit):
            agent.parse_args(["--environment", "dev", "--agent-name", "bad_name!"])


class MainTests(unittest.TestCase):
    @patch("order_status_agent.AzureCliCredential")
    @patch("order_status_agent.AIProjectClient")
    @patch("order_status_agent.load_deployment", return_value=DEPLOYMENT)
    def test_exits_nonzero_when_a_check_fails(self, load: Mock, client: MagicMock, credential: Mock) -> None:
        results = {
            "runs": {},
            "checks": {"a": True, "b": False},
        }
        with patch("order_status_agent.run_demo", return_value=results):
            self.assertEqual(agent.main(["--environment", "dev"]), 1)

    @patch("order_status_agent.load_deployment", side_effect=ConfigurationError("bad"))
    def test_exits_2_on_configuration_errors(self, load: Mock) -> None:
        self.assertEqual(agent.main(["--environment", "dev"]), 2)


if __name__ == "__main__":
    unittest.main()
