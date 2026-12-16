#!/usr/bin/env python3
"""Tests for claude-hook.py: python3 agents/test_claude_hook.py"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HOOK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "claude-hook.py")


def run(command, tool="Bash", heavy=None):
    with tempfile.TemporaryDirectory() as cfg:
        if heavy is not None:
            with open(os.path.join(cfg, "heavy"), "w", encoding="utf-8") as f:
                f.write(heavy)
        env = dict(os.environ, RX_CONFIG_DIR=cfg)
        payload = json.dumps({"tool_name": tool, "tool_input": {"command": command}})
        out = subprocess.run(
            [sys.executable, HOOK], input=payload, capture_output=True, text=True, env=env, check=True
        ).stdout
    if not out:
        return "allow"
    return json.loads(out)["hookSpecificOutput"]["permissionDecision"]


class Hook(unittest.TestCase):
    def test_refuses_local_heavy(self):
        for cmd in [
            "pnpm test -- src/a.test.ts",
            "pnpm run test",
            "cd repo && pnpm vitest run src/a.test.ts",
            "npx tsc --noEmit",
            "pnpm turbo run typecheck --filter=web",
            "cargo test -p core",
            "FOO=1 cargo build",
            "cd packages/x && go test ./...",
            "bazel build //packages/rwhoami/...",
            "echo start; pnpm test",
        ]:
            with self.subTest(cmd=cmd):
                self.assertEqual(run(cmd), "deny")

    def test_allows_rx_and_opt_out(self):
        for cmd in [
            "rx -- pnpm test -- src/a.test.ts",
            "cd repo && rx -- pnpm vitest run src/a.test.ts",
            "rx --back -- pnpm run generate && git status",
            "rx -- 'pnpm build && pnpm test'",
            "RX_LOCAL=1 pnpm test",
            "RX_LOCAL=1 FOO=2 cargo test",
        ]:
            with self.subTest(cmd=cmd):
                self.assertEqual(run(cmd), "allow")

    def test_allows_unrelated_and_mentions(self):
        for cmd in [
            "ls -la",
            'git commit -m "fix the pnpm test flake"',
            "rg 'vitest' src",
            'echo "unbalanced',
            "",
        ]:
            with self.subTest(cmd=cmd):
                self.assertEqual(run(cmd), "allow")

    def test_other_tools_pass(self):
        self.assertEqual(run("pnpm test", tool="Read"), "allow")

    def test_heavy_file_replaces_defaults(self):
        heavy = "# mine\n\\bgo test\\b\n"
        self.assertEqual(run("go test ./...", heavy=heavy), "deny")
        self.assertEqual(run("pnpm test", heavy=heavy), "allow")
        self.assertEqual(run("rx -- go test ./...", heavy=heavy), "allow")

    def test_reason_names_the_fix(self):
        with tempfile.TemporaryDirectory() as cfg:
            payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": "pnpm test"}})
            out = subprocess.run(
                [sys.executable, HOOK], input=payload, capture_output=True, text=True,
                env=dict(os.environ, RX_CONFIG_DIR=cfg), check=True,
            ).stdout
        reason = json.loads(out)["hookSpecificOutput"]["permissionDecisionReason"]
        self.assertIn("rx -- pnpm test", reason)
        self.assertIn("RX_LOCAL=1", reason)


if __name__ == "__main__":
    unittest.main()
