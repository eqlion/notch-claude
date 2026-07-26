# AIWatcher

A tiny macOS accessory app that lives in your MacBook's notch and shows the live status of running AI coding-agent sessions.

It currently supports Codex and Claude Code through hook events. At a glance you can see how many sessions are working across both agents, which ones need your attention, and how much of your Codex usage allowance remains.

![status: working / needs attention / idle](https://img.shields.io/badge/status-experimental-orange)

## How it works

- A small hook script (`scripts/ai-watcher-hook`) is invoked by Codex or Claude Code on session events. It writes a per-session status file to `~/.ai-watcher/sessions/<agent>-<session_id>.json`.
- The app watches that directory via FSEvents and renders the result in the notch using [DynamicNotchKit](https://github.com/MrKai77/DynamicNotchKit).
- Claude sessions are also enriched from `~/.claude/projects` transcripts when available, so the app can show a better project name and title.
- Codex sessions are enriched from `~/.codex/session_index.jsonl` and rollout files, with the first user prompt used as a fallback title.
- The expanded panel shows available Codex 5-hour and weekly usage windows, including the remaining percentage and reset time.
- The old `scripts/notch-claude-hook` path remains as a compatibility shim for existing Claude Code hook configs.

Status colors:

| Color  | Meaning              |
| ------ | -------------------- |
| Orange | Needs your attention |
| Yellow | Waiting for input    |
| Blue   | Working              |
| Gray   | Unknown / exited     |

## Requirements

- macOS 15 (Sequoia) or later.
- Swift 6 toolchain (Xcode 16+).
- Codex, Claude Code, or another agent that can call the hook script with JSON on stdin.

## Build & run

```bash
swift build -c release
.build/release/AIWatcher
```

The app runs as an accessory app with no Dock icon or menu-bar item. Hover over the notch to expand it, dismiss attention items from their rows, or quit from the footer.

### Start at login

Create `~/Library/LaunchAgents/com.eqlion.aiwatcher.plist` with the absolute path to the release binary:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.eqlion.aiwatcher</string>
  <key>ProgramArguments</key>
  <array>
    <string>/absolute/path/to/ai-watcher/.build/release/AIWatcher</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
</dict>
</plist>
```

Then load it:

```bash
codesign -s - --force .build/release/AIWatcher
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/com.eqlion.aiwatcher.plist
launchctl kickstart -k "gui/$(id -u)/com.eqlion.aiwatcher"
```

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
