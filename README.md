# NotchClaude

A tiny macOS menu‑bar‑less app that lives in your MacBook's notch and shows the live status of your running [Claude Code](https://claude.com/claude-code) sessions.

At a glance you can see how many sessions are working, which ones need your attention (a permission prompt, a question, or are waiting for input), and jump back to them.

![status: working / needs attention / idle](https://img.shields.io/badge/status-experimental-orange)

## How it works

- A small **hook script** (`scripts/notch-claude-hook`) is invoked by Claude Code on session events. It writes a per‑session status file to `~/.notch-claude/sessions/<session_id>.json`.
- The **app** watches that directory (via FSEvents) plus your `~/.claude/projects` transcripts to enrich each session with a project name and title, and renders the result in the notch using [DynamicNotchKit](https://github.com/MrKai77/DynamicNotchKit).
- Hovering the notch expands a panel listing every active session; clicking outside collapses it.

Status colors:

| Color  | Meaning              |
| ------ | -------------------- |
| Orange | Needs your attention |
| Yellow | Waiting for input    |
| Blue   | Working              |
| Gray   | Idle / exited        |

## Requirements

- macOS 15 (Sequoia) or later — the app uses a notch‑style HUD and is built for `.macOS(.v15)`.
- Swift 6 toolchain (Xcode 16+).
- Claude Code installed (the `claude` CLI).

## Build & run

```bash
swift build -c release
.build/release/NotchClaude
```

The app runs as an accessory (no Dock icon, no menu‑bar item). Quit it from the expanded notch panel.

To have it always available, copy the built binary somewhere on your `PATH` or add it to your login items.

## Setup the hook

Make the hook script executable and register it in your Claude Code settings (`~/.claude/settings.json`):

```json
{
  "hooks": {
    "SessionStart":      [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/notch-claude/scripts/notch-claude-hook" }] }],
    "SessionEnd":        [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/notch-claude/scripts/notch-claude-hook" }] }],
    "UserPromptSubmit":  [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/notch-claude/scripts/notch-claude-hook" }] }],
    "PreToolUse":        [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/notch-claude/scripts/notch-claude-hook" }] }],
    "Stop":              [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/notch-claude/scripts/notch-claude-hook" }] }],
    "Notification":      [{ "hooks": [{ "type": "command", "command": "/absolute/path/to/notch-claude/scripts/notch-claude-hook" }] }]
  }
}
```

Replace `/absolute/path/to/notch-claude` with the real path to this repo. The script reads the hook JSON from stdin, so no arguments are needed.

Stale session files are cleaned up automatically when no `claude` process is running or after 10 minutes of inactivity.

## License

MIT
