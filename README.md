# AIWatcher

A tiny macOS accessory app that lives in your MacBook's notch and shows the live status of running AI coding-agent sessions.

It currently supports Codex and Claude Code through hook events. At a glance you can see how many sessions are working, which ones need your attention, and which agent they belong to.

![status: working / needs attention / idle](https://img.shields.io/badge/status-experimental-orange)

## How it works

- A small hook script (`scripts/ai-watcher-hook`) is invoked by Codex or Claude Code on session events. It writes a per-session status file to `~/.ai-watcher/sessions/<agent>-<session_id>.json`.
- The app watches that directory via FSEvents and renders the result in the notch using [DynamicNotchKit](https://github.com/MrKai77/DynamicNotchKit).
- Claude sessions are also enriched from `~/.claude/projects` transcripts when available, so the app can show a better project name and title.
- The old `scripts/notch-claude-hook` path remains as a compatibility shim for existing Claude Code hook configs.

Status colors:

| Color  | Meaning              |
| ------ | -------------------- |
| Orange | Needs your attention |
| Yellow | Waiting for input    |
| Blue   | Working              |
| Gray   | Idle / exited        |

## Requirements

- macOS 15 (Sequoia) or later.
- Swift 6 toolchain (Xcode 16+).
- Codex, Claude Code, or another agent that can call the hook script with JSON on stdin.

## Build & run

```bash
swift build -c release
.build/release/AIWatcher
```

The app runs as an accessory app with no Dock icon or menu-bar item. Quit it from the expanded notch panel.

To have it always available, copy the built binary somewhere on your `PATH` or add it to your login items.

## Setup the hook

Make the hook executable:

```bash
chmod +x scripts/ai-watcher-hook scripts/notch-claude-hook
```

### Codex

Register the hook in your Codex hooks config. This repo has been tested against Codex hook event names such as `SessionStart`, `UserPromptSubmit`, `PreToolUse`, and `Stop`.

```json
{
  "hooks": {
    "SessionStart": [
      { "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }
    ],
    "UserPromptSubmit": [
      { "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }
    ],
    "PreToolUse": [
      { "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }
    ],
    "Stop": [
      { "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }
    ]
  }
}
```

If your launcher strips identifying environment variables, set the agent explicitly:

```json
{
  "type": "command",
  "command": "AI_WATCHER_AGENT=codex /absolute/path/to/ai-watcher/scripts/ai-watcher-hook"
}
```

### Claude Code

Register the hook in your Claude Code settings (`~/.claude/settings.json`):

```json
{
  "hooks": {
    "SessionStart":      [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }],
    "SessionEnd":        [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }],
    "UserPromptSubmit":  [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }],
    "PreToolUse":        [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }],
    "Stop":              [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }],
    "Notification":      [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/ai-watcher/scripts/ai-watcher-hook" }] }]
  }
}
```

Replace `/absolute/path/to/ai-watcher` with the real path to this repo. The script reads hook JSON from stdin, so no arguments are needed.

Stale session files are cleaned up automatically when the owning agent process is not running or after 10 minutes of inactivity.

## Hook schema

The hook parser accepts the existing Claude-style fields and a small generic schema:

```json
{
  "agent": "codex",
  "session_id": "abc123",
  "cwd": "/path/to/project",
  "hook_event_name": "PreToolUse",
  "tool_name": "Shell"
}
```

The `agent` field is optional. If omitted, the script tries `AI_WATCHER_AGENT`, known agent environment variables, and parent-process detection.

## License

MIT
