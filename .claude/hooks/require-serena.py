#!/usr/bin/env python3
"""PreToolUse (Grep|Glob|Read|Bash): this project requires Serena for code exploration.

Blocks (exit 2, message on stderr):
  - the Grep and Glob tools
  - Read of a code file without a `limit` (a whole-file read), and any Read of a code file
    before a Serena tool has been used in this session
  - Bash commands that start with a search/read tool aimed at code: recursive grep/rg/find/fd, or
    cat/head/tail/sed/awk/grep on a code path. Filters on piped output (`... | grep FAIL`) and
    redirected or heredoc writes are not touched.
Markdown, docs, JSON, data and CHANGELOG files are not code and stay readable.
"""
import json
import os
import re
import sys

CODE_EXT = r"\.(lua|ts|tsx|js|mjs|cjs|sh|ps1|py)\b"
DOC_PATH = re.compile(r"\.(md|json|jsonl|txt|ya?ml|toml|html|css|xml|csv|log)(\s|$|[\"'])")
CODE_PATH = re.compile(CODE_EXT + r"|(^|[\s/\"'])(bridge|server/src|installer)(/|\s|$)")
START = re.compile(r"(?:^|[;&\n]|&&|\|\|)\s*(?:\w+=\S+\s+)*(grep|egrep|fgrep|rg|ag|ack|find|fd|cat|head|tail|sed|awk)\b([^;&|\n]*)")


def deny(message):
    sys.stderr.write("Blocked: " + message + "\n")
    sys.exit(2)


def serena_active(session_id):
    tmp = os.environ.get("TMPDIR", "/tmp")
    return bool(session_id) and os.path.exists(os.path.join(tmp, "fh-serena-active-" + session_id))


SERENA_HINT = (
    "this project requires Serena for code exploration (CLAUDE.md). Load it with ToolSearch "
    "\"select:mcp__serena__initial_instructions,mcp__serena__serena_repl\", call initial_instructions, then use "
    "serena_repl: lsp.find_symbol / lsp.get_symbols_overview / lsp.find_referencing_symbols / "
    "fs.search_for_pattern / fs.read_file(start_line, end_line)."
)


def main():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        sys.exit(0)  # not a hook payload: never block on our own parse failure
    tool = data.get("tool_name", "")
    args = data.get("tool_input", {}) or {}
    session_id = data.get("session_id", "")

    if tool in ("Grep", "Glob"):
        deny(f"the {tool} tool is not allowed here; " + SERENA_HINT)

    if tool == "Read":
        path = args.get("file_path", "")
        if re.search(CODE_EXT + "$", path):
            if not serena_active(session_id):
                deny("Serena has not been used in this session yet; " + SERENA_HINT)
            if not args.get("limit"):
                deny("whole-file Read of a code file; read the symbol you need with Serena, or pass offset and limit for a small range.")
        sys.exit(0)

    if tool == "Bash":
        command = args.get("command", "")
        for match in START.finditer(command):
            tool_name, rest = match.group(1), match.group(2)
            if ">" in rest or "<<" in rest:
                continue  # writing a file or a heredoc, not exploring
            recursive = tool_name in ("rg", "ag", "ack", "find", "fd") or re.search(r"\s-\w*[rR]\w*\b|--recursive", rest)
            names_only_docs = DOC_PATH.search(rest) and not CODE_PATH.search(rest)
            if tool_name in ("grep", "egrep", "fgrep", "rg", "ag", "ack") and names_only_docs:
                continue  # searching named docs/data files, not code
            if tool_name in ("grep", "egrep", "fgrep") and not recursive and not CODE_PATH.search(rest):
                continue
            if tool_name in ("cat", "head", "tail", "sed", "awk") and not CODE_PATH.search(rest):
                continue
            if tool_name in ("find", "fd") and not CODE_PATH.search(rest) and not re.search(r"\s\.(\s|$)", rest + " "):
                continue
            deny(f"`{tool_name}` over code via Bash; " + SERENA_HINT)
    sys.exit(0)


main()
