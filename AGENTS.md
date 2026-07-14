# AIWatcher Agent Instructions

## Post-feature release handoff

After completing a new user-visible feature, rebuild and relaunch AIWatcher so
the running background app uses the latest release binary. Do this after the
feature's normal verification and before reporting completion.

1. Build the release binary:

   ```sh
   CLANG_MODULE_CACHE_PATH=/private/tmp/notch-claude-swift-module-cache swift build -c release
   ```

2. Ad-hoc sign the binary. This is required for `launchd` to start it
   reliably:

   ```sh
   codesign -s - --force .build/release/AIWatcher
   ```

3. Ensure the per-user LaunchAgent at
   `~/Library/LaunchAgents/com.eqlion.aiwatcher.plist` has
   `ProgramArguments` set to
   `/Users/eqlion/notch-claude/.build/release/AIWatcher`, with `RunAtLoad` set
   to `true` and `KeepAlive` set to `false`.

4. Restart the background job on the latest binary:

   ```sh
   launchctl kickstart -k gui/$(id -u)/com.eqlion.aiwatcher
   ```

5. Verify it is running and points to the release binary:

   ```sh
   launchctl print gui/$(id -u)/com.eqlion.aiwatcher
   ```

   The output must show `state = running` and the release `program` path.
