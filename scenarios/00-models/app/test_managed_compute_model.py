import json
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import managed_compute_model as mc
from chat_completions import ConfigurationError

ENABLED_VALUES = {
    "FOUNDRY_SCENARIO_LANE_ID": "00a-foundry-core",
    "AZURE_AI_ACCOUNT_NAME": "aicore123",
    "AZURE_AI_MODEL_DEPLOYMENT_NAME": "gpt-4.1-mini",
    "AZURE_MANAGED_COMPUTE_ENABLED": "true",
    "AZURE_MANAGED_COMPUTE_DEPLOYMENT_NAME": "qwen3-32b",
    "AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE": "H100_80GB",
    "AZURE_MANAGED_COMPUTE_INSTANCE_COUNT": "1",
}


def azd_result(values, returncode=0, stderr=""):
    return SimpleNamespace(returncode=returncode, stdout=json.dumps(values), stderr=stderr)


def completion(content, finish_reason="stop", usage=True):
    return SimpleNamespace(
        choices=[SimpleNamespace(message=SimpleNamespace(content=content), finish_reason=finish_reason)],
        usage=SimpleNamespace(prompt_tokens=7, completion_tokens=5) if usage else None,
    )


class LoadManagedComputeTests(unittest.TestCase):
    def load(self, values, **kwargs):
        with patch.object(mc.subprocess, "run", return_value=azd_result(values, **kwargs)):
            return mc.load_managed_compute("env")

    def test_reads_enabled_profile(self):
        deployment = self.load(ENABLED_VALUES)
        self.assertEqual(deployment.deployment_name, "qwen3-32b")
        self.assertEqual(deployment.accelerator_type, "H100_80GB")
        self.assertEqual(deployment.base_url, "https://aicore123.services.ai.azure.com/openai/v1/")

    def test_rejects_disabled_profile(self):
        values = {**ENABLED_VALUES, "AZURE_MANAGED_COMPUTE_ENABLED": "false"}
        with self.assertRaisesRegex(ConfigurationError, "not enabled"):
            self.load(values)

    def test_rejects_other_lane(self):
        with self.assertRaisesRegex(ConfigurationError, "not bound to lane 00a"):
            self.load({**ENABLED_VALUES, "FOUNDRY_SCENARIO_LANE_ID": "00c-foundry-core"})

    def test_rejects_unknown_accelerator(self):
        with self.assertRaisesRegex(ConfigurationError, "ACCELERATOR_TYPE"):
            self.load({**ENABLED_VALUES, "AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE": "V100"})

    def test_accepts_documented_accelerator_families_only(self):
        for family in ("H200_141GB", "MI300_192GB"):
            with self.subTest(family=family):
                values = {**ENABLED_VALUES, "AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE": family}
                self.assertEqual(self.load(values).accelerator_type, family)
        with self.assertRaisesRegex(ConfigurationError, "ACCELERATOR_TYPE"):
            self.load({**ENABLED_VALUES, "AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE": "MI_300_192GB"})

    def test_reports_azd_failure(self):
        with self.assertRaisesRegex(ConfigurationError, "Unable to read azd"):
            self.load({}, returncode=1, stderr="missing")


class CompleteTimedTests(unittest.TestCase):
    def client(self, response):
        client = Mock()
        client.chat.completions.create.return_value = response
        return client

    def test_strips_reasoning_block_and_reports_usage(self):
        client = self.client(completion("<think>plan</think>\nHello"))
        result = mc.complete_timed(client, "qwen3-32b", " hi ", 64)
        self.assertEqual(result["text"], "Hello")
        self.assertEqual(result["prompt_tokens"], 7)
        kwargs = client.chat.completions.create.call_args.kwargs
        self.assertEqual(kwargs["model"], "qwen3-32b")
        self.assertEqual(kwargs["max_tokens"], 64)
        self.assertEqual(kwargs["messages"], [{"role": "user", "content": "hi"}])

    def test_missing_usage_is_none_not_zero(self):
        result = mc.complete_timed(self.client(completion("ok", usage=False)), "m", "p", 8)
        self.assertIsNone(result["prompt_tokens"])

    def test_empty_answer_after_length_stop_suggests_more_tokens(self):
        client = self.client(completion("<think>long</think>", finish_reason="length"))
        with self.assertRaisesRegex(RuntimeError, "Increase --max-tokens"):
            mc.complete_timed(client, "qwen3-32b", "p", 8)

    def test_rejects_blank_prompt(self):
        with self.assertRaises(ConfigurationError):
            mc.complete_timed(Mock(), "m", "  ", 8)

    def test_no_choices_is_an_error(self):
        with self.assertRaisesRegex(RuntimeError, "no completion choices"):
            mc.complete_timed(self.client(SimpleNamespace(choices=[], usage=None)), "m", "p", 8)


class RunAndMainTests(unittest.TestCase):
    deployment = mc.ManagedComputeDeployment("aicore123", "qwen3-32b", "A100_80GB", 1, "gpt-4.1-mini")

    def test_compare_calls_both_deployments_with_same_client(self):
        client = Mock()
        client.chat.completions.create.return_value = completion("ok")
        results = mc.run(self.deployment, client, "p", 16, compare=True)
        self.assertEqual([r["deployment"] for r in results], ["qwen3-32b", "gpt-4.1-mini"])

    def test_single_target_by_default(self):
        client = Mock()
        client.chat.completions.create.return_value = completion("ok")
        self.assertEqual(len(mc.run(self.deployment, client, "p", 16, compare=False)), 1)

    def test_main_returns_configuration_error_code(self):
        with patch.object(mc, "load_managed_compute", side_effect=ConfigurationError("x")):
            self.assertEqual(mc.main(["--environment", "env"]), 2)

    def test_main_prints_json_without_prompt_echo(self):
        client = Mock()
        client.chat.completions.create.return_value = completion("ok")
        with (
            patch.object(mc, "load_managed_compute", return_value=self.deployment),
            patch.object(mc, "create_openai_client", return_value=client) as create,
            patch("builtins.print") as printed,
        ):
            self.assertEqual(mc.main(["--environment", "env", "--json", "secret prompt"]), 0)
        create.assert_called_once_with(self.deployment.base_url, mc.TOKEN_SCOPE)
        self.assertNotIn("secret prompt", printed.call_args.args[0])

    def test_format_report_names_accelerator(self):
        report = mc.format_report(self.deployment, [{
            "deployment": "qwen3-32b", "latency_seconds": 1.2, "prompt_tokens": 3,
            "completion_tokens": 4, "finish_reason": "stop", "text": "ok",
        }])
        self.assertIn("A100_80GB", report)


if __name__ == "__main__":
    unittest.main()
