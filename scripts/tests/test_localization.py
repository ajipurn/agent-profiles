"""Catch missing translations and printf argument mismatches before packaging."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
RESOURCES = ROOT / "Sources/AgentLocalization/Resources"
QUOTED = r'"(?:[^"\\]|\\.)*"'
ENTRY = re.compile(rf'({QUOTED})\s*=\s*({QUOTED})\s*;')
FORMAT = re.compile(r'%(?:(\d+)\$)?[-+ #0]*(?:\d+)?(?:\.\d+)?(hh|ll|[hljztL])?([@diuoxXfFeEgGaAcCsSp])')


def catalog(language):
    text = (RESOURCES / f"{language}.lproj/Localizable.strings").read_text()
    entries = [(json.loads(key), json.loads(value)) for key, value in ENTRY.findall(text)]
    if len(dict(entries)) != len(entries):
        raise ValueError(f"Duplicate {language} localization keys")
    return dict(entries)


def signature(value):
    arguments = []
    for index, match in enumerate(FORMAT.finditer(value.replace("%%", "")), 1):
        position, length, kind = match.groups()
        arguments.append((int(position or index), (length or "") + kind))
    return sorted(arguments)


class LocalizationTests(unittest.TestCase):
    def test_catalogs_match_and_are_not_empty(self):
        english, hebrew = catalog("en"), catalog("he")
        self.assertGreater(len(english), 100)
        self.assertEqual(english.keys(), hebrew.keys())
        for key, value in hebrew.items():
            with self.subTest(key=key):
                self.assertTrue(value.strip())
                self.assertEqual(english[key], key)
                self.assertEqual(signature(key), signature(value))

    def test_static_source_keys_are_translated(self):
        english = catalog("en")
        pattern = re.compile(rf'\bL10n\.tr\(\s*({QUOTED})')
        for path in (ROOT / "Sources").rglob("*.swift"):
            for match in pattern.finditer(path.read_text()):
                raw_key = match.group(1)
                with self.subTest(path=str(path.relative_to(ROOT)), key=raw_key):
                    self.assertNotIn(r"\(", raw_key, "Use a printf placeholder for runtime values")
                    key = json.loads(raw_key)
                    self.assertIn(key, english)


if __name__ == "__main__":
    unittest.main()
