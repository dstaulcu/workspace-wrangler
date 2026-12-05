<p align="center"><img src="assets/concept.jpg" alt="Workspace Wrangler: a cowboy on a robot bronco lassoing notification bells, chat bubbles and browser windows" width="760"></p>

# Workspace Wrangler

> Windows only (Windows Terminal, PowerShell 5.1 and Claude Code). Issues and ideas welcome.

**Tame your sea of projects and terminals, and restart your whole workday in one click.**

A small picker that lists your project folders (newest activity first) and opens each one as its own [Windows Terminal](https://aka.ms/terminal) window: a [Claude Code](https://claude.com/claude-code) session that resumes your last conversation, plus a shell tab with `git status`, already in the right folder and color-coded.

- **Start the day in one click:** right-click the list > **Reopen last session** launches the projects you launched last time.
- **Always know what's open:** the picker marks projects that already have tabs open; **Switch** jumps to the right window, **Launch** never duplicates one.
- **See where things stand:** last activity, branch, dirty/clean and a link to each repo's remote.
- **Free up disk space:** right-click > **Delete local copy...** (or **Settings > Free up space...** to list old, clean, pushed projects) checks that everything is on the remote, shows the exact delete command, and removes the folder in the background only after you type a confirmation.
- **Do the chores:** open projects in your IDE, create repositories on GitHub / GitLab / Azure DevOps, cascade all windows with a hotkey.

## Take a look

![A short demo: filter, check three projects, Launch, and each opens in its own color-coded terminal window](docs/images/demo.gif)

![The picker with open projects shown in green](docs/images/picker.png)

![Three color-coded Windows Terminal windows cascaded so every title bar shows](docs/images/cascade.png)

More in the [tour](docs/tour.md). To try it without pointing it at your own projects, run `.\tools\New-DemoWorkspace.ps1 -Launch`: it builds a throwaway workspace of fake projects with its own settings, and removes cleanly with `-Remove`.

## Install

**Requirements:** Windows 10/11, [Windows Terminal](https://aka.ms/terminal), the built-in Windows PowerShell 5.1, [Claude Code](https://claude.com/claude-code) (`claude` on PATH), [Git](https://git-scm.com/download/win) and [Visual Studio Code](https://code.visualstudio.com/). The installer checks for Git and VS Code and stops with instructions if either is missing. Optional: `gh` / `glab` / `az` only for creating remote repositories.

1. Download **Source code (zip)** from the [latest release](https://github.com/dstaulcu/workspace-wrangler/releases/latest) and extract it somewhere permanent (for example `C:\tools\workspace-wrangler`). Or clone: `git clone https://github.com/dstaulcu/workspace-wrangler.git`.
2. In that folder, run:
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-Shortcut.ps1
   ```
   This puts one **Workspace Wrangler** shortcut on your Desktop. To pin it to the taskbar, add `-StartMenu`: it also creates a Start Menu shortcut, and right-click > **Pin to taskbar** there gives a taskbar button with the Wrangler icon (Windows has no supported way for a script to pin for you). Run it again after updating from an older version so the shortcut carries the icon identity.
3. Double-click **Workspace Wrangler**. Each subfolder of your projects folder is a project (you can use several folders; they merge into one list). The first time, the picker asks where your projects live: it suggests the folders your tools already use (where you opened projects in Claude Code or VS Code, found by reading their local history files; nothing is sent anywhere) and common ones such as `~\source\repos` or `~\src`, or you can **Browse...** to any folder, and it remembers the answer. Change them later under **Settings > Projects folders...**.

To try it without installing: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Start-App.ps1`.
**Update:** the picker offers new releases itself (see below). **Uninstall:** `.\Uninstall-App.ps1` (add `-WhatIf` to preview, `-RemoveSettings` to also delete settings).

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

- **New repositories start on `main`.** The Git menu's init, **+ New project** and **Create remote repository** use `git init -b main` (set `defaultBranch` in `config.json` to change it; your own git `init.defaultBranch` wins).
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

Cost is off by default; turn it on under **Settings > Show project cost**. Then a **Cost** column appears with each project's estimated API-equivalent Claude Code cost; hover a value for sessions, the last 7 and 30 days and the cost by model. It is computed from the session files Claude Code keeps under `~\.claude\projects` (read-only, local, nothing is sent; subagents included). The Wrangler keeps only token counts and model names in its own `costs.json`, so totals survive Claude Code deleting old sessions. Prices are list prices from `assets/model-prices.json` (add or change models in `~\.config\workspace_app\model-prices.json`); a `~` before an amount means some models are not in the table yet. It is an estimate of what the tokens would cost at API prices, not what a subscription plan bills. Turn it on or off under **Settings > Show project cost**.

```mermaid
flowchart LR
  T["Claude Code session files<br/>~/.claude/projects"] -->|"read-only"| S["Wrangler scanner"]
  S --> L[("costs.json<br/>token counts per day and model")]
  L --> C["Cost column"]
  T -.->|"deleted after cleanupPeriodDays"| X["gone"]
```

The ledger is a small aggregate, so the raw files are only needed until they have been scanned once. [How it works, what is kept and dropped, and what that means for retention](docs/data-flow.md).

**Settings > Claude Code data health...** shows how long Claude Code keeps its session history (default 30 days, then it deletes them) and whether telemetry is on (names only, never endpoints). It explains what each retention length means for cost, resuming old sessions and any future usage review (see the [data flow](docs/data-flow.md)), and, only after you confirm and with a `settings.json.bak` backup, can set that one key. It never changes telemetry.

## Claude status (optional)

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
- **Archive first**: something git cannot restore stops a plain delete (uncommitted work, a stash, unpushed commits, no remote, untracked files, a plain non-git folder). **Archive selected...** zips the folder (a zip is one file, which is what a file-count quota needs) next to it (in the folder that holds the project; set `archiveFolder` or choose another folder in the Archive window to collect them elsewhere), reads every file back out of the zip, re-counts the source, and only then calls the zip good. The row becomes Safe and **Delete selected...** removes the original with the usual confirmation; the restore command (`Expand-Archive ...`) is shown there, in the log and inside the zip.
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

## Updates

On startup the picker checks GitHub **releases** (at most daily, without slowing startup; nothing happens until a release is published). When a newer one exists you can click **What's new**, **Update now** (in place, with backup and rollback; settings are kept) or **Skip this version**. After an update it offers to open the [changelog](CHANGELOG.md), which is also under **Settings > Changelog**. Turn the check off with `checkForUpdates: false`.

## Command line

Handy for per-project shortcuts and quick checks (no picker; open projects are focused instead of launched again):

```powershell
$s = '.\Start-App.ps1'
powershell.exe -NoProfile -File $s -Project a,b          # launch these projects
powershell.exe -NoProfile -File $s -Project a,b -DryRun  # print the wt command instead
powershell.exe -NoProfile -File $s -Focus a              # raise a's open tab
powershell.exe -NoProfile -File $s -Cascade              # cascade all open workspaces
powershell.exe -NoProfile -File $s -List                 # projects as JSON
powershell.exe -NoProfile -File $s -CleanupScan          # projects whose local copy could be deleted, checked against their remotes (JSON, deletes nothing)
```

Also: `-All -Top N`, `-Root`, `-Filter`, `-Fresh`, `-NoShell`, `-NoDiff`, `-NoColor`, `-Picker Grid`, `-Window <id>`, `-CheckUpdate`.

## Configuration

Settings live outside the repo in `~\.config\workspace_app\` (`config.json` global defaults, `presets.json` per-project tabs and arguments, `state.json` and `layouts.json` written for you), so updates never touch them. Precedence: command-line switch > per-project preset > `config.json`. Full reference with every key: **[docs/configuration.md](docs/configuration.md)**; JSON schemas give editors hover help.

## Safety

Launching never modifies your projects; the app writes only its own files in the settings folder. The only network calls are the update check (one read of the public releases list), the Git actions you confirm (create remote, push) and, only when you open **Settings > Remote audit...**, read-only `gh` queries for open pull requests and issues. The **Git** menu, **New project**, **Rename project** and **Delete local copy** are the only things that change your files, and only after you confirm (deleting asks you to confirm in a window that shows the exact command, never deletes anything with unsaved or unpushed work, and re-checks right before it runs); it uses your existing `gh` / `glab` / `az` sign-in and never sees a token.

## More

- Ideas: macOS/Linux terminals, other agent CLIs, saved sets of projects, a test suite.
- [MIT license](LICENSE)
