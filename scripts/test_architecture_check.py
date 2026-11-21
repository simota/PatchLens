"""合成したソースツリーで、check_architecture.py が各規則の違反を検出することを確認する。"""

from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import check_architecture
from check_architecture import check, cli_shared_sources, strip_comments_and_strings

PROJECT_YML = """\
targets:
  PatchLens:
    type: application
    sources:
      - path: PatchLens
  PatchLensVerifyCLI:
    type: tool
    sources:
      - path: PatchLens/Models
      - path: PatchLens/Services/Engine.swift
      - path: PatchLensVerifyCLI
    settings:
      base:
        PRODUCT_NAME: patchlens
schemes:
  PatchLens: {}
"""

CLEAN_TREE = {
    "project.yml": PROJECT_YML,
    "PatchLens/Models/Document.swift": "import Foundation\nstruct Document {}\n",
    "PatchLens/Services/Engine.swift": "import Foundation\nstruct Engine { func run() {} }\n",
    "PatchLens/Services/Layout.swift": "import Foundation\nenum BadgeLayout { static func rect() {} }\n",
    "PatchLens/Persistence/Store.swift": "import Foundation\nstruct Store { func load() {} }\n",
    "PatchLens/Views/MainView.swift": "import SwiftUI\nstruct MainView { let r = BadgeLayout.rect() }\n",
    "PatchLens/Canvas/Layer.swift": "import SwiftUI\nstruct Layer {}\n",
}


class ArchitectureCheckTests(unittest.TestCase):
    def run_check(self, overrides=None, known=None):
        tree = dict(CLEAN_TREE)
        tree.update(overrides or {})
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, text in tree.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")
            with patch.object(check_architecture, "KNOWN_VIEW_CALLS", known or {}):
                return check(root)

    def test_clean_tree_passes(self):
        self.assertEqual(self.run_check(), [])

    def test_model_importing_ui_framework_is_reported(self):
        problems = self.run_check({"PatchLens/Models/Document.swift": "import SwiftUI\nstruct Document {}\n"})
        self.assertTrue(any(p.startswith("R1:") and "imports SwiftUI" in p for p in problems), problems)

    def test_service_referencing_view_model_is_reported(self):
        problems = self.run_check(
            {"PatchLens/Persistence/Store.swift": "import Foundation\nstruct Store { var owner: ProjectViewModel? }\n"}
        )
        self.assertEqual([p[:3] for p in problems], ["R2:"], problems)

    def test_view_model_named_only_in_comment_or_string_is_ignored(self):
        text = 'import Foundation\n/// ProjectViewModel が呼ぶ。\nstruct Store { let note = "ProjectViewModel" } // ProjectViewModel\n'
        self.assertEqual(self.run_check({"PatchLens/Persistence/Store.swift": text}), [])

    def test_service_may_import_appkit_unless_shared_with_cli(self):
        self.assertEqual(
            self.run_check({"PatchLens/Persistence/Store.swift": "import AppKit\nstruct Store {}\n"}), []
        )
        problems = self.run_check({"PatchLens/Services/Engine.swift": "import AppKit\nstruct Engine {}\n"})
        self.assertEqual([p[:3] for p in problems], ["R3:"], problems)

    def test_missing_cli_source_is_reported(self):
        yml = PROJECT_YML.replace("PatchLens/Services/Engine.swift", "PatchLens/Services/Gone.swift")
        problems = self.run_check({"project.yml": yml})
        self.assertTrue(any("missing source: PatchLens/Services/Gone.swift" in p for p in problems), problems)

    def test_view_calling_service_or_store_is_reported(self):
        view = "import SwiftUI\nstruct MainView { func go() { Engine().run(); _ = Store().load() } }\n"
        problems = self.run_check({"PatchLens/Views/MainView.swift": view})
        self.assertEqual(len(problems), 2, problems)
        self.assertTrue(all(p.startswith("R4: PatchLens/Views/MainView.swift calls") for p in problems), problems)

    def test_type_used_only_as_annotation_is_not_a_call(self):
        view = "import SwiftUI\nstruct MainView { var engine: Engine? }\n"
        self.assertEqual(self.run_check({"PatchLens/Views/MainView.swift": view}), [])

    def test_known_calls_must_match_exactly(self):
        view = "import SwiftUI\nstruct MainView { func go() { Engine().run() } }\n"
        key = ("PatchLens/Views/MainView.swift", "Engine")
        self.assertEqual(self.run_check({"PatchLens/Views/MainView.swift": view}, known={key: 1}), [])
        grown = self.run_check({"PatchLens/Views/MainView.swift": view + view.replace("MainView", "Other")}, known={key: 1})
        self.assertTrue(any("(2, allowed 1)" in p for p in grown), grown)
        stale = self.run_check(known={key: 1})
        self.assertTrue(any("update KNOWN_VIEW_CALLS" in p for p in stale), stale)

    def test_cli_sources_are_read_from_project_yml(self):
        with tempfile.TemporaryDirectory() as directory:
            (Path(directory) / "project.yml").write_text(PROJECT_YML, encoding="utf-8")
            self.assertEqual(
                cli_shared_sources(Path(directory)), ["PatchLens/Models", "PatchLens/Services/Engine.swift"]
            )

    def test_strip_removes_comments_and_string_contents(self):
        stripped = strip_comments_and_strings('let a = "Engine()" // Engine()\n/* Engine() */ let b = 1\n')
        self.assertNotIn("Engine", stripped)
        self.assertIn("let b = 1", stripped)

    def test_repository_passes(self):
        root = Path(__file__).resolve().parent.parent
        self.assertEqual(check(root), [])


if __name__ == "__main__":
    unittest.main()
