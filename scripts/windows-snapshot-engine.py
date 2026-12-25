#!/usr/bin/env python3
"""Stands in for agent-profiles.exe when the tray is rendered to PNG in CI
(AGENT_PROFILES_ENGINE): prints sample JSON and touches no real account."""
import json
import sys
from datetime import datetime, timedelta, timezone

now = datetime.now(timezone.utc)


def at(**delta):
    return (now + timedelta(**delta)).strftime("%Y-%m-%dT%H:%M:%SZ")


def window(used, seconds, **until):
    return {"usedPercent": used, "resetsAt": at(**until), "windowSeconds": seconds}


def amount(dollars, tokens):
    return {"dollars": dollars, "tokens": tokens}


def period(claude, codex):
    return {"total": amount(claude + codex, 600_000), "claude": amount(claude, 415_400),
            "codex": amount(codex, 182_700), "models": []}


account = {"id": "6f6b1c0e-0000-4000-8000-000000000001", "name": "demo", "email": "demo@example.com", "active": True}
providers = [("gemini", "Gemini", "#4285F4"), ("antigravity", "Antigravity", "#34A853"),
             ("cursor", "Cursor", "#F25C19"), ("copilot", "GitHub Copilot", "#8957E5")]
command = [word for word in sys.argv[1:] if not word.startswith("--")]

if command == ["list"]:
    answer = {"claude": [], "claudeCode": [{"name": None, "active": True}], "codex": []}
elif command == ["status"]:
    answer = {"claude": {"profile": None, "sharedHistory": False, "sharedHistoryState": "unknown"}}
elif command[:1] == ["usage"]:
    claude = {"session": window(42, 18_000, hours=2), "weekly": window(18, 604_800, days=4),
              "scoped": [{**window(3, 604_800, days=5, hours=23), "name": "Fable"}], "extraUsage": None, "asOf": at()}
    answer = {"claude": [{"name": "", "active": True, "usage": claude}],
              "codex": {"account": None, "plan": "pro", "session": window(28, 18_000, hours=2),
                        "weekly": window(46, 604_800, days=3), "additional": [], "fetchedAt": at()},
              "codexAccounts": []}
elif command == ["providers"]:
    answer = [{"id": key, "name": name, "brandHex": color, "signedIn": False} for key, name, color in providers]
elif command[:1] == ["providers"]:
    answer = []
elif command == ["cost"]:
    answer = {"today": period(0.46, 0.13), "yesterday": period(0.46, 0.17), "last30Days": period(48.2, 9.7),
              "unpricedModels": [], "days": []}
else:
    print(json.dumps({"error": "not in the sample"}))
    sys.exit(1)
print(json.dumps(answer))
