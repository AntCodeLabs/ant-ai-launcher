# Clauncher – the Claude Launcher

A macOS menu bar app for people who run Claude under more than one account. Keep each Claude Desktop and Claude Code login separate, open sessions in the right folder with the right login, and see every running session at a glance.

Made by [AntCodeLabs](https://antcodelabs.ai). Not affiliated with Anthropic. The icon is an original drawing of a pistol shrimp, the real animal that snaps its oversized claw hard enough to fire a bubble.

![Clauncher – the Claude Launcher for macOS](screenshots/clauncher-4-title.png)

<p>
  <img src="screenshots/clauncher-1-menu.png" width="32%" alt="The menu bar menu: every running session with what needs you first, and each login's folders and actions">
  <img src="screenshots/clauncher-2-usage.png" width="32%" alt="Settings: sign-in status and usage at API prices, by day and by model">
  <img src="screenshots/clauncher-3-folders.png" width="32%" alt="Settings: folders with shortcuts, Start My Day and saved prompts">
</p>

*Illustrations of the menu and Settings window with sample data (a fictional "Sam Rivera" at "Acme"). Regenerate them with `marketing/make-screenshots.sh`.*

## Install

*Clauncher was called Ant AI Launcher before 1.2.0. If you're updating, quit the old app, delete it from Applications and install Clauncher; your settings carry over.*

1. Download the latest `Clauncher-<version>.zip` from [Releases](https://github.com/AntCodeLabs/ant-ai-launcher/releases/latest).
2. Unzip it and drag **Clauncher** to Applications.
3. Open it. The ant appears in the menu bar, and Settings opens so you can add folders.

Needs macOS 14 or later, on Apple silicon or Intel, and [Claude Desktop](https://claude.ai/download). Terminal sessions also need [Claude Code](https://docs.claude.com/en/docs/claude-code) (`claude`).

If the menu bar is too full to show the ant, press **⌃⌥⌘C** to open the menu at the pointer, or open the app again to show Settings.

## Logins

Each login is a separate Claude sign-in:

- **Claude Desktop** runs as its own instance with `--user-data-dir`, for example `~/Library/Application Support/Claude-Work`. Leave it empty for Claude's normal profile.
- **Claude Code in Terminal** runs `claude` with `CLAUDE_CONFIG_DIR`, for example `~/.claude-work`. Shell aliases for `claude` don't override it.

On first run the app adds Claude's normal profile, plus any other `Claude-<name>` Desktop profiles and `~/.claude-<name>` config folders it finds.

To add a login:

1. Press **+** in Settings and give it a name, e.g. "Client". It gets its own new folders, `~/Library/Application Support/Claude-Client` and `~/.claude-client`, which follow the name until you first sign in.
2. Choose **Open Claude** under it in the menu, and sign in to Claude Desktop with the account you want.
3. Choose **Claude Code in Terminal** (⌥ on Open Claude), and run `/login`.

The login's Status in Settings then shows who each one is signed in as. Settings also warns you if two logins point at the same folder, since they'd share a sign-in.

## Launch

- **Open Claude** starts or shows that login's Claude Desktop. The green dot means it's running.
- **A folder** starts a new Claude Code session there, in Claude Desktop or Terminal (you choose per folder).
  - Hold **⌥** to open it in the other app.
  - Hold **⇧** to run `claude --continue` there.
- **Open Folder…** works for any folder. **Recent ▸** lists folders the login used lately.
- **New Session with Prompt…** starts a session with your prompt. Terminal sends it straight away; Desktop fills it in. Prompts can be saved per folder.
- **Shortcuts:** give a folder **⌃⌥⌘1…9** in Settings to open it from anywhere.
- **Start My Day** opens every folder you've marked for it.
- **New Cloud Session…** runs `claude --cloud "<task>"` from a repo folder, signed in as that login. **More ▸ Claude Code on the Web** opens claude.ai/code, where cloud sessions live (the app can't list them: they don't run on your Mac).

## Projects and threads

- **Projects ▸** under each login lists the Claude Code projects you've opened in that login's Claude Desktop, each with its recent threads beneath it. Click one to open it in the right login. **Chats ▸** does the same for ordinary chats.
- Hold **⇧** on a project, thread or chat to pin it to the login's menu. In Settings you can rename and reorder pins and give them a **⌃⌥⌘1…9** shortcut.
- **Pin Copied Link…** pins anything you haven't opened on this Mac, from a link copied in Claude.

The list comes from Claude Desktop's own "recently opened" list on your Mac, which holds the last 30 places. Clauncher remembers what it has seen for 60 days. It can't list projects you haven't opened here, because those are only in your claude.ai account.

## Monitor

- **Sessions** at the top of the menu lists every running Claude Code session, Desktop and Terminal, with its project and git branch, login and state:
  - *needs you*: waiting on a question or permission
  - *done*: finished since you last looked
  - *working* or *idle*
  - *starting*: for example, at the "trust this folder?" question

  A session Claude Desktop runs in a worktree (`<project>/.claude/worktrees/<name>`) is shown under its project, and its tooltip gives the folder and branch. Claude Desktop names a worktree folder after the first session that used it and can hand it to a later session, so the branch says what a session is working on and the folder name may not.

  Click a session to jump to it: Desktop opens that exact session, Terminal brings its tab forward, and a background session (`claude --bg`) opens in Terminal with `claude attach`. ⌃-click stops a Terminal session. **More ▸ Background Sessions** opens Claude Code's agent view.
- The **ant shows a count** when sessions need you or have finished.
- Each login shows who Claude Desktop and Claude Code are signed in as, today's tokens, and Claude Desktop's memory and CPU. **More ▸** and Settings show 7-day usage.
- **More ▸ Configuration** opens each login's `settings.json`, `CLAUDE.md`, `.claude.json` (MCP servers) and Desktop MCP config.

## Privacy

Everything is read from files Claude already keeps on your Mac:

- `<config>/sessions/*.json` for session state
- the `usage` numbers in `<config>/projects/**.jsonl`
- Desktop's `claude-code-sessions/`
- the `oauthAccount` email in `.claude.json`
- the "recently opened" list in Claude Desktop's Local Storage: the titles and links of projects, threads and chats

The app never reads tokens, passwords or conversation text, and it never changes Claude's settings. Its only network requests are two daily checks of this repository: the latest release, and the current Claude API prices in [`pricing.json`](pricing.json). Neither sends anything about you or your usage.

The first time you open a folder in a running Claude, or focus a Terminal tab, macOS asks to let Clauncher control that app. That permission is what lets it hand Claude the folder.

## Command line

```bash
AL="/Applications/Clauncher.app/Contents/MacOS/Clauncher"
"$AL" --launch Work --folder ~/code/my-project --terminal
```

```bash
"$AL" --status
```

The first command starts a session for a login, in a configured folder name or any path (leave out `--terminal` for Claude Desktop). The second prints logins, sign-ins, live sessions, recent folders and usage.

Settings live in `~/Library/Application Support/Clauncher/config.json`. You can edit them in **Settings…** or by hand; the menu re-reads the file each time it opens.

## Build from source

Only Apple's Command Line Tools are needed (`xcode-select --install`).

```bash
./build.sh            # universal build into build/
./build.sh install    # build, copy to ~/Applications and open
```

To rebuild the screenshots above after a UI or icon change, run `marketing/make-screenshots.sh`. It needs Google Chrome, and you edit the sample data in `marketing/pages/`.

## Prices

Usage costs use the Claude API list prices in [`pricing.json`](pricing.json). The app has a copy built in and fetches this one from `main` once a day, so a price change needs a commit here, not a new release.

`tools/check-pricing.py` compares the file with [Anthropic's pricing page](https://platform.claude.com/docs/en/about-claude/pricing). When you change a price or add a model, set `updated` to the day's date: the app ignores a file older than its built-in copy. Keep models that have left the page, since older sessions still use them.

## Releasing

Releases are signed with a Developer ID, notarized by Apple and published as GitHub Releases.

One-time setup:

1. Create a **Developer ID Application** certificate for the team, at developer.apple.com → Certificates or in Xcode → Settings → Accounts → Manage Certificates. It must be in your login keychain.
2. Create an app-specific password at account.apple.com, then save notarization credentials:
   ```bash
   xcrun notarytool store-credentials ant-ai-launcher --apple-id <apple id> --team-id <team id>
   ```

Each release:

```bash
echo 1.0.1 > VERSION && git commit -am "Release 1.0.1"
./release.sh --publish
```

`release.sh` does the following:

- builds the app
- checks it for local paths and secrets
- signs it with the hardened runtime
- notarizes and staples it
- zips it with a SHA-256 checksum
- creates the GitHub Release

Use `./release.sh --dry-run` to test everything except signing and notarization.

## License

MIT © 2026 AntCodeLabs Limited. Claude is a trademark of Anthropic.
