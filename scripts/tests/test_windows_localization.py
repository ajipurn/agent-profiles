"""Catch missing Hebrew text and placeholder mismatches in the Windows tray before packaging."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
TRAY = ROOT / "windows/AgentProfiles.Windows"
QUOTED = r'"(?:[^"\\]|\\.)*"'
ENTRY = re.compile(rf'\[({QUOTED})\]\s*=\s*({QUOTED})\s*,')
CALL = re.compile(rf'\bTr\(\s*({QUOTED})')
INTERPOLATED_CALL = re.compile(r'\bTr\(\s*\$@?"')
PLACEHOLDER = re.compile(r'\{(\d+)(?::([^}]*))?\}')
HEBREW = re.compile(r'[\u0590-\u05FF]')

# The engine (the Swift CLI) reports these titles in English. The tray looks
# them up by name when it draws them, so no Tr("...") call in the code names them.
ENGINE_TITLES = {
    "Credits", "Credits used", "Overage", "Overage charges", "Balance",
    "On-demand", "Team on-demand", "Included", "Requests",
}
# Brand and product names that read the same in Hebrew.
SAME_IN_HEBREW = {"Agent Profiles — {0}"}


def catalog():
    text = (TRAY / "HebrewStrings.cs").read_text(encoding="utf-8")
    entries = [(json.loads(key), json.loads(value)) for key, value in ENTRY.findall(text)]
    if len(dict(entries)) != len(entries):
        seen, repeated = set(), set()
        for key, _ in entries:
            (repeated if key in seen else seen).add(key)
        raise ValueError(f"Repeated Hebrew keys: {sorted(repeated)}")
    return dict(entries)


def sources():
    for path in sorted(TRAY.glob("*.cs")):
        if path.name != "HebrewStrings.cs":
            yield path, path.read_text(encoding="utf-8")


def code_keys():
    keys = {}
    for path, text in sources():
        for raw in CALL.findall(text):
            keys.setdefault(json.loads(raw), []).append(path.name)
    return keys


def signature(value):
    return sorted((int(index), spec) for index, spec in PLACEHOLDER.findall(value))


class WindowsLocalizationTests(unittest.TestCase):
    def test_catalog_has_no_repeated_keys(self):
        self.assertGreater(len(catalog()), 50)

    def test_every_sentence_in_the_code_is_translated(self):
        hebrew = catalog()
        for key, files in code_keys().items():
            with self.subTest(key=key, files=files):
                self.assertIn(key, hebrew)

    def test_catalog_has_no_stale_entries(self):
        used = set(code_keys()) | ENGINE_TITLES
        for key in catalog():
            with self.subTest(key=key):
                self.assertIn(key, used)

    def test_translations_are_not_empty_and_keep_their_placeholders(self):
        for key, value in catalog().items():
            with self.subTest(key=key):
                self.assertTrue(value.strip())
                self.assertEqual(signature(key), signature(value))
                if key not in SAME_IN_HEBREW:
                    self.assertRegex(value, HEBREW)

    def test_sentences_are_never_interpolated_into_the_key(self):
        # Tr($"…{name}…") would look up a different key for every name.
        for path, text in sources():
            with self.subTest(path=path.name):
                self.assertIsNone(INTERPOLATED_CALL.search(text))


if __name__ == "__main__":
    unittest.main()
