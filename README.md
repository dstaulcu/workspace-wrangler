<p align="center"><img src="assets/concept.jpg" alt="Workspace Wrangler: a cowboy on a robot bronco lassoing notification bells, chat bubbles and browser windows" width="760"></p>

# Workspace Wrangler

**Reopen your work projects in one click, see which need attention, and free up disk space safely.**

> **Using it:** start here. **Setting it up for other people:** [administrators](#for-administrators). **Changing the code:** [developers](#for-developers). Windows only.

## What it does

- **Restart your workday in one click.** Every project you pick opens in its own color-coded window, with an AI coding assistant session ([Claude Code](https://claude.com/claude-code)) that carries on from your last conversation, and a command window already in the right folder.
- **Know what is open and what needs you.** Open projects are marked, and a Status column says whether the assistant is working, waiting for you, or done, with a notification when it needs you.
- **See where each project stands.** Last activity, whether you have unsaved work, and a link to the project's copy on GitHub. One window lists the pull requests and issues waiting for you across all of them.
- **Free up disk space without losing work.** It finds projects you no longer use, checks that everything is safely stored elsewhere (or zips what is not), and shows exactly what it will delete before it does.
- **Keep your tools within reach.** Open a project in your editor, create its GitHub repository, and line up all your windows with one hotkey.

A *project* here is just a folder. A *remote* is the copy of a project kept on a site such as GitHub. A *terminal window* is the text window where commands and Claude Code run (this app uses [Windows Terminal](https://aka.ms/terminal)).

## Get started

You need Windows 10 or 11 with Windows Terminal, Claude Code, [Git](https://git-scm.com/download/win) and [Visual Studio Code](https://code.visualstudio.com/) installed ([full requirements](#install-update-and-remove)).

1. Download **Source code (zip)** from the [latest release](https://github.com/dstaulcu/workspace-wrangler/releases/latest) and extract it somewhere permanent, for example `C:\tools\workspace-wrangler`.
2. In that folder, run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-Shortcut.ps1`. A **Workspace Wrangler** shortcut appears on your Desktop.
3. Double-click it. The first time, it asks where your projects live (it suggests folders your tools already use). Select some projects and press **Launch**.

No wish to install anything yet? Run `.\tools\New-DemoWorkspace.ps1 -Launch` for a throwaway workspace of fake projects that removes cleanly with `-Remove`.

## Take a look

![A short demo: filter, check three projects, Launch, and each opens in its own color-coded terminal window](docs/images/demo.gif)

![The picker with open projects shown in green](docs/images/picker.png)

![Three color-coded Windows Terminal windows cascaded so every title bar shows](docs/images/cascade.png)

More in the [tour](docs/tour.md). To try it without pointing it at your own projects, run `.\tools\New-DemoWorkspace.ps1 -Launch`: it builds a throwaway workspace of fake projects with its own settings, and removes cleanly with `-Remove`.

## Using the picker

Select projects by clicking rows, Ctrl-clicking and Shift-clicking for several (Ctrl+A selects everything shown), then press **Launch** (or Enter) or right-click for more. Nothing starts out selected, and every action acts only on selected rows you can see: when the filter hides a selected row, it is unselected, so a project the filter hides is never launched. Right-click the list > **Reopen last session** launches the projects you launched last time (its tooltip lists them). Type in the filter box to narrow the list by name, path or branch (the **x** beside it, or Esc, clears it), use the dropdown beside it to show only dirty, clean, open, not-open or non-git projects, and click a column header to sort.

| Button | What it does |
|---|---|
| **Launch** | Open the selected projects, one window each. Already-open projects are raised instead; **Shift** forces a new copy. |
| **Switch** | Bring the selected project's open tab and window to the front (the first one if several are selected). |
| **Refresh** | Re-detect open projects, re-read each project's git state and last activity, and pick up project folders you created or deleted since the picker started (the open-project check also runs automatically every `refreshSeconds`). Folders are not rescanned when the list was narrowed with `-Filter`, `-Top` or `-Project`. |
| **Arrange** | Cascade, grid, side by side, stacked, reset size. **Shift** ignores saved spots. |
| **Git** | Open the repo in a browser, `git init`, create a remote (GitHub / GitLab / Azure DevOps submenus), add an existing remote URL, **push the current branch to origin** (asks first; a plain push, never forced), or rename a local `master` to `main`. Also on the right-click menu. |
| **IDE** | Open every selected project in your IDE, one window each (`ide`, default `code`). |
| **Settings** | Edit `config.json` / `presets.json`, save window layout, check for updates, open the changelog, pick the **Theme**. |

**Right-click a project** for finer control: **Launch** (Claude + shell, Claude only, shell only, a **Claude session** choice of continue / pick one to resume with `--resume` / fresh, or a new window even if already open), **Switch** (to its Claude tab or its shell tab), **IDE** (open in your IDE, open the folder in File Explorer, copy the path), **Git**, **Launch options...**, **Rename project...** and **Hide from list** (leaves the folder out of the list; **Settings > Hidden folders...** shows it again). Launch, Switch and IDE act on the highlighted projects; Git, Launch options and Rename act on the first one. **Launch options...** edits that project's entry in `presets.json` without hand-editing JSON: its Claude arguments, whether it gets a shell tab and git summary, a **startup command** for the shell tab (such as `npm run dev`), **URLs** to open in your browser each time it launches, and its tab color. Extra tabs and extra applications stay in `presets.json` (a button in the dialog opens it). Add your own Claude variants (for example plan mode) with `claudeVariants` in `config.json`.

The **+ New project** button beside the filter box (or a right-click in empty space) creates a folder in your projects folder, optionally runs `git init`, adds a README and opens it in your IDE, then reloads the list with it selected. **Rename project** renames the folder and carries along its Claude conversation history (so `--continue` keeps working), its `presets.json` entry, its saved window position and its place in your last session; close its terminal tabs first, because Windows cannot rename a folder that is in use. The dialog also offers a message for Claude (editable, on by default): on the next launch of that project it is sent once as Claude's first message ("I just renamed this project's folder from X to Y. Please update any artifacts that refer to the old name or path..."), so references to the old name get fixed.

For a fresh Claude conversation use right-click > **Launch > Claude session**, or `-Fresh` from the command line. The picker stays open after launching, so you can keep launching and switching. Clicking the Wrangler shortcut again while it is open just raises the existing picker (even from behind other windows or minimized) instead of starting a second one. Tabs are titled `cc:<project>` and `sh:<scope>`; that is how open projects are found, so don't rename them.

**Hotkey:** while the picker is open (it can be minimized), **Ctrl+Alt+W** finds all open workspaces, restores minimized ones and cascades them, and parks the Wrangler itself beside the cascade (top aligned with the first window, just right of the last one; against the screen's right edge if there is no room) so it never gets buried behind them. The hotkey is also shown in the picker (hint line, Arrange tooltip and menu). Change it with `hotkey` in `config.json` (empty turns it off); the picker says so in the status bar if another program already owns the key. Without the picker: `Start-WorkspaceWrangler.ps1 -Cascade`.

**Light and dark:** the picker and its dialogs follow Windows' app mode (**Settings > Personalization > Colors**) and switch while open when you change it. **Settings > Theme** (or `theme` in `config.json`) fixes it to light or dark instead. Message boxes and the folder and color pickers keep Windows' own look.

**Zoom:** hold **Ctrl** and scroll the mouse wheel anywhere in the picker or its dialogs to make everything bigger or smaller (Ctrl+0 goes back to 100%; Ctrl+plus and Ctrl+minus work too). The choice is remembered (`zoom` in `config.json`); the terminal windows are not affected.

**Window layout:** new windows are cascaded (`arrangeStyle`: `cascade`, `grid`, `columns`, `rows`). **Settings > Save window layout** remembers where each open project's window is, per monitor setup, and later launches put them back.

## Branch names (main, not master)

- **New repositories start on `main`.** The Git menu's init, **+ New project** and **Create remote repository** use `git init -b main` (set `defaultBranch` in `config.json` to change it; git's own `init.defaultBranch` is ignored, because a machine-wide setting often still says `master`).
- **Renaming is local-only.** **Git > Rename branch to main...** works only when there is no `origin`, or `origin` has no branches yet. If `origin` already has branches it changes nothing, because the host owns the default branch, pull request targets and branch protection.
- **Renaming on the host is yours to do**, on the host, then sync this clone:

  ```
  # GitHub: Settings > Branches > rename "master" to "main" (this retargets open pull requests), then here:
  git fetch origin --prune
  git branch -m master main
  git branch -u origin/main main
  git remote set-head origin -a
  ```
- **A cue when the two sides disagree.** If this clone is on `main` but remembers origin's default as `master` (or the reverse), the Branch cell turns orange and its hover explains which command fixes it. It reads a local ref only, so it costs no network call.
- **Creating a remote from a `master` branch** warns that `master` becomes the host's default branch.

## Project cost (optional)

Cost is off by default; turn it on under **Settings > Show project cost**. Then a **Cost** column appears with each project's estimated API-equivalent Claude Code cost; hover a value for sessions, the last 7 and 30 days and the cost by model. It is computed from the session files Claude Code keeps under `~\.claude\projects` (read-only, local, nothing is sent; subagents included). The Wrangler keeps only token counts and model names in its own `costs.json`, so totals survive Claude Code deleting old sessions. Prices are list prices from `assets/model-prices.json` (add or change models in `~\.config\workspace-wrangler\model-prices.json`); a `~` before an amount means some models are not in the table yet. It is an estimate of what the tokens would cost at API prices, not what a subscription plan bills. Turn it on or off under **Settings > Show project cost**.

```mermaid
flowchart LR
  T["Claude Code session files<br/>~/.claude/projects"] -->|"read-only"| S["Wrangler scanner"]
  S --> L[("costs.json<br/>token counts per day and model")]
  L --> C["Cost column"]
  T -.->|"deleted after cleanupPeriodDays"| X["gone"]
```

The ledger is a small aggregate, so the raw files are only needed until they have been scanned once. [How it works, what is kept and dropped, and what that means for retention](docs/data-flow.md).

**Settings > Claude Code data health...** shows how long Claude Code keeps its session history (default 30 days, then it deletes them) and whether telemetry is on (names only, never endpoints). It explains what each retention length means for cost, resuming old sessions and any future usage review (see the [data flow](docs/data-flow.md)), and, only after you confirm and with a `settings.json.bak` backup, can set that one key. It never changes telemetry.

## Claude status

The **Status** column is on by default (turn it off under **Settings > Show Claude status**). It says what Claude is doing in each open project: **working**, **needs you** (waiting for a permission, an answer or a plan approval, shown in bold orange) or **done** (finished its turn). Hover a value for when it changed and what Claude is waiting for, pick **Needs you (Claude)** in the state dropdown to see only those, and click the column header to sort the waiting ones to the top. Once a project is no longer open, the column says how its last Claude session ended: **exited** (you exited Claude normally), **closed** (the window was closed between turns, so nothing was in progress) or **ended mid-turn** (in orange: Claude was still working or waiting when the session stopped, for example because the window was closed or the process was killed, so check its last turn before you continue it). Hover it for when it ended, and pick **Ended mid-turn (Claude)** in the state dropdown to see only those. While the picker is open (it can be minimized), a Windows notification tells you when a project needs you or is done, unless its terminal is already in front; click the notification to jump to that project's Claude tab. **Settings > Notify when a project needs you** turns just the notifications off.

How it works: Claude sessions the Wrangler launches start with `claude --settings` pointing at a small hooks file in the Wrangler's own settings folder, so Claude Code calls `Write-ClaudeStatus.ps1` when a session starts, when you send a prompt, when it asks for something, when it finishes and when the session ends. That script writes a tiny status file per project next to your other Wrangler settings. Your own Claude Code settings are not changed, nothing is sent anywhere, and projects that were already open start reporting the next time you launch them. The idea comes from [Herdr](https://herdr.dev), which marks every agent as working, blocked or done.

## Free up disk space

Home folder with a quota? **Settings > Free up space...** lists projects that look safe to delete from this computer: a git repository with a remote, nothing uncommitted, nothing unpushed, closed, and not used for `cleanupDays` days (default 90; "used" counts the last commit, the last file change and the last Claude Code session). **Right-click a project > Delete local copy...** does the same for the rows you choose. The **Cleanup candidates** entry in the state dropdown narrows the main list to the same first-look candidates.

Each folder is checked against its remote in the background before it can be deleted, and a row says **Safe**, **Review** or **Blocked** with the reason:

- **Blocked** (no override): uncommitted or untracked files, stashes, commits on any local branch that the remote does not have (compared with what the remote has *right now*, using the read-only `git ls-remote`; if the remote has moved ahead, **Fetch + check again** brings its commits in so they can be compared), other worktrees, a repository inside the folder, an unreachable remote, an open terminal tab, a folder that is a link or not directly inside one of your projects folders, this app's own folder or settings, and anything **Claude Code refers to by path**: a marketplace installed from the folder (with the plugins from it), hooks or settings in `~\.claude\settings.json`, or another project's `.claude\settings.json` or `.mcp.json`. Remove the marketplace first (`/plugin marketplace remove <name>`) to free such a folder.
- **Review**: files git does not track that would be lost, such as `.env` files, keys and local databases, and local tags the remote lacks. A repository with **no remote at all** is also Review ("Only copy"): deleting it cannot be undone and there is no restore command, so a throwaway project can be removed this way, but the confirmation says so plainly and shows no clone command. Uncommitted files, stashes and the other blockers still apply, and a plain folder that is not a git repository stays blocked. You must tick that you accept losing them.

Before anything is deleted you see: the exact command (`cmd.exe /d /c rmdir /s /q "\\?\<folder>"`, the same text that runs), the command to clone it back, and the checks behind them. If there are warnings you tick a box saying you have read them; then the Delete button is enabled, and each folder is checked once more right before it is removed, including a quick rename of the folder and back to catch one that an editor, terminal or other program still has open. Deleting runs in separate `cmd.exe` processes, `cleanupParallel` at a time (default 3), so the picker stays usable; the log (**Settings > Open the log**) records each command and how to restore the folder. Claude Code's saved conversations for the folder are not deleted, so a fresh clone to the same path resumes them. `-CleanupScan` prints the same assessment as JSON without a window and deletes nothing.

What the checks do not cover: files marked assume-unchanged or skip-worktree, and local-only edits to `.git/config` or hooks. Repositories whose remote is a local path rather than a web address are not listed as candidates automatically, but can still be checked and deleted from the right-click menu.

## Disk usage audit and archive (quota)

A home folder with a size or file-count quota? **Settings > Disk usage audit...** lists every project, biggest first, with its size, file count and last use, and says what to do about each:

- **Safe / Review**: the local copy can be deleted (it is on its remote, or it has none and you accept that).
- **Archive first**: something git cannot restore stops a plain delete (uncommitted work, a stash, unpushed commits, no remote, untracked files, a plain non-git folder). **Archive selected...** zips the folder (a zip is one file, which is what a file-count quota needs) next to it (in the folder that holds the project; set `archiveFolder` or choose another folder in the Archive window to collect them elsewhere), reads every file back out of the zip, re-counts the source, and only then calls the zip good. The row becomes Safe and **Delete selected...** removes the original with the usual confirmation (**Select idle projects** in the audit window picks everything not used for N days that can be archived, for a batch archive; or use **Archive, then delete...** to do both in one go: it zips, verifies, then opens that same confirmation for the folders that became safe); the restore command (`Expand-Archive ...`) is shown there, in the log and inside the zip.
- **Archived projects stay available.** The picker starts on **Not archived** (your real projects); pick **All** or **Archived (zip)** to see them. Several zips of one project show as a single row (`<name> (archived, 3 zips)`). Zips the Wrangler made (`<folder>-<date>-<time>.zip` holding a `WRANGLER-ARCHIVE.txt` note, next to your projects or in `archiveFolder`) whose folder is gone appear in the project list as `<name> (archived)`, with the state `archived`; the state dropdown has an **Archived (zip)** entry that shows only them, and a **Not archived** entry that shows only real projects. Right-click one and choose **Restore ... from its zip...** (the newest zip is used; it runs in the background with progress in the status line) to unzip it back where it was (or next to the zip). Restore never overwrites (it refuses if something is already there), compares the number of files it restored with the count in the note, and always keeps the zip. A zip whose folder exists again is not listed. To get rid of archives you no longer need, select one or more archived rows, right-click and choose **Remove archive...**: the zip files go to the Recycle Bin after a confirmation that says when a zip is the only copy (no remote).
- **Blocked**: an open terminal tab, something that refers to the folder by path (Claude Code plugins, settings), a folder outside your projects folders, and similar. An archive does not change that.

The detail pane lists the folders a build can recreate inside each project (`node_modules`, `.venv`, `target`, ...) with their size and file count, since those are the cheapest thing to remove. Set `quotaGB` / `quotaFiles` in `config.json` to see how much of your quota the projects use (your whole home folder counts, not just projects). The default location (beside the project) is inside your home folder when the project is, so those zips still count against the quota as one file each; choose an archive folder on another drive or a share to free the space. Archiving only reads the project; links (junctions, symlinks) inside are not stored. Only the project folders are audited; this does not measure the rest of your home folder.

## Remote audit (pull requests and issues waiting on you)

**Settings > Remote audit...** asks GitHub, through the `gh` command you already use for Create remote repository (install it from https://cli.github.com and run `gh auth login`), what is open on the remote of every project, and lists the projects that need you first:

- **Review asked**: pull requests whose review was requested of you.
- **My PRs to fix**: your own pull requests with changes requested, merge conflicts or failing checks.
- **Issues for me**: open issues assigned to you.
- **Open PRs / Open issues / Oldest (days)**: everything open (counted up to 100), and the longest time since any of it was touched.
- **Local**: uncommitted changes and unpushed commits, which git already knows without asking GitHub.

Select a project to see its items (the ones that need you first, in orange); double-click an item to open it in the browser, or a project to open its repository. Nothing is asked until you open the window; **Check again** repeats it. It only reads: `gh pr list` and `gh issue list`, four projects at a time. Only GitHub remotes are checked (others show "Not on GitHub"); a repository you cannot see shows "Cannot read" with GitHub's message when you hover. `-RemoteScan` prints the same as JSON without a window.

## For administrators

Everything below is about installing, configuring and supporting the app for yourself or others. It assumes you have read the sections above.

### Install, update and remove

**Requirements:** Windows 10/11, [Windows Terminal](https://aka.ms/terminal), the built-in Windows PowerShell 5.1, [Claude Code](https://claude.com/claude-code) (`claude` on PATH), [Git](https://git-scm.com/download/win) and [Visual Studio Code](https://code.visualstudio.com/). The installer checks for Git and VS Code and stops with instructions if either is missing (`-SkipPrereqCheck` skips that). Optional: `gh` / `glab` / `az` for creating remote repositories, and `gh` for the [remote audit](#remote-audit-pull-requests-and-issues-waiting-on-you).

1. Download **Source code (zip)** from the [latest release](https://github.com/dstaulcu/workspace-wrangler/releases/latest) and extract it somewhere permanent (for example `C:\tools\workspace-wrangler`). Or clone: `git clone https://github.com/dstaulcu/workspace-wrangler.git`.
2. In that folder, run:
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-Shortcut.ps1
   ```
   This puts one **Workspace Wrangler** shortcut on your Desktop. To pin it to the taskbar, add `-StartMenu`: it also creates a Start Menu shortcut, and right-click > **Pin to taskbar** there gives a taskbar button with the Wrangler icon (Windows has no supported way for a script to pin for you). Run it again after updating from an older version so the shortcut carries the icon identity.
3. Double-click **Workspace Wrangler**. Each subfolder of your projects folder is a project (you can use several folders; they merge into one list). The first time, the picker asks where your projects live: it suggests the folders your tools already use (where you opened projects in Claude Code or VS Code, found by reading their local history files; nothing is sent anywhere) and common ones such as `~\source\repos` or `~\src`, or you can **Browse...** to any folder, and it remembers the answer. Change them later under **Settings > Projects folders...**.

To try it without installing: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Start-App.ps1`.

**Update:** the picker offers new releases itself (see [Updates](#updates)). **Remove:** `.\Uninstall-App.ps1` removes the shortcuts and stops the picker (add `-WhatIf` to preview, `-RemoveSettings` to also delete the settings folder).

### Settings and defaults

Settings live outside the install folder, in `~\.config\workspace-wrangler\`, so updates never touch them. See [Configuration](#configuration) for precedence and the [full reference](docs/configuration.md). The ones that matter most:

| Setting | Default | What it controls |
|---|---|---|
| `roots` / `root` | asked on first run (`C:\code` if unset) | The folders whose subfolders are your projects |
| `showStatus`, `statusNotify` | **on**, **on** | The Status column and the "needs you / done" notifications |
| `showCost` | **off** | The estimated Claude Code cost column (turn on under Settings) |
| `checkForUpdates` | **on** | Look for a newer release at startup, at most every `updateCheckHours` (24) |
| `cleanupDays`, `cleanupParallel` | 90, 3 | Idle days before a project is offered for deleting its local copy (0 = any age; the Free up space window's "Any age" box sets and remembers it); folders deleted at once |
| `quotaGB`, `quotaFiles` | **unset** | Your home folder quota, shown in the disk usage audit |
| `archiveFolder` | **empty** | Empty = a zip next to its project; set it to collect zips elsewhere |
| `theme`, `zoom` | `system`, 100 | Light or dark (follows Windows) and window size in percent |
| `hotkey` | `Ctrl+Alt+W` | Cascade all workspace windows while the picker is open (empty = off) |
| `shell`, `diff`, `tabColors` | on | A shell tab with `git status`, and color-coded tabs |
| `defaultBranch` | `main` | Branch name for new repositories the app creates |

**Off or unset by default:** project cost, the quota numbers, the archive folder, extra Claude arguments, and any change to Claude Code's own settings. The remote audit and the disk audits do nothing until you open them.

### Permissions, data and what leaves the machine

The app runs as you. It needs no administrator rights and never changes the registry (it only reads Windows' light or dark setting). While the picker is open it registers one global hotkey, reads the titles of your Windows Terminal tabs (Windows UI Automation) to tell which projects are open, and shows Windows notifications. The Desktop shortcut and the Status hooks start PowerShell with `-ExecutionPolicy Bypass` for the app's own scripts only.

| | What |
|---|---|
| **Reads** | Your project folders (names, file times, git state through `git`). Claude Code's local files under `~\.claude` (whether a project has conversation history, which paths its settings and plugins refer to, and, only if cost is on, token counts). Other projects' `.claude\settings.json` and `.mcp.json`, to avoid deleting a folder something points at. On first run, VS Code and Claude Code history files, only to suggest project folders. |
| **Writes** | The settings folder `~\.config\workspace-wrangler\`: `config.json`, `presets.json`, `state.json` (last session, update check), `layouts.json`, `status-hooks.json` and `status\` (one tiny file per project), `app.log`, `costs.json` (only with cost on), `backup\` (after an update). Shortcuts when you run the installer. Zip files when you archive a project. |
| **Changes outside its own folders, only after you confirm** | A project folder: `git init`, adding a remote, `git push` of the current branch (never forced), renaming a branch or a folder, creating a project, restoring an archive (unzips into a new folder; never overwrites), deleting a local copy. `cleanupPeriodDays` in `~\.claude\settings.json` (the one-time "keep Claude Code history?" question or the data health dialog), with a `.bak` backup and only that key. |
| **Leaves the machine** | The update check: one read of the public release list at `api.github.com`, at most daily (off with `checkForUpdates: false`); the update download only when you click **Update now**. Read-only `git ls-remote` to a project's own remote when you check a folder before deleting it. `gh`, `glab` or `az` calls when you create a remote, and read-only `gh` queries only when you open the remote audit. |
| **Never sent** | Project names and paths, the Status files, cost figures, anything from your Claude conversations. The Claude Code sessions the app opens talk to Anthropic exactly as they would if you started them yourself; the app only adds a `--settings` file with hooks that write the local Status files. |

### Updates

On startup the picker checks GitHub **releases** (at most daily, without slowing startup; nothing happens until a release is published). When a newer one exists you can click **What's new**, **Update now** (in place, with backup and rollback; settings are kept) or **Skip this version**. After an update it offers to open the [changelog](CHANGELOG.md), which is also under **Settings > Changelog**. Releases made with `tools/New-Release.ps1` carry the release zip and its SHA-256; **Update now** downloads both, refuses a zip whose hash does not match or that holds paths outside the app, and removes files the new version no longer ships (after backing them up). Older releases fall back to GitHub's generated zip without the hash check. Turn the check off with `checkForUpdates: false`.

### Command line

Handy for per-project shortcuts and quick checks (no picker; open projects are focused instead of launched again):

```powershell
$s = '.\Start-App.ps1'
powershell.exe -NoProfile -File $s -Project a,b          # launch these projects
powershell.exe -NoProfile -File $s -Project a,b -DryRun  # print the wt command instead
powershell.exe -NoProfile -File $s -Focus a              # raise a's open tab
powershell.exe -NoProfile -File $s -Cascade              # cascade all open workspaces
powershell.exe -NoProfile -File $s -List                 # projects as JSON
powershell.exe -NoProfile -File $s -CleanupScan          # projects whose local copy could be deleted, checked against their remotes (JSON, deletes nothing)
powershell.exe -NoProfile -File $s -RemoteScan           # open pull requests and issues that need you, per GitHub remote (JSON, read-only)
```

Also: `-All -Top N`, `-Root`, `-Filter`, `-Fresh`, `-NoShell`, `-NoDiff`, `-NoColor`, `-Picker Grid`, `-Window <id>`, `-CheckUpdate`.

### Configuration

Settings live outside the repo in `~\.config\workspace-wrangler\` (`config.json` global defaults, `presets.json` per-project tabs and arguments, `state.json` and `layouts.json` written for you), so updates never touch them. Precedence: command-line switch > per-project preset > `config.json`. Full reference with every key: **[docs/configuration.md](docs/configuration.md)**; JSON schemas give editors hover help.

### Safety

Launching never modifies your projects; the app writes only its own files in the settings folder. The only network calls are the update check (one read of the public releases list), read-only `git ls-remote` when you check a folder before deleting it, the Git actions you confirm (create remote, push) and, only when you open **Settings > Remote audit...**, read-only `gh` queries for open pull requests and issues. The **Git** menu, **New project**, **Rename project** and **Delete local copy** are the only things that change your files, and only after you confirm (deleting asks you to confirm in a window that shows the exact command, never deletes anything with unsaved or unpushed work, and re-checks right before it runs); it uses your existing `gh` / `glab` / `az` sign-in and never sees a token.

### Troubleshooting

| What you see | What to do |
|---|---|
| Double-clicking the shortcut shows no new window | The picker may already be open: starting it again raises the existing one, even from behind other windows. |
| The installer stops with a message about Git or VS Code | Install the missing program, or rerun with `-SkipPrereqCheck` if you will not use it. |
| The Claude tab says `claude` is not recognized | Claude Code is not on PATH. Install it, open a new terminal, and check `claude --version`. |
| A project that is open is not marked open, or **Switch** cannot find it | The app finds projects by tab titles `cc:<project>` and `sh:<scope>` in Windows Terminal. Do not rename those tabs; press **Refresh**. |
| The Status column is blank for a project | Status shows after the project is (re)launched from the app, because the hooks load at launch. Check **Settings > Show Claude status** is on. |
| The hotkey does nothing | Another program owns that key; the status bar says so. Set a different `hotkey` in `config.json`. |
| Delete or archive says **Blocked** | The row says why: uncommitted or unpushed work, an open terminal tab, or something in Claude Code that points at the folder. Fix that, or **Fetch + check again**. Details under [Free up disk space](#free-up-disk-space). |
| Rename fails | Close the project's terminal tabs first; Windows cannot rename a folder that is in use. |
| Remote audit says "Cannot read" or that `gh` was not found | Install the [GitHub CLI](https://cli.github.com), run `gh auth login`, press **Check again**. Hover a row for GitHub's own message. |
| An update fails | A git clone with uncommitted changes must be committed or stashed first. Otherwise the old files are in `~\.config\workspace-wrangler\backup\v<version>`; a failed copy is rolled back automatically. |
| Something else is wrong | **Settings > Open the log**, and **Settings > Copy diagnostics (for an issue report)**. To start over, `.\Uninstall-App.ps1 -RemoveSettings`. |

## For developers

Everything here is for people changing the code. Details that a change must respect are in [CLAUDE.md](CLAUDE.md).

### How it works

One PowerShell script (`Start-App.ps1`, Windows PowerShell 5.1) runs a short pipeline. The picker is WinForms; helpers run in background runspaces or their own processes so the window never waits.

```mermaid
flowchart LR
  C["config.json, presets.json, state.json"] --> D["Discover project folders<br/>under the roots"]
  D --> L["Last active per project<br/>(git commit, else newest file)"]
  L --> S["Sort, newest first"]
  S --> P["Pick: WinForms picker,<br/>or switches like -Project"]
  P --> A["Build one wt argument string<br/>per project"]
  A --> W["Start-Process wt.exe"]
```

**Launching a project.** Projects that already have `cc:` / `sh:` tabs are raised instead of launched twice.

```mermaid
sequenceDiagram
  actor U as User
  participant P as Show-FormsPicker
  participant L as Invoke-Launch
  participant T as Get-RunningNames
  participant W as wt.exe
  U->>P: select projects, press Launch
  P->>L: selected rows
  L->>T: which projects have cc and sh tabs open?
  T-->>L: open project names (UI Automation)
  L->>L: for each closed project read its preset, build one wt command
  L->>W: Start-Process, one new window per project
  W->>W: Claude tab runs claude (--continue if there is history) with --settings status-hooks.json
  W->>W: shell tab runs git status and git diff --stat
  L->>L: Switch-ToProject raises the already-open ones
  L->>P: remember this launch in state.json
```

**Claude status.** The hooks file is rewritten by `Initialize-StatusHooks` on each launch; a hook can never block Claude (the script always exits 0).

```mermaid
sequenceDiagram
  actor U as User
  participant C as claude
  participant H as Write-ClaudeStatus.ps1
  participant F as status folder
  participant P as Show-FormsPicker
  U->>C: sends a prompt
  C->>H: UserPromptSubmit hook, state working
  H->>F: write status file for the project
  C->>H: Notification or AskUserQuestion hook, state waiting
  H->>F: write needs you
  C->>H: Stop hook, state done
  H->>F: write done
  P->>F: timer reads files (Get-ClaudeStatusMap)
  P->>U: Status column and Windows notification
  C->>H: SessionEnd hook, state ended (clean or cut short)
```

**Delete local copy.** `Get-CleanupAssessment` is the only place that decides; the dialogs only show its answer. Everything it calls must be in the `$fns` list of `Start-CleanupAnalysis`.

```mermaid
sequenceDiagram
  actor U as User
  participant P as Show-CleanupDialog
  participant A as Get-CleanupAssessment
  participant G as git and Claude files
  participant D as Start-CleanupDelete
  U->>P: right-click, Delete local copy
  P->>A: assess the folder (runspace pool)
  A->>G: status, stash, branches, read-only ls-remote, references by path
  A-->>P: Safe, Review or Blocked with reasons
  P->>U: Show-CleanupConfirmDialog, exact command and restore command
  U->>P: tick the box, press Delete
  P->>A: assess again, plus a rename probe for locks
  P->>D: cmd.exe rmdir /s /q on the long-path form
  D-->>P: finished, folder checked to be gone
  P->>P: log the command and how to restore
```

**Archive first.** A zip is built and proven before the normal delete flow runs. `WoZip` only reads the project.

```mermaid
sequenceDiagram
  actor U as User
  participant P as Show-CleanupDialog
  participant Z as WoZip (own thread)
  participant A as Get-CleanupAssessment
  U->>P: Archive selected
  P->>Z: Start-ArchiveJob (project, zip path)
  Z->>Z: write name.zip.partial, skip links
  Z->>Z: read every entry back, re-count files, bytes, newest time
  Z-->>P: verified, rename to name.zip
  P->>A: assess with -ArchivedTo the zip
  A-->>P: Safe (data checks become notes)
  U->>P: Delete selected, then the delete flow above
```

**Restore an archive.** Archives are found by the same background refresh that reads git state; restoring never deletes anything.

```mermaid
sequenceDiagram
  actor U as User
  participant P as Picker list
  participant R as Refresh runspace
  participant X as WoUnzip (own thread)
  P->>R: Refresh (Get-ArchiveZips over roots and archiveFolder)
  R-->>P: zips named name-date-time.zip that hold name/WRANGLER-ARCHIVE.txt
  P->>P: drop zips whose folder exists again, show the rest as (archived)
  U->>P: Restore from its zip
  P->>U: confirm destination (refuse if it exists)
  P->>X: Start-RestoreJob (zip, destination, top folder, file count)
  X->>X: extract to destination.restoring, reject paths outside the folder
  X->>X: compare file count with the note
  X-->>P: rename into place (or leave .restoring and report)
  P->>P: Refresh and select the restored project
```

**Remote audit.** On demand only, read-only, GitHub only.

```mermaid
sequenceDiagram
  actor U as User
  participant P as Show-RemoteAuditDialog
  participant R as Start-RemoteAudit pool
  participant GH as gh CLI
  participant G as GitHub
  U->>P: Settings, Remote audit
  P->>R: remotes of the listed projects
  R->>GH: gh api user (who am I)
  GH->>G: request
  R->>GH: gh pr list and gh issue list per remote, four at a time
  GH->>G: request
  R-->>P: Receive-RemoteAudit results (Get-RemoteAuditInfo)
  P->>U: needs attention first, items below
  U->>P: double-click an item, opens in the browser
```

**Update check.** The only request the app makes by itself.

```mermaid
sequenceDiagram
  actor U as User
  participant P as Show-FormsPicker
  participant G as api.github.com
  participant I as Install-Update
  P->>G: Start-UpdateCheck, async release list (at most daily)
  G-->>P: Complete-UpdateCheck, newer release or none
  P->>U: What's new, Update now, Skip this version
  U->>P: Update now
  P->>I: release zip (or git fetch and fast-forward in a clone)
  I->>I: back up replaced files to backup, copy new files, roll back on error
  I-->>P: Restart-App
```

The cost feature's flow (Claude Code session files, the scanner and `costs.json`) is in [docs/data-flow.md](docs/data-flow.md).

### Repo layout

| Path | What it is |
|---|---|
| `Start-App.ps1` | Settings, state, project discovery and the top-level flow; it dot-sources `lib\*.ps1`. File names carry no product branding; names and links shown in the app come from `assets/brand.json` |
| `lib/*.ps1` | All the functions, by area: `Git`, `Cost`, `Windows` (Terminal tabs and windows), `Update`, `Archive`, `Cleanup` (delete assessment and remote audit), `Theme`, `Dialogs`, `Picker` (the main window and its actions). File names carry no product branding; names and links shown in the app come from `assets/brand.json` |
| `Start-WorkspaceWrangler.ps1`, `Uninstall-WorkspaceWrangler.ps1` | Tiny stubs that forward to the current scripts, for old shortcuts (remove in v2) |
| `Install-Shortcut.ps1`, `Uninstall-App.ps1` | Create and remove the shortcuts |
| `tests/Invoke-Tests.ps1`, `.github/workflows/test.yml` | The automated tests (temp folders only) and the CI that runs them on every push and pull request |
| `Write-ClaudeStatus.ps1` | The Claude Code hook behind the Status column |
| `config.example.json`, `presets.example.json`, `*.schema.json` | Templates (the Settings menu copies them into place) and JSON schemas |
| `assets/` | Icon, concept art and the images derived from it, `brand.json`, `model-prices.json` |
| `tools/` | `New-DemoWorkspace.ps1` (fake projects for trying it and for screenshots), `New-ScaleWorkspace.ps1` (1,000 fake projects for timing), `New-Release.ps1` (cuts a release), icon and art generators, `release-install.md` |
| `docs/` | `configuration.md`, `data-flow.md`, `tour.md`, `concept-art.md`, `images/` |

### Build and test

There is nothing to build. Run the tests with `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-Tests.ps1` (they work in temp folders with their own settings and need no window or real project; CI runs them too). Always use Windows PowerShell 5.1 (`powershell.exe`), not `pwsh`. Verify a change with the switches that print instead of acting, and with temporary repositories (never against real folders when testing deletion):

```powershell
$s = '.\Start-App.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File $s -List                          # projects as JSON
powershell.exe -NoProfile -ExecutionPolicy Bypass -File $s -Project a,b -DryRun           # the wt command, not run
powershell.exe -NoProfile -ExecutionPolicy Bypass -File $s -CleanupScan                   # delete assessment, read-only
powershell.exe -NoProfile -ExecutionPolicy Bypass -File $s -RemoteScan                    # pull requests and issues, read-only
powershell.exe -NoProfile -Command '$e=$null;[void][System.Management.Automation.Language.Parser]::ParseFile("$PWD\Start-App.ps1",[ref]$null,[ref]$e);$e.Count'   # parse errors
```

Try the picker itself on fake data with `.\tools\New-DemoWorkspace.ps1 -Launch`. The wt quoting rules, the WinForms closure rules and the theme rules are the fragile parts; they are written down in [CLAUDE.md](CLAUDE.md).

### Release process

1. Bump `$AppVersion` at the top of `Start-App.ps1`.
2. Move `CHANGELOG.md`'s **Unreleased** entries under the new version heading. Start each entry with a one-line summary a non-developer can follow, then the technical detail.
3. Compare the repository description, this README and its diagrams with the changes since the last tag, and fix whatever is now wrong or missing.
4. Merge through a pull request, then tag `vX.Y.Z` (no suffix) and publish a normal GitHub release (not a pre-release). The notes are the changelog section plus `tools/release-install.md`.

`tools/New-Release.ps1 -Version X.Y.Z [-DryRun]` does steps 1, 2 and 4 from a clean feature branch (tests first, merge only once GitHub says the pull request is mergeable, a zip and its SHA-256 attached to the release); step 3 stays with you.

The picker's update check compares `$AppVersion` with the latest release tag, so a release that is not tagged and published is never offered.

## More

- Ideas: macOS/Linux terminals, other agent CLIs, saved sets of projects, a test suite.
- [MIT license](LICENSE)
