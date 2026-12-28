import re
import textwrap
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class SourceRuleTests(unittest.TestCase):
    def test_swift_never_silences_isolation(self):
        sources = [path for package in ("Core", "Gateway", "iOS") for path in (ROOT / package).rglob("*.swift")
                   if ".build" not in path.parts]
        self.assertTrue(sources)
        silenced = [str(path.relative_to(ROOT)) for path in sources
                    if re.search(r"@unchecked\s+Sendable|nonisolated\(unsafe\)", path.read_text(encoding="utf-8"))]
        self.assertEqual(silenced, [])

    def test_the_evals_paste_what_the_app_copies(self):
        model = (ROOT / "iOS/App/Model.swift").read_text(encoding="utf-8")
        copied = re.search(r'func copySetup\(\).*?UIPasteboard\.general\.string = """\n(.*?)\n\s*"""', model, re.DOTALL)
        prompt = (ROOT / "evals/prompt.md").read_text(encoding="utf-8")
        address, token = re.search(r"lykta setup (\S+) (\S+)", prompt).groups()
        setup = textwrap.dedent(copied.group(1)).replace("\\\\", "\\")
        for name, value in {"script": f"{address}/skill/scripts/lykta", "url": address, "credentials.agentToken": token}.items():
            setup = setup.replace(f"\\({name})", value)
        self.assertEqual(prompt, f"{setup}\n\n{{{{ instruction }}}}\n")


if __name__ == "__main__":
    unittest.main()
