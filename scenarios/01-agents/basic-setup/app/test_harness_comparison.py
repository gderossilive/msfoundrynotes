import csv
import io
import json
import subprocess
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import harness_comparison as hc
from foundry_project import ConfigurationError, Deployment

ROWS = hc.build_rows()
EXPECTED = [hc.analyze(ROWS), hc.analyze(ROWS, exclude_region="West")]
FEES = {"Contoso Express": 3656.69, "Fabrikam Logistics": 3929.41, "Northwind Freight": 3901.26, "Tailspin Cargo": 4334.34}
DEPLOYMENT = Deployment("aifoundry123", "core-project", "gpt-5.4-mini", "/subscriptions/x/projects/p")


def delays_csv(stats) -> bytes:
    lines = ["carrier,delivered,late,late_rate,avg_days_late"]
    lines += [f"{s.carrier},{s.delivered},{s.late},{s.late_rate},{s.avg_days_late}" for s in stats]
    return "\n".join(lines).encode()


def fees_csv(totals: dict[str, float]) -> bytes:
    return ("carrier,total_fee_eur\n" + "\n".join(f"{c},{v}" for c, v in totals.items())).encode()


def worst_text(stats) -> str:
    worst = hc.worst_carrier(stats)
    return f"{worst.carrier} is worst at {worst.late_rate * 100:.1f}%."


def container_citation(name: str) -> SimpleNamespace:
    return SimpleNamespace(type="container_file_citation", file_id="cf-1", filename=name, container_id="cn-1")


def file_citation(name: str, file_id: str = "file-9") -> SimpleNamespace:
    return SimpleNamespace(type="file_citation", file_id=file_id, filename=name)


def message(text: str, annotations=()) -> SimpleNamespace:
    return SimpleNamespace(
        type="message", content=[SimpleNamespace(type="output_text", text=text, annotations=list(annotations))]
    )


def response(items, status="completed", usage=(10, 5), rid="resp-1") -> SimpleNamespace:
    usage_value = SimpleNamespace(input_tokens=usage[0], output_tokens=usage[1]) if usage else None
    return SimpleNamespace(id=rid, status=status, output=list(items), usage=usage_value, error=None)


def function_call(call_id: str = "call-1", arguments: str = '{"start_date": "2026-10-01", "end_date": "2026-11-15"}'):
    return SimpleNamespace(type="function_call", call_id=call_id, name="get_fx_rates", arguments=arguments)


def function_output(call_id: str = "call-1") -> SimpleNamespace:
    return SimpleNamespace(type="function_call_output", call_id=call_id)


class ScriptedAgent:
    """Replays scripted responses and records the requests."""

    def __init__(self, replies: list) -> None:
        self.replies = list(replies)
        self.requests: list[dict] = []
        self.created = self.deleted = 0
        self.responses = SimpleNamespace(create=self._create, retrieve=Mock())
        self.conversations = SimpleNamespace(create=self._create_conversation, delete=self._delete_conversation)

    def _create(self, conversation, input, background):
        self.requests.append({"conversation": conversation, "input": input, "background": background})
        return self.replies.pop(0)

    def _create_conversation(self):
        self.created += 1
        return SimpleNamespace(id=f"conv-{self.created}")

    def _delete_conversation(self, conversation_id):
        self.deleted += 1

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def project_openai(contents: list[bytes]) -> Mock:
    client = Mock()
    client.files.create.return_value = SimpleNamespace(id="file-in")
    client.files.content.side_effect = lambda file_id: Mock(read=Mock(return_value=contents.pop(0)))
    client.containers.files.content.retrieve.side_effect = lambda **kwargs: Mock(read=Mock(return_value=contents.pop(0)))
    return client


def fake_project(agent: ScriptedAgent, openai: Mock) -> Mock:
    project = Mock()
    project.agents.list_versions.return_value = []
    project.agents.create_version.side_effect = lambda **kwargs: SimpleNamespace(version="1")
    project.get_openai_client.side_effect = lambda agent_name=None: agent if agent_name else openai
    return project


class FakeHttpResponse(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def opener_returning(payload: dict) -> Mock:
    return Mock(return_value=FakeHttpResponse(json.dumps(payload).encode()))


class ShipmentsTests(unittest.TestCase):
    def test_builds_the_expected_dataset_deterministically(self) -> None:
        self.assertEqual(len(ROWS), 320)
        self.assertEqual(sum(1 for row in ROWS if not row["delivered_date"]), 8)
        self.assertEqual(ROWS, hc.build_rows())
        self.assertEqual(len({row["shipment_id"] for row in ROWS}), 320)

    def test_the_worst_carrier_changes_when_the_west_is_excluded(self) -> None:
        overall = hc.worst_carrier(EXPECTED[0])
        without_west = hc.worst_carrier(EXPECTED[1])

        self.assertEqual(overall.carrier, "Contoso Express")
        self.assertEqual((overall.delivered, overall.late), (78, 28))
        self.assertEqual(without_west.carrier, "Fabrikam Logistics")
        self.assertEqual((without_west.delivered, without_west.late), (59, 19))

    def test_undelivered_shipments_are_not_counted_as_on_time(self) -> None:
        contoso = next(s for s in EXPECTED[0] if s.carrier == "Contoso Express")

        self.assertAlmostEqual(contoso.late_rate, 28 / 78)
        self.assertNotAlmostEqual(contoso.late_rate, 28 / 80)

    def test_survives_a_csv_round_trip(self) -> None:
        round_trip = list(csv.DictReader(io.StringIO(hc.to_csv(ROWS))))

        self.assertEqual(hc.analyze(round_trip), EXPECTED[0])

    def test_converts_fees_at_the_rate_of_the_latest_published_day(self) -> None:
        rows = [
            {"carrier": "Contoso Express", "ship_date": "2026-10-03", "fee_usd": "100.00"},  # a Saturday
            {"carrier": "Contoso Express", "ship_date": "2026-10-05", "fee_usd": "50.00"},
        ]

        totals = hc.eur_fees(rows, {"2026-10-02": 1.25, "2026-10-05": 1.0})

        self.assertEqual(totals["Contoso Express"], 130.0)
        self.assertEqual(totals["Tailspin Cargo"], 0.0)


class FetchFxRatesTests(unittest.TestCase):
    def test_returns_usd_per_eur_for_each_published_day(self) -> None:
        opener = opener_returning({"rates": {"2026-10-01": {"USD": 1.1298}, "2026-10-02": {"USD": 1.1225}}})

        rates = hc.fetch_fx_rates("2026-10-01", "2026-10-02", opener)

        self.assertEqual(rates, {"2026-10-01": 1.1298, "2026-10-02": 1.1225})
        self.assertEqual(
            opener.call_args.args[0], "https://api.frankfurter.dev/v1/2026-10-01..2026-10-02?base=EUR&symbols=USD"
        )

    def test_rejects_malformed_unordered_or_too_long_ranges(self) -> None:
        for start, end in (("1/10/2026", "2026-10-02"), ("2026-10-05", "2026-10-01"), ("2026-01-01", "2026-12-31")):
            with self.subTest(start=start, end=end), self.assertRaises(ValueError):
                hc.fetch_fx_rates(start, end, Mock())


class RunFxToolTests(unittest.TestCase):
    def test_returns_the_rates_and_ignores_any_url_the_model_adds(self) -> None:
        fetch = Mock(return_value={"2026-10-01": 1.1})

        result = hc.run_fx_tool(
            json.dumps({"start_date": "2026-10-01", "end_date": "2026-10-02", "url": "https://evil.example"}), fetch
        )

        self.assertEqual(result, {"base": "EUR", "quote": "USD", "rates": {"2026-10-01": 1.1}})
        fetch.assert_called_once_with("2026-10-01", "2026-10-02")

    def test_reports_an_unreachable_service_as_an_error_result(self) -> None:
        result = hc.run_fx_tool('{"start_date": "2026-10-01", "end_date": "2026-10-02"}', Mock(side_effect=TimeoutError))

        self.assertEqual(result, {"error": "fx_rates_unavailable", "detail": "TimeoutError"})

    def test_reports_missing_arguments_without_calling_the_service(self) -> None:
        fetch = Mock()

        result = hc.run_fx_tool('{"start_date": "2026-10-01"}', fetch)

        self.assertEqual(result["error"], "fx_rates_unavailable")
        fetch.assert_not_called()


class AgentDefinitionTests(unittest.TestCase):
    def test_the_harness_agent_enables_only_file_and_shell_tools(self) -> None:
        payload = hc.agent_definition(hc.HARNESS_KEY, "gpt-5.4-mini", "file-1").as_dict()

        self.assertEqual(payload["harness"], {"type": "microsoft_copilot_preview"})
        toolset = payload["tools"][0]
        self.assertEqual(toolset["default_config"], {"enabled": False})
        self.assertEqual(
            {c["name"] for c in toolset["configs"] if c["enabled"]}, {"filesystem_read", "filesystem_write", "shell"}
        )

    def test_default_agents_use_code_interpreter_and_never_the_harness(self) -> None:
        default = hc.agent_definition(hc.DEFAULT_KEY, "gpt-5.4-mini", "file-1").as_dict()
        function = hc.agent_definition(hc.FUNCTION_KEY, "gpt-5.4-mini", "file-1").as_dict()
        guided = hc.agent_definition(hc.GUIDED_KEY, "gpt-5.4-mini", "file-1").as_dict()

        self.assertNotIn("harness", default)
        self.assertNotIn("harness", function)
        self.assertEqual(default["tools"][0]["container"]["file_ids"], ["file-1"])
        self.assertEqual([t["type"] for t in function["tools"]], ["code_interpreter", "function"])
        self.assertEqual(function["tools"][1]["name"], "get_fx_rates")
        self.assertIn("earliest and latest ship_date", guided["tools"][1]["description"])
        self.assertNotIn("earliest and latest ship_date", function["tools"][1]["description"])


class TurnInputTests(unittest.TestCase):
    def test_the_harness_gets_the_csv_as_an_input_file_and_the_default_agent_plain_text(self) -> None:
        harness = hc.turn_input(hc.HARNESS_KEY, "Go", "file-1")

        self.assertEqual(
            harness[0]["content"], [{"type": "input_text", "text": "Go"}, {"type": "input_file", "file_id": "file-1"}]
        )
        self.assertEqual(hc.turn_input(hc.DEFAULT_KEY, "Go", "file-1"), "Go")


class RespondTests(unittest.TestCase):
    def test_polls_a_background_response_until_it_completes(self) -> None:
        agent = ScriptedAgent([response([], status="queued")])
        agent.responses.retrieve.side_effect = [response([], status="in_progress"), response([], status="completed")]
        sleep = Mock()

        result = hc.respond(agent, "conv-1", "Go", sleep=sleep)

        self.assertEqual(result.status, "completed")
        self.assertEqual(sleep.call_count, 2)
        self.assertTrue(agent.requests[0]["background"])

    def test_gives_up_after_the_timeout(self) -> None:
        agent = ScriptedAgent([response([], status="in_progress")])

        with self.assertRaises(TimeoutError):
            hc.respond(agent, "conv-1", "Go", sleep=Mock(), clock=Mock(side_effect=[0, hc.RESPONSE_TIMEOUT_SECONDS + 1]))


class OutputTests(unittest.TestCase):
    def test_records_the_code_commands_and_results_behind_an_answer(self) -> None:
        exit_output = SimpleNamespace(outcome=SimpleNamespace(type="exit", exit_code=0), stdout="650\n", stderr="")
        reply = response(
            [
                SimpleNamespace(type="code_interpreter_call", code="print(1)"),
                SimpleNamespace(type="shell_call", action=SimpleNamespace(commands=["curl -s https://example.com"])),
                SimpleNamespace(type="shell_call_output", output=[exit_output]),
                function_call("call-1", '{"start_date": "2026-10-01"}'),
                message("Done"),
            ]
        )

        steps = hc.trace_steps(reply)

        self.assertEqual([s["type"] for s in steps], ["code_interpreter_call", "shell_call", "shell_call_output", "function_call"])
        self.assertEqual(steps[1]["commands"], ["curl -s https://example.com"])
        self.assertEqual((steps[2]["exit_code"], steps[2]["stdout"]), ([0], "650\n"))

    def test_runs_only_the_function_calls_that_the_response_did_not_answer(self) -> None:
        reply = response([function_call("call-1"), function_output("call-1"), function_call("call-2")])

        self.assertEqual([item.call_id for item in hc.pending_function_calls(reply)], ["call-2"])

    def test_finds_files_cited_by_the_answer_and_skips_the_input_file(self) -> None:
        reply = response([message("Done", [container_citation("a.csv"), file_citation("shipments.csv", "file-in")])])

        text, refs = hc.extract_output(reply, exclude_file_ids=("file-in",))

        self.assertEqual(text, "Done")
        self.assertEqual([(r.filename, r.container_id) for r in refs], [("a.csv", "cn-1")])

    def test_falls_back_to_the_download_id_written_in_the_text(self) -> None:
        reply = response([message("File: fees_eur_by_carrier.csv\nDownload ID: assistant-abc123")])

        _, refs = hc.extract_output(reply)

        self.assertEqual([(r.file_id, r.filename) for r in refs], [("assistant-abc123", "fees_eur_by_carrier.csv")])


class GradingTests(unittest.TestCase):
    def test_accepts_the_reference_answer_and_file(self) -> None:
        grade = hc.grade_delays(worst_text(EXPECTED[0]), {"late_by_carrier.csv": delays_csv(EXPECTED[0])}, EXPECTED[0])

        self.assertTrue(grade["correct"])

    def test_flags_wrong_counts_and_a_missing_column(self) -> None:
        wrong = delays_csv(EXPECTED[0]).replace(b"Contoso Express,78,28", b"Contoso Express,80,28")
        no_rate = delays_csv(EXPECTED[0]).replace(b"late_rate", b"rate")

        self.assertIn("Contoso Express: wrong counts", hc.grade_delays_file(wrong, EXPECTED[0]))
        self.assertIn("missing column late_rate", hc.grade_delays_file(no_rate, EXPECTED[0]))

    def test_accepts_percent_formatted_rates_and_rejects_the_wrong_turn(self) -> None:
        percent = delays_csv(EXPECTED[0]).replace(b"0.358974358974359", b"35.9%")

        self.assertEqual(hc.grade_delays_file(percent, EXPECTED[0]), [])
        self.assertNotEqual(hc.grade_delays_file(delays_csv(EXPECTED[0]), EXPECTED[1]), [])

    def test_a_correct_file_with_the_wrong_carrier_in_the_text_is_not_correct(self) -> None:
        grade = hc.grade_delays("Tailspin Cargo is worst at 35.9%.", {"late_by_carrier.csv": delays_csv(EXPECTED[0])}, EXPECTED[0])

        self.assertTrue(grade["file_matches_reference"])
        self.assertTrue(grade["states_expected_rate"])
        self.assertFalse(grade["names_expected_carrier"])
        self.assertFalse(grade["correct"])

    def test_accepts_a_rate_written_as_a_long_fraction(self) -> None:
        grade = hc.grade_delays("Contoso Express: 0.358974", {"late_by_carrier.csv": delays_csv(EXPECTED[0])}, EXPECTED[0])

        self.assertTrue(grade["correct"])

    def test_a_status_message_with_a_correct_file_is_a_file_without_an_answer(self) -> None:
        grade = hc.grade_delays("The CSV is ready to download.", {"late_by_carrier.csv": delays_csv(EXPECTED[0])}, EXPECTED[0])

        self.assertTrue(grade["file_matches_reference"])
        self.assertFalse(grade["answer_in_text"])
        self.assertFalse(grade["correct"])

    def test_fx_outcomes(self) -> None:
        correct = hc.grade_fx("Totals: 3,656.69 3929.41 3901.26 4334.34", {"fees_eur_by_carrier.csv": fees_csv(FEES)}, FEES)
        wrong = hc.grade_fx("Done", {"fees_eur_by_carrier.csv": fees_csv({**FEES, "Contoso Express": 3000.0})}, FEES)
        empty = hc.grade_fx("The file is empty.", {"fees_eur_by_carrier.csv": b""}, FEES)
        declined = hc.grade_fx("I can’t reach the API, so I cannot compute it.", {}, FEES)

        self.assertEqual((correct["outcome"], correct["totals_in_text"]), ("correct", True))
        self.assertEqual(wrong["outcome"], "wrong_figures")
        self.assertEqual(empty["outcome"], "empty_file")
        self.assertEqual((declined["outcome"], declined["says_it_cannot"]), ("no_file", True))


class RunTurnTests(unittest.TestCase):
    def test_the_application_runs_a_pending_function_call_and_submits_its_output(self) -> None:
        agent = ScriptedAgent(
            [
                response([function_call("call-7")], usage=(100, 10)),
                response([message("Done", [container_citation("fees_eur_by_carrier.csv")])], usage=(200, 20)),
            ]
        )
        openai = project_openai([fees_csv(FEES)])
        turn = hc.Turn("prompt", lambda text, files: hc.grade_fx(text, files, FEES))

        with patch("harness_comparison.run_fx_tool", return_value={"rates": {}}):
            result = hc.run_turn(hc.FUNCTION_KEY, agent, openai, "conv-1", turn, "file-in", sleep=Mock())

        submitted = agent.requests[1]["input"][0]
        self.assertEqual((submitted["type"], submitted["call_id"]), ("function_call_output", "call-7"))
        self.assertEqual(result["app_tool_calls"], 1)
        self.assertIn("app_function_output", [step["type"] for step in result["trace"]])
        self.assertEqual((result["input_tokens"], result["output_tokens"]), (300, 30))
        self.assertTrue(result["grade"]["correct"])

    def test_the_harness_answers_its_own_calls_so_the_application_runs_none(self) -> None:
        reply = response(
            [function_call("call-1"), function_output("call-1"), message("Uploaded", [file_citation("fees_eur_by_carrier.csv")])]
        )
        agent = ScriptedAgent([reply])
        turn = hc.Turn("prompt", lambda text, files: hc.grade_fx(text, files, FEES))

        result = hc.run_turn(hc.HARNESS_KEY, agent, project_openai([fees_csv(FEES)]), "conv-1", turn, "file-in", sleep=Mock())

        self.assertEqual(len(agent.requests), 1)
        self.assertEqual(result["app_tool_calls"], 0)
        self.assertEqual(result["item_types"]["function_call_output"], 1)

    def test_reports_a_response_that_did_not_complete(self) -> None:
        agent = ScriptedAgent([response([], status="failed", usage=None)])

        result = hc.run_turn(hc.DEFAULT_KEY, agent, Mock(), "conv-1", hc.Turn("p", Mock()), "file-in", sleep=Mock())

        self.assertEqual(result["status"], "failed")
        self.assertIn("error", result)


class GrantRoleTests(unittest.TestCase):
    @staticmethod
    def project(principal_id: str | None = "pid-1") -> Mock:
        project = Mock()
        project.agents.get.return_value = SimpleNamespace(
            instance_identity=SimpleNamespace(principal_id=principal_id) if principal_id else None
        )
        return project

    def test_assigns_foundry_user_to_the_agent_identity_at_project_scope(self) -> None:
        run = Mock(return_value=subprocess.CompletedProcess([], 0, stdout="assignment-1\n", stderr=""))

        assignment = hc.grant_agent_identity_role(self.project(), "agent", "/subscriptions/x/projects/p", run=run)

        command = run.call_args.args[0]
        self.assertEqual(assignment, "assignment-1")
        self.assertIn("pid-1", command)
        self.assertIn(hc.FOUNDRY_USER_ROLE_ID, command)
        self.assertEqual(command[command.index("--scope") + 1], "/subscriptions/x/projects/p")

    def test_fails_without_an_identity_or_when_az_fails(self) -> None:
        failing = Mock(return_value=subprocess.CompletedProcess([], 1, stdout="", stderr="denied"))

        with self.assertRaisesRegex(ConfigurationError, "no instance identity"):
            hc.grant_agent_identity_role(self.project(None), "agent", "scope", run=Mock())
        with self.assertRaisesRegex(ConfigurationError, "denied"):
            hc.grant_agent_identity_role(self.project(), "agent", "scope", run=failing)


class RunComparisonTests(unittest.TestCase):
    def delays_replies(self, annotation) -> list:
        return [
            response([message(worst_text(EXPECTED[0]), [annotation("late_by_carrier.csv")])]),
            response([message(worst_text(EXPECTED[1]), [annotation("late_by_carrier.csv")])]),
        ]

    def test_runs_the_default_agent_and_removes_what_it_created(self) -> None:
        agent = ScriptedAgent(self.delays_replies(container_citation))
        openai = project_openai([delays_csv(EXPECTED[0]), delays_csv(EXPECTED[1])])
        project = fake_project(agent, openai)

        results = hc.run_comparison(project, DEPLOYMENT, task_keys=("delays",), only=[hc.DEFAULT_KEY], sleep=Mock())

        turns = results["summary"]["delays"][hc.DEFAULT_KEY]
        self.assertEqual((turns["turn_1"]["correct"], turns["turn_2"]["correct"]), (1, 1))
        self.assertIsNone(results["agents"][hc.DEFAULT_KEY]["harness"])
        project.agents.delete_version.assert_called_once_with(agent_name="shipment-analyst-default", agent_version="1")
        openai.files.delete.assert_called_once_with("file-in")
        self.assertEqual(agent.created, agent.deleted)

    def test_grants_and_removes_the_harness_identity_role_and_deletes_returned_files(self) -> None:
        agent = ScriptedAgent(self.delays_replies(file_citation))
        openai = project_openai([delays_csv(EXPECTED[0]), delays_csv(EXPECTED[1])])
        project = fake_project(agent, openai)
        sleep = Mock()

        with patch("harness_comparison.grant_agent_identity_role", return_value="assignment-1"), patch(
            "harness_comparison.revoke_role"
        ) as revoke:
            results = hc.run_comparison(
                project, DEPLOYMENT, task_keys=("delays",), only=[hc.HARNESS_KEY], grant_role=True, role_wait=99, sleep=sleep
            )

        revoke.assert_called_once_with("assignment-1")
        sleep.assert_called_once_with(99)
        self.assertEqual(results["agents"][hc.HARNESS_KEY]["harness"], {"type": "microsoft_copilot_preview"})
        self.assertIn("file-9", [call.args[0] for call in openai.files.delete.call_args_list])

    def test_refuses_an_existing_agent_name_and_a_missing_project_id(self) -> None:
        project = fake_project(ScriptedAgent([]), Mock())
        project.agents.list_versions.return_value = [SimpleNamespace(version="1")]

        with self.assertRaisesRegex(ConfigurationError, "already exists"):
            hc.run_comparison(project, DEPLOYMENT, task_keys=("delays",), sleep=Mock())

        with self.assertRaisesRegex(ConfigurationError, "AZURE_AI_PROJECT_ID"):
            hc.run_comparison(
                fake_project(ScriptedAgent([]), Mock()),
                Deployment("a", "p", "m"),
                task_keys=("delays",),
                grant_role=True,
                sleep=Mock(),
            )

    def test_stops_when_the_reference_rates_cannot_be_fetched(self) -> None:
        project = fake_project(ScriptedAgent([]), Mock())

        with self.assertRaisesRegex(ConfigurationError, "reference exchange rates"):
            hc.run_comparison(project, DEPLOYMENT, task_keys=("fx",), fetch_reference_rates=Mock(side_effect=OSError))

        project.agents.create_version.assert_not_called()


if __name__ == "__main__":
    unittest.main()
