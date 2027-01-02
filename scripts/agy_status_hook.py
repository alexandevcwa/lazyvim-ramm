#!/usr/bin/env python3
"""Lightweight Antigravity lifecycle hook that updates /tmp/ag_status.json for Neovim Lualine."""

import json
import os
import sys

STATUS_FILE = "/tmp/ag_status.json"

TOOL_LABELS = {
    "run_command": "cmd",
    "read_file": "read",
    "edit_file": "edit",
    "write_file": "write",
    "search_web": "web",
    "invoke_subagent": "agent",
    "run_workflow": "workflow",
}


def write_status(state: str) -> None:
    tmp_path = f"{STATUS_FILE}.tmp.{os.getpid()}"
    try:
        with open(tmp_path, "w", encoding="utf-8") as fh:
            json.dump({"state": state}, fh)
        os.replace(tmp_path, STATUS_FILE)
    except OSError:
        try:
            if os.path.exists(tmp_path):
                os.unlink(tmp_path)
        except OSError:
            pass


def main() -> None:
    event = ""
    data = {}
    try:
        raw = sys.stdin.read()
        if raw.strip():
            data = json.loads(raw)
            event = str(data.get("hookEventName", ""))
    except Exception:
        data = {}

    if event == "SessionStart":
        write_status("AGY")
        print("{}")
    elif event == "PreInvocation":
        write_status("Thinking")
        print("{}")
    elif event == "PreToolUse":
        tool_name = str((data.get("toolCall") or {}).get("name", "tool"))
        short = TOOL_LABELS.get(tool_name, tool_name[:14])
        write_status(f"Tool:{short}")
        print('{"decision": "allow"}')
    elif event == "Stop":
        write_status("idle")
        print('{"decision": "allow"}')
    else:
        print("{}")


if __name__ == "__main__":
    main()
