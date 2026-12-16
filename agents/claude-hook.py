#!/usr/bin/env python3
"""rx's Claude Code hook: heavy commands go to a box, not this laptop.

A PreToolUse hook for the Bash tool. It refuses a command that runs one of
your heavy commands locally, and tells the agent to prefix it with `rx --`.
Heavy commands are regular expressions, one per line, in
$RX_CONFIG_DIR/heavy (default ~/.config/rx/heavy; lines starting with # are
comments). Without that file it uses DEFAULT_HEAVY below.

A command passes when each part of it that matches (parts are split at &&,
||, ;, | and &) starts with `rx`, or sets RX_LOCAL=1 to run here on purpose.
Quoted arguments (a commit message, a search pattern, a bash -c script) are
not searched, so text that only mentions a command passes. It is a nudge for
agents, not a security boundary.

Install: see SETUP.md, step 6.
"""
import json
import os
import re
import shlex
import sys

DEFAULT_HEAVY = [
    r"\bvitest\b",
    r"\bpnpm( run)? test\b",
    r"\btsc\b",
    r"\bturbo run typecheck\b",
    r"\bcargo (build|test)\b",
    r"\bgo (build|test|vet)\b",
    r"\bbazel (build|test)\b",
]
SEPARATORS = {"&&", "||", ";", "|", "&", "|&", ";;", "\n"}
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")


def heavy_patterns():
    config = os.environ.get("RX_CONFIG_DIR") or os.path.join(
        os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config"), "rx"
    )
    path = os.path.join(config, "heavy")
    try:
        with open(path, encoding="utf-8") as f:
            lines = [l.strip() for l in f]
        patterns = [l for l in lines if l and not l.startswith("#")]
    except OSError:
        patterns = DEFAULT_HEAVY
    compiled = []
    for p in patterns:
        try:
            compiled.append(re.compile(p))
        except re.error:
            pass
    return compiled


def segments(command):
    """The command's parts, as token lists, split at shell separators."""
    # Non-POSIX mode keeps each quoted argument whole, quotes included, so
    # offending() can tell what was quoted.
    lexer = shlex.shlex(command.replace("\n", " ; "), posix=False, punctuation_chars=True)
    lexer.whitespace_split = True
    parts, current = [], []
    for token in lexer:
        if token in SEPARATORS:
            if current:
                parts.append(current)
            current = []
        else:
            current.append(token)
    if current:
        parts.append(current)
    return parts


def offending(command, patterns):
    """The first part that runs a heavy command here, or None."""
    try:
        parts = segments(command)
    except ValueError:
        return None  # unbalanced quotes: let the shell complain, not us
    for tokens in parts:
        words = list(tokens)
        local = False
        while words and ASSIGNMENT.match(words[0]):
            if words[0] == "RX_LOCAL=1":
                local = True
            words.pop(0)
        if local or (words and words[0] == "rx"):
            continue
        text = " ".join(w for w in words if not w.startswith(("'", '"')))
        if any(p.search(text) for p in patterns):
            return " ".join(tokens)
    return None


def main():
    try:
        payload = json.load(sys.stdin)
    except (json.JSONDecodeError, ValueError):
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    part = offending(command, heavy_patterns())
    if part is None:
        return 0
    reason = (
        f"rx: `{part}` is heavy work; run it on a box: `rx -- {part}` from the checkout root "
        "(`rx --back --` if it writes files you need here). "
        "To run it on this machine on purpose, prefix it with RX_LOCAL=1."
    )
    json.dump(
        {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": reason,
            }
        },
        sys.stdout,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
