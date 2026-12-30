import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
CLI = REPO / "ui-map" / "scripts" / "ui_map.py"


class UiMapCliTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="ui-map-test-")
        self.addCleanup(self.temp.cleanup)
        self.env = os.environ.copy()
        self.env["COPILOT_UI_MAP_DB"] = str(Path(self.temp.name) / "test.db")
        self.app = "test-app"
        self.run_cli("app", "--app-id", self.app, "--name", "Test app")
        for node_id in ("home", "menu", "target"):
            self.run_cli("node", "--app-id", self.app, "--node-id", node_id,
                         "--label", node_id.title(), "--signature", json.dumps({"anchor": node_id}))

    def run_cli(self, *args, expected=0):
        result = subprocess.run(
            [sys.executable, str(CLI), *args],
            env=self.env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, expected, result.stderr)
        return json.loads(result.stdout) if result.stdout else None

    def add_edge(self, source, target, action_type, action, when="{}"):
        return self.run_cli("edge", "--app-id", self.app, "--source", source,
                            "--target", target, "--action-type", action_type,
                            "--action", json.dumps(action), "--when", when)

    def result(self, edge_id, outcome, elapsed_ms):
        return self.run_cli("result", "--edge-id", str(edge_id), "--outcome", outcome,
                            "--elapsed-ms", str(elapsed_ms), "--tool-calls", "1")

    def plan(self, context="{}"):
        return self.run_cli("plan", "--app-id", self.app, "--from", "home", "--to", "target",
                            "--context", context)

    def test_json_arguments_can_come_from_a_file(self):
        source = Path(self.temp.name) / "signature.json"
        source.write_text('{"window": "Two words", "tab": "it\'s"}', encoding="utf-8-sig")
        self.run_cli("node", "--app-id", self.app, "--node-id", "from-file",
                     "--label", "From file", "--signature", "@" + str(source))
        missing = "@" + str(source) + ".missing"
        self.run_cli("node", "--app-id", self.app, "--node-id", "no-file",
                     "--label", "No file", "--signature", missing, expected=2)

    def test_selects_faster_verified_route_and_ignores_unverified_edges(self):
        first = self.add_edge("home", "menu", "menu", {"control": "Settings"})["edge_id"]
        second = self.add_edge("menu", "target", "uia", {"control": "Network"})["edge_id"]
        shortcut = self.add_edge("home", "target", "shortcut", {"keys": "Ctrl+N"})["edge_id"]
        for edge_id in (first, second):
            self.result(edge_id, "success", 3000)

        route = self.plan()["route"]
        self.assertEqual([edge["action_type"] for edge in route], ["menu", "uia"])

        self.result(shortcut, "success", 100)
        route = self.plan()["route"]
        self.assertEqual(len(route), 1)
        self.assertEqual(route[0]["action_type"], "shortcut")

    def test_context_guard_excludes_shortcut_outside_its_scope(self):
        first = self.add_edge("home", "menu", "menu", {"control": "Settings"})["edge_id"]
        second = self.add_edge("menu", "target", "uia", {"control": "Network"})["edge_id"]
        shortcut = self.add_edge("home", "target", "shortcut", {"keys": "Ctrl+N"},
                                 '{"focus":"app"}')
        for edge_id in (first, second):
            self.result(edge_id, "success", 2500)
        self.result(shortcut["edge_id"], "success", 100)

        route = self.plan('{"focus":"editor"}')
        self.assertEqual([edge["action_type"] for edge in route["route"]], ["menu", "uia"])

        route = self.plan('{"focus":"app"}')
        self.assertEqual(route["route"][0]["action_type"], "shortcut")

    def test_failures_raise_expected_cost_and_can_change_route(self):
        first = self.add_edge("home", "menu", "menu", {"control": "Settings"})["edge_id"]
        second = self.add_edge("menu", "target", "uia", {"control": "Network"})["edge_id"]
        shortcut = self.add_edge("home", "target", "shortcut", {"keys": "Ctrl+N"})["edge_id"]
        for edge_id in (first, second):
            self.result(edge_id, "success", 800)
        self.result(shortcut, "success", 100)
        self.assertEqual(self.plan()["route"][0]["action_type"], "shortcut")

        for _ in range(8):
            self.result(shortcut, "failure", 200)
        self.assertEqual([edge["action_type"] for edge in self.plan()["route"]], ["menu", "uia"])

    def test_export_does_not_replace_existing_file_without_force(self):
        output = Path(self.temp.name) / "existing.json"
        output.write_text("keep", encoding="utf-8")
        self.run_cli("export", "--app-id", self.app, "--output", str(output), expected=2)
        self.assertEqual(output.read_text(encoding="utf-8"), "keep")

        replaced = self.run_cli("export", "--app-id", self.app, "--output", str(output), "--force")
        self.assertTrue(replaced["ok"])
        self.assertNotEqual(output.read_text(encoding="utf-8"), "keep")

    def test_export_import_requires_local_verification(self):
        edge_id = self.add_edge("home", "target", "shortcut", {"keys": "Ctrl+N"})["edge_id"]
        self.result(edge_id, "success", 250)
        export_path = Path(self.temp.name) / "portable-map.json"
        exported = self.run_cli("export", "--app-id", self.app, "--output", str(export_path))
        self.assertFalse(exported["outcomes_exported"])

        target_env = self.env.copy()
        target_env["COPILOT_UI_MAP_DB"] = str(Path(self.temp.name) / "imported.db")
        imported = subprocess.run(
            [sys.executable, str(CLI), "import", "--input", str(export_path)],
            env=target_env, capture_output=True, text=True, check=False,
        )
        self.assertEqual(imported.returncode, 0, imported.stderr)
        self.assertFalse(json.loads(imported.stdout)["outcomes_imported"])

        default_plan = subprocess.run(
            [sys.executable, str(CLI), "plan", "--app-id", self.app, "--from", "home", "--to", "target"],
            env=target_env, capture_output=True, text=True, check=False,
        )
        self.assertIsNone(json.loads(default_plan.stdout)["route"])

        candidate_plan = subprocess.run(
            [sys.executable, str(CLI), "plan", "--app-id", self.app, "--from", "home", "--to", "target",
             "--include-unverified"],
            env=target_env, capture_output=True, text=True, check=False,
        )
        candidate = json.loads(candidate_plan.stdout)["route"][0]
        self.assertFalse(candidate["verified"])
        self.assertIsNone(candidate["average_tool_calls"])

        observed = subprocess.run(
            [sys.executable, str(CLI), "result", "--edge-id", str(candidate["edge_id"]),
             "--outcome", "success", "--elapsed-ms", "250", "--tool-calls", "1"],
            env=target_env, capture_output=True, text=True, check=False,
        )
        self.assertEqual(observed.returncode, 0, observed.stderr)
        verified_plan = subprocess.run(
            [sys.executable, str(CLI), "plan", "--app-id", self.app, "--from", "home", "--to", "target"],
            env=target_env, capture_output=True, text=True, check=False,
        )
        self.assertTrue(json.loads(verified_plan.stdout)["route"][0]["verified"])

    def test_failure_only_edge_is_not_planned(self):
        edge_id = self.add_edge("home", "target", "shortcut", {"keys": "Ctrl+N"})["edge_id"]
        self.result(edge_id, "failure", 300)

        result = self.plan()
        self.assertIsNone(result["route"])
        self.assertTrue(result["needs_exploration"])

    def test_unknown_route_requests_exploration(self):
        result = self.plan()
        self.assertIsNone(result["route"])
        self.assertTrue(result["needs_exploration"])

    def test_list_shows_apps_then_one_apps_screens(self):
        self.add_edge("home", "target", "shortcut", {"keys": "Ctrl+N"})

        apps = self.run_cli("list")["apps"]
        self.assertEqual([(a["app_id"], a["nodes"], a["edges"]) for a in apps], [(self.app, 3, 1)])

        nodes = self.run_cli("list", "--app-id", self.app)["nodes"]
        self.assertEqual([n["node_id"] for n in nodes], ["home", "menu", "target"])
        self.assertEqual(nodes[0]["signature"], {"anchor": "home"})

    def test_list_of_an_unknown_app_is_empty(self):
        self.assertEqual(self.run_cli("list", "--app-id", "no.such.app")["nodes"], [])

    def test_rejects_non_object_context(self):
        result = subprocess.run(
            [sys.executable, str(CLI), "plan", "--app-id", self.app, "--from", "home",
             "--to", "target", "--context", "[]"],
            env=self.env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("--context must be a JSON object", result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
