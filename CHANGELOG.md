# Changelog

All notable changes to Workspace Wrangler. Newest first. The picker opens this file from **Settings > Changelog**
and offers it after an update. Add new entries under **Unreleased** as you work; rename that heading to the
version when you release.

Each project now opens a Git Bash tab too, the shell tab gets Git's Unix tools, and the Git menu can open Git GUI.
You can now have a Git Bash tab opened next to each project's Claude and shell tabs.

### Added
- **Git's Unix tools in the shell tab.** New setting gitToolsOnPath (on by default) adds Git for Windows' usr\bin (ssh, less, grep and friends) to the end of PATH in the shell tab, so they work there as in Git Bash while Windows' own ind and sort still win. No cmd layer: the tab is still plain PowerShell 5.1.
- **Open Git GUI (#50).** The Git menu (button and right-click) has a new **Open Git GUI** item that starts Git for Windows' Git GUI on the selected project for the advanced work Wrangler does not do (staging hunks, amending, history). It is a separate process; nothing is changed by Wrangler, and it says so in the status line when Git GUI is not found.
- **Git Bash tab (#49).** New setting `gitBash` is on by default (turn it off in config.json, or per project under Launch options > Git Bash tab) and opens a `bash:<project>` tab running Git for Windows' `bash.exe --login -i` in the project folder, inside the same Windows Terminal window. It is found from the git on PATH or `Program Files\Git` (`git-bash.exe` itself need not be on PATH); `gitBashPath` points at other installs. If Git for Windows is not found the tab is skipped with a warning.

## 3.0.1 - 2026-12-20
Spoken announcements are now on by default and include the project in front, and a brand-new project with a new remote now pulls cleanly the first time.

### Fixed
- **New project + new remote: the first `git pull` failed twice (#47).** Adding a remote now always sets the current branch to track `origin/<branch>`, even when nothing could be pushed, and **+ New project** has a new option, **Make an initial commit** (on by default with git init and a README), so the starter README is tracked and Create remote can push it instead of colliding with a README that arrives later. If git has no user name or e-mail set, the commit is skipped and the result says so.

### Changed
- **Speak status changes is on by default** (`speakStatus` defaults to true); turn it off under Settings > Speak status changes.
- **Announcements no longer skip the project whose terminal is in front.** New setting Settings > Skip the project in front (`skipForeground`, off by default) restores the old quiet behavior for both the notification and the speech.

## 3.0.0 - 2026-12-12
Adds optional spoken status announcements, and removes the project cost feature and everything that existed only to support it (a breaking change).

### Added
- **Spoken status announcements.** Settings > Speak status changes (on by default) reads aloud, with the built-in Windows speech engine, when an open project needs you or is done, the same events as the notification, with or without it. It also says "Yee-haw!" when the picker opens. Settings > Voice... lets you pick an installed voice and try it. Config: `speakStatus` and `speakVoice`.

### Removed
- **The Cost column and Settings > Show project cost.** The app no longer reads Claude Code's session transcripts, keeps a cost ledger, or shows prices. `showCost`, `costs.json` and `model-prices.json` are gone; an old `showCost` setting or a leftover `costs.json` is simply ignored (delete the file if you like). `costUsd` is no longer in `-List` output.
- **Settings > Claude Code data health... and the first-run "Keep Claude Code's session history?" question.** The app no longer changes `cleanupPeriodDays` in `~\.claude\settings.json`, so it never edits Claude Code's own settings.
- `docs/data-flow.md` (it described only the cost data).

### Unchanged
- The Status column and notifications, the Delete safety check (which reads Claude Code's settings and plugin lists, not session data), and `claude --continue` detection.

## 2.1.0 - 2026-12-10
Faster startup, safer updates and delete checks, and a list that opens on your real projects (archived zips are one click away).

Updating from 2.0.0 uses the old updater; the SHA-256 check applies to updates from this version on.

### Fixed
- **A project you archive and then delete now shows up as an archived row when the window closes,** without a manual Refresh. The Free up space / Disk usage audit windows now start the archive scan when they made zips.
- **A folder the audit window already deleted is no longer offered for deletion again** (clicking Delete a second time only logged a harmless "skipped" line).

### Changed
- **The list starts on "Not archived".** Archived zips are one click away (**All** or **Archived (zip)**), and the status line says how many are hidden.
- **Updates are verified.** A release made with `tools\New-Release.ps1` carries its zip and a SHA-256; Update now refuses a download that does not match, and removes files the new version no longer ships (backed up first).
- **The delete check no longer assumes "nothing refers to this folder" when it could not read Claude Code's settings.** It now warns that those files were not checked.
- **Every git call the app makes is hardened and a test keeps it that way;** more background failures are written to `app.log`.
- **Less duplicate work at startup** when the cost column is on.
- **Faster startup: the app's C# helpers are compiled once.** They are saved as a DLL in a `cache` folder inside the settings folder and loaded on later starts (about 0.4 s faster here). If the machine will not load it (a policy, a read-only profile) the app compiles in memory exactly as before and writes `cache\unusable.txt` so it does not retry until the next version. `compileCache: false` in config.json turns it off; deleting the `cache` folder resets it.
- Developers: the code is split from one 6,000-line file into lib\*.ps1 by area (behaviour unchanged); Start-App.ps1 is now the entry point.

## 2.0.0 - 2026-12-10
Version 2.0.0 moves the settings to a folder named after the app, starts faster on big folders, and makes archived projects easier to manage.

**Breaking:** settings now live in `~\.config\workspace-wrangler` (they are copied over from the old folder on first start; scripts or backups that point at `workspace_app` must be updated).

### Changed
- **The settings folder now carries the app's name.** It is `~\.config\workspace-wrangler` instead of the generic `workspace_app`, so you can tell whose it is. On the first start your existing settings are copied over (the old folder is left as a backup; delete it when you like). A fork's folder follows its own `assets\brand.json` name, or an optional `configFolder` there. **Uninstall-App.ps1 -RemoveSettings** removes the new and the old folders.
- **Faster startup on large folders.** The picker now reads each repository's remote and default branch straight from its .git folder and remembers commit times in acts-cache.json (in the settings folder), so an unchanged repo costs one git call instead of four. A 1,000-project test workspace went from 40 s to 21 s for a second start. Delete acts-cache.json to rebuild it.
- **One row per archived project.** Several zips of the same project now show as one row ("name (archived, 3 zips)"); Restore uses the newest, Remove archive sends all of them to the Recycle Bin.
- **Restore no longer freezes the window.** It runs in the background and the status line shows progress.
- **Safer startup and updates.** Every git call the app makes on your folders now ignores a repository's own fsmonitor setting, and an update refuses a release zip that contains unsafe paths. Restore, Remove archive and several background failures are now written to `app.log`.
- **Screen reader names** on the main buttons, lists and boxes.
- Developers: automated tests (`tests\Invoke-Tests.ps1`) with a GitHub Actions workflow, `.gitattributes` for LF line endings, `tools\New-Release.ps1`, and the state filter is addressed by key rather than position.

### Added
- **A "Not archived" filter.** The state dropdown has a new entry that hides archived (zip) rows and shows only real projects.
- **Remove archives you no longer need.** Right-click one or more archived (zip) rows and choose **Remove archive...**: the zip files are moved to the Recycle Bin after a confirmation that warns when a zip is the only copy of a project.

### Fixed
- The status line after choosing a filter said things like "31 of 7 project(s) shown" once archived (zip) rows were listed. It now counts projects and archived zips separately, e.g. "7 of 7 project(s) shown, 24 of 24 archived zip(s)".

## 1.21.0 - 2026-12-10

### Added
- **Batch archive: select every idle project.** The Disk usage audit window has a days box and a **Select idle projects** button that selects all projects not used for that many days (default 7, setting `archiveIdleDays`, remembered from the window) that can be archived or deleted; then use Archive selected... or Archive, then delete... Nothing runs by itself.
- **Archive and delete in one step.** The Free up space and Disk usage audit windows have an **Archive, then delete...** button: it zips the selected folders, verifies the zips, then opens the usual delete confirmation for the ones that became safe. Nothing is deleted before you confirm there, and every existing check still runs.

## 1.20.2 - 2026-12-10

### Fixed
- **New projects start on `main` even when git is configured for `master`.** The Git menu's init, + New project and Create remote repository now always use the `defaultBranch` setting (default `main`); git's own `init.defaultBranch` is no longer consulted. Archived projects also show in the list at startup, without clicking Refresh.

## 1.20.1 - 2026-12-09

### Fixed
- **Archived projects can no longer be launched or opened by mistake, and a new project is selected reliably.** Fixes found in a review of 1.20.0.
  - IDE, Launch and Switch ignore archived (zip) rows, even after Select all.
  - Creating a project while a refresh is running still selects it afterwards.
  - A failed restore leaves `<name>.restoring` behind, which is no longer listed as a project; the window cannot be closed while a restore is writing.
  - The Restore menu entry also shows when an archived row is selected together with real projects, and says so when several archived rows are selected.
  - The Free up space "Any age" box follows the days box (0 ticks it), and ticking it during a delete says to press Check again afterwards.
  - The one-off "select" request saved by New project is cleared on disk straight away.

## 1.20.0 - 2026-12-09

### Added
- **Free up space can now offer projects of any age.** Tick **Any age** in the Free up space window to list every project that is safe to delete, not just the ones idle for 90 days or more; the window remembers your choice. (#31)
- **Archived projects stay in the list, with a Restore action.** A zip the Wrangler made whose folder is gone now shows in the project list as `<name> (archived)` (and under a new **Archived (zip)** entry in the state dropdown). Right-click it and choose **Restore ... from its zip...** to unzip it back; it never overwrites, checks the file count against the archive's note and keeps the zip. (#32)

### Changed
- **The picker no longer restarts itself after most changes.** New project, Rename project, Show hidden folders and Settings > Projects folders now update the open list in place (a new project is selected, a renamed one keeps its place), instead of closing and reopening the window. Turning Cost or Status on or off, and installing an update, still restart. (#33)
- **Startup timing is logged.** `app.log` gets one line per start with the time spent on each stage (finding folders, reading git state, compiling the theme and hotkey code, building the window), so a slow start can be measured. (#33)

### Fixed
- The menus did not follow the starting zoom level when the picker opened at a zoom other than 100%.
- **The README now reads in layers: everyday use first, then administrators, then developers.** Each layer makes sense without the ones below it.
  - Top: a one-sentence summary, what it does in everyday words, and three steps to get started. Administrators get install, update and remove, a settings table with defaults (and what is off by default), a table of what the app reads, writes and sends, and troubleshooting. Developers get the pipeline, six sequence diagrams (launch, Claude status, delete, archive, remote audit, update check), the repo layout, test commands and the release process.
  - Corrected: Delete no longer needs a typed phrase (a tick box), the Status column is no longer called optional, `-RemoteScan` is listed with the other switches, and `statusNotify` is in the settings reference. Settings folder name fixed in `CLAUDE.md` (`workspace_app`).

## 1.19.1 - 2026-12-05

### Fixed
- **Remote audit window: mixed text sizes and greyed rows.** At zoom levels other than 100% some rows were drawn in a smaller font, and rows that had finished checking stayed grey. Rows now follow the zoom and use the normal text colour (orange, red and grey are kept for needs attention, cannot read and quiet).

## 1.19.0 - 2026-12-05

### Added
- **Remote audit: what is waiting on your projects' remotes.** **Settings > Remote audit...** asks GitHub (read-only, through the `gh` CLI, only when you open it) for the open pull requests and issues of every project's remote and lists the projects that need you first: reviews requested of you, your own pull requests with changes requested, merge conflicts or failing checks, and issues assigned to you, plus open counts, the oldest item's age and the local uncommitted/unpushed state. Select a project to see its items; double-click one to open it. GitHub remotes only. `-RemoteScan` prints the same as JSON.

## 1.18.0 - 2026-12-05

### Added
- **How a closed project's last Claude session ended.** With **Settings > Show Claude status** on, the Status column of a project that is no longer open now says **exited** (Claude was exited normally), **closed** (its window was closed between turns) or **ended mid-turn** (in orange: Claude was still working or waiting when the session stopped, for example a window closed or a process killed mid-turn, so its last edits may be half done). Hover it for when it ended and why, and pick **Ended mid-turn (Claude)** in the state dropdown to list just those. The status hooks now also run at session start, and the status file is kept after the session ends instead of being deleted. Projects report this from their next launch. (#23)

## 1.17.0 - 2026-12-05

### Added
- **Disk usage audit and archive, for a home folder with a size or file-count quota.** **Settings > Disk usage audit...** lists every project, biggest first, with size, file count and last use, and a verdict: delete the local copy (Safe/Review), **Archive first**, or Blocked. **Archive selected...** (also in the delete window) zips the selected folders on a background thread, by default next to each project (or into your `archiveFolder`; the window warns when that is inside your home folder), reads every file back out of the zip, re-counts the source and only then accepts it; the row then becomes Safe and Delete selected removes the original through the usual confirmation, with the zip as the way back (`Expand-Archive` command shown and logged, and written inside the zip). This covers folders git cannot restore: uncommitted work, stashes, unpushed commits, no remote, untracked files, plain non-git folders. Blocked stays blocked (open tab, Claude Code references, outside your projects folders). Links are not stored. The detail pane lists the rebuildable folders inside each project (`node_modules`, `.venv`, `target`, ...) with size and file count. New settings `quotaGB`, `quotaFiles` (show how much of the quota the projects use) and `archiveFolder`. `-CleanupScan` also reports `archivable` and the rebuildable size.
### Fixed
- **The Cancel button of the delete confirmation window was below the window edge.** It now sits beside Delete (Esc and Enter always cancelled).

## 1.16.0 - 2026-12-05

### Added
- **Free up disk space: delete the local copy of a project that is safe on its remote.** Made for a home folder with a quota. **Settings > Free up space...** lists projects that are clean git repositories on a remote and have not been used for `cleanupDays` days (default 90; the last commit, the last file change and the last Claude Code session all count), checks each against its remote in the background, and marks it **Safe**, **Review** or **Blocked** with the reason. **Right-click a project > Delete local copy...** does the same for the rows you choose, and **Cleanup candidates** in the state dropdown narrows the main list to the likely ones.
  - Blocked, with no override: uncommitted or untracked files, stashes, commits the remote does not have (compared with what the remote has right now, via the read-only `git ls-remote`; **Fetch + check again** brings in a remote that moved ahead), other worktrees, a repository inside the folder, an unreachable remote, an open terminal tab, a link or a folder that is not directly inside one of your projects folders, this app's own folder and settings, and anything Claude Code refers to by path: a plugin marketplace installed from the folder (with the plugins from it), hooks or settings in `~\.claude\settings.json`, or another project's `.claude\settings.json` / `.mcp.json`. Review (you must accept): ignored files such as `.env`, keys and local databases, local tags the remote lacks, and a repository with no remote at all ("Only copy": cannot be restored, the confirmation says so and shows no clone command).
  - Nothing is deleted without a confirmation window that shows the exact command (the same text is what runs), the command to clone the folder back, and every check behind it; if there are warnings you tick a box saying you have read them to enable Delete, and Enter and Esc both cancel. Each folder is checked once more right before it is removed, including a quick rename of the folder and back to catch one that an editor, terminal or other program still has open.
  - Deleting never blocks the picker: each folder goes to its own `cmd.exe /d /c rmdir /s /q "\\?\<folder>"` process, `cleanupParallel` (default 3) at a time, after which the folder is confirmed gone (the exit code of `rmdir` cannot be trusted with very deep folders). Junctions and symlinks inside are removed as links, never followed. Each deletion and its restore command is written to the log. Claude Code's saved conversations are left alone, so a clone to the same path resumes them.
  - `-CleanupScan` prints the same assessment as JSON without a window and deletes nothing. New settings `cleanupDays` and `cleanupParallel`.
  - Not covered by the checks: files marked assume-unchanged or skip-worktree, and local-only edits to `.git/config` or hooks. Repositories whose remote is a local path are not listed as candidates automatically (right-click still works).

### Changed
- **The Claude Status column is now on by default.** Anyone who had it switched off in `config.json` (`showStatus: false`) keeps it off; turn it off under Settings > Show Claude status.
- **First run no longer asks about cost.** Cost stays off until you turn it on under Settings > Show project cost. Instead, once, the picker asks whether to keep Claude Code's session history (sets `cleanupPeriodDays` to 90 in `~\.claude\settings.json` after you say yes, with a `.bak` backup and nothing else touched; skipped when it is already 90 days or more), because cost totals and later reviews read those files. Also under Settings > Claude Code data health.
- **The status line can no longer cover the buttons.** A long or multi-line message (a git error, "Launch failed: ...") used to grow the label downward over the button row and swallow clicks. It is now one fixed line that ends in "..." before the help links; the whole message is its tooltip, and clicking it opens it in a window with a Copy button.

## 1.15.0 - 2026-12-02

### Added
- **Claude status (opt-in).** **Settings > Show Claude status** adds a **Status** column: **working**, **needs you** (Claude is waiting for a permission, an answer or a plan approval) or **done**, for each open project, with a hover that says since when and what Claude is waiting for, a **Needs you (Claude)** entry in the state dropdown and sorting by status. A Windows notification says when a project needs you or is done (not for the project whose terminal is in front); click it to switch to that project's Claude tab, or turn it off under **Settings > Notify when a project needs you**. Claude sessions launched from the picker load a few Claude Code hooks from `status-hooks.json` in the settings folder (`claude --settings`), which run the new `Write-ClaudeStatus.ps1`; your Claude Code `settings.json` is not changed and nothing is sent anywhere. `-List` adds `claudeStatus`. New settings `showStatus` (default off) and `statusNotify`. Inspired by [Herdr](https://herdr.dev). (#17)

### Changed
- **No more check boxes in the project list.** Select projects by clicking rows (Ctrl-click and Shift-click for several, Ctrl+A for every row shown). Every button and the right-click menu act only on selected rows you can see: when the filter or the state dropdown hides a selected row, it is unselected. Before, a ticked project hidden by the filter stayed selected, so a right-click > Launch in a filtered view could also start sessions for projects you couldn't see. (#20)
- **Reopen last session replaces the pre-ticked rows.** Nothing starts out selected. Right-click the list (an empty part, or any row) > **Reopen last session** to launch the projects you launched last time; its tooltip lists them. A project made with **+ New project** is still selected when the list reloads, and no longer replaces your last session.

## 1.14.0 - 2026-12-02

### Added
- **Taskbar icon.** The picker now has its own taskbar identity, so its taskbar button shows the Wrangler icon instead of the PowerShell one. `Install-Shortcut.ps1` stamps the same identity on its shortcuts, so a shortcut pinned to the taskbar owns the running window. New `-StartMenu` switch also creates a Start Menu shortcut: right-click it > **Pin to taskbar** (Windows has no supported way for a script to pin to the taskbar itself). Re-run `Install-Shortcut.ps1` once after updating, and unpin and re-pin an older taskbar pin.

## 1.13.0 - 2026-12-01

### Changed
- **One picker at a time.** Starting the picker (Desktop or taskbar shortcut) while one is already open now raises and focuses that one, restoring it if it is minimized, instead of opening a second picker. A picker lost behind other windows is found again by clicking the shortcut. Launches with command-line switches (`-Project`, `-Filter`, `-Root` ...) and pickers on a different settings folder are not affected, and the picker's own restarts (after an update) still work.

## 1.12.0 - 2026-11-30

### Added
- **Hide a folder from the list.** Right-click a project > **Hide from list** leaves it out (several selected at once work too); it disappears at once and is remembered as `ignore` in `config.json`. **Settings > Hidden folders...** shows chosen folders again. Nothing in the folders changes, and the setting is by folder name, so a same-named folder in another projects folder is hidden too.

## 1.11.1 - 2026-11-29

### Fixed
- **Smoother zoom.** Painting is paused while a zoom step changes the font, layout and list, then each window repaints once, so zooming is no longer drawn in pieces.

## 1.11.0 - 2026-11-29

### Added
- **Zoom the picker.** Hold **Ctrl** and scroll the mouse wheel in the picker or any of its dialogs to enlarge or shrink the text, buttons and layout together (70% to 250%; Ctrl+0 resets, Ctrl+plus and Ctrl+minus work too). The size is remembered as `zoom` in `config.json`. The terminal windows are not affected.

## 1.10.1 - 2026-11-29

### Fixed
- **No leftover terminal window on launch.** With Windows Terminal as the default terminal, the Desktop shortcut left an empty "Workspace Wrangler" terminal window open behind the picker, because a hidden `powershell.exe` is not hidden there. The shortcut (and the restart after an update) now start PowerShell through `conhost.exe --headless`, which has no window at all. Run `Install-Shortcut.ps1` again to update an existing shortcut.

## 1.10.0 - 2026-11-27

### Added
- **Dark mode.** The picker and its dialogs (New project, Rename, Launch options, Create remote, Add remote, Projects folders, Data health, About) now follow Windows' app mode (**Settings > Personalization > Colors > Choose your default app mode**): dark backgrounds, text boxes, buttons, drop-down lists (including their arrow and open list), list and column headers, menus, tooltips and a dark title bar (with bright caption text on Windows 11). Change the Windows setting while the picker is open and it switches without a restart. The list's colors have dark versions too (open projects stay green, the Remote link stays blue, the branch cue stays orange), its grid lines are a dim gray instead of white, text boxes no longer light up in the accent color when focused, selected rows (one or many) get an even blue highlight with readable text, disabled buttons keep readable text, and the check boxes are drawn where Windows expects the click at any display scaling. Switching back to light restores every control's normal look.
- **Clear the filter** with the new **x** button beside the Filter box, or press Esc in the box (Esc in an empty box still closes the picker).
- **Settings > Theme** (Match Windows, Light, Dark), saved as the new `theme` setting in `config.json` (`system`, `light` or `dark`; default `system`). High contrast mode always wins over dark.

### Changed
- The help links at the bottom of the picker are labeled with the app's name ("Workspace Wrangler help:") so they don't read as help for the selected project.
- **Branding in one file.** The app's name, short name, tagline and repository now come from `assets/brand.json`, used by every window title, dialog, message, the help links, the update source and the Desktop shortcut's name. A fork rebrands by editing that file (and the art).

### Fixed
- **Unticking one project no longer unticks the others.** Windows toggles the box of every highlighted row when you click the box of a highlighted one, and every ticked row is highlighted, so unticking one unticked them all. A click on a check box now changes only that row.
- **Launch options** no longer logs an error when a project has no fixed tab color; the color swatch now shows the dialog's background in that case.

### Known limits
- Message boxes (confirmations, results) and the folder and color pickers are drawn by Windows and keep its own look. Tooltips on menu items stay light.

## 1.9.0 - 2026-11-27

### Added
- **Git > Push current branch to origin...** pushes the current branch after showing the project, the remote URL, the branch, how many commits will go and the exact command (`git push -u origin <branch>` the first time, `git push` after that). It is a plain push: never forced, no tags, no other branches. It is greyed out without an `origin`, refuses when there are no commits or nothing new to push, and when the remote rejects the push it stops and explains (the remote has newer commits; this app does not pull). Results use the same message box and `app.log` entry as the other Git actions.

### Changed
- The IDE entry on the right-click menu now shows the product name (for example **Open in Visual Studio Code**) instead of the command in `config.json` (`code`); the command is kept in the tooltip. Known commands (VS Code and Insiders, VSCodium, Cursor, Windsurf, Zed, Sublime Text, the JetBrains IDEs, Visual Studio, Notepad++, Emacs, Vim) get their product name; anything else shows the command name. The IDE button's result message uses it too.

## 1.8.2 - 2026-11-27

### Added
- **Branch name cue.** When a clone is on `main` but remembers origin's default branch as `master` (or the reverse), typically after renaming on only one side, the Branch cell turns orange and its hover explains which command fixes it (`git remote set-head origin -a`, or the fetch / rename / upstream sequence). It reads git's local `origin/HEAD` ref, so there is no network call; feature branches and matching repositories show nothing.
- README section **Branch names (main, not master)** with the policy and the exact host-side rename and local sync sequence.

## 1.8.1 - 2026-11-27

### Changed
- **Rename branch to main is now local-only and refuses when `origin` already has branches.** It no longer pushes anything. The host owns the default branch, pull request targets and branch protection, and pushing a second `main` next to an existing `master` splits the history. When `origin` has branches (or cannot be reached) it changes nothing and shows the safe sequence instead: rename the branch on the host (GitHub: Settings > Branches), then `git fetch origin --prune`, `git branch -m <old> main`, `git branch -u origin/main main`, `git remote set-head origin -a`. With no remote, or an empty one, it renames the local branch as before.
- **Create remote repository** warns, in the dialog summary, when the local branch is `master` (it becomes the host's default branch), and points to the rename item.

## 1.8.0 - 2026-11-27

### Added
- **Git > Rename branch to main...** renames an existing repository's current branch to `main` after showing the exact commands and asking. With no commits it only changes the branch name; with commits it runs `git branch -m <old> main`. If `origin` has the old branch, it also pushes `main` and sets it as upstream (the old remote branch is left in place, and you are told to switch the host's default branch and delete it when ready). It refuses when `main` already exists, when HEAD is detached, or when the branch is already `main`. The result message also says what happened on origin (nothing to rename when it has no branches yet, or when the old branch was never pushed).

## 1.7.2 - 2026-11-27

### Changed
- **New repositories start on `main`.** `git init` from the Git menu, **+ New project** and **Create remote repository** now use `git init -b main` instead of whatever git defaults to (often `master`). The name comes from the new `defaultBranch` setting; git's own `init.defaultBranch`, if you set it, still wins. Older git without `-b` falls back to a plain init plus renaming the empty branch. Existing repositories are not renamed.

## 1.7.1 - 2026-11-27

### Added
- `docs/data-flow.md`: diagrams of how the Cost feature reads Claude Code's session files, what it keeps in `costs.json` and what it drops, when the scan happens, and what that means for choosing `cleanupPeriodDays`; linked from the README's Project cost section.

## 1.7.0 - 2026-11-27

### Fixed
- **Creating a GitHub repository with visibility `internal` on a personal account** (which GitHub rejects) is now caught up front with a clear message, and the dialog will not accept it; error text from `gh`, `glab` and `git` no longer carries PowerShell's "At line:..." decoration.
- **Errors go to a log.** Failed Git actions are written to `app.log` in the settings folder. **Settings > Copy diagnostics** copies versions plus the recent log (user name and home folder masked) for pasting into an issue; **Settings > Open the log** opens it.
- **Git actions now always report their outcome.** Results of Git > Initialize / Create remote repository / Add existing remote used to appear only in the small status line, which the window overwrites when it is re-activated after a dialog, so a failed or successful action could look like nothing happened. A message box now shows the result (with the first lines of the tool's error and the exact command for a failed GitHub or GitLab create).

### Added
- **Project cost (opt-in):** an optional Cost column with each project's estimated API-equivalent Claude Code cost, computed from Claude Code's local session files (de-duplicated, subagents included) and kept in the Wrangler's own ledger (`costs.json`) so it survives Claude Code's cleanup. Prices live in `assets/model-prices.json` (override in `~/.config/workspace_app/model-prices.json`). Settings > Show project cost turns it on; Settings > Claude Code data health... shows retention/telemetry status and, after confirmation, can set `cleanupPeriodDays`. `-List` includes `costUsd` when enabled.

## 1.6.0 - 2026-11-26

### Changed
- **One selection instead of two.** Ticking a box and highlighting a row used to be separate (Launch used the ticked rows; Switch, IDE, Git and the right-click menu used the highlighted ones). They are now the same selection: ticking a box highlights the row, and Ctrl-clicking, Shift-clicking or Ctrl+A selecting rows ticks them. Every button and the right-click menu act on that one set, it survives filtering and sorting (the status line says how many selected rows the filter is hiding), and right-clicking an unselected row selects just that row first. The hint line and tooltips now teach Ctrl/Shift.

## 1.5.1 - 2026-11-26

### Fixed
- **Refresh now rescans your project folders.** A project folder created (or deleted) while the picker is open used to be missing (or stale) until you restarted it; Refresh now adds new folders, drops vanished ones and says so in the status line (for example "1 new, 0 gone"). It skips this when the list was narrowed with `-Filter`, `-Top` or `-Project`.

## 1.5.0 - 2026-11-26

### Added
- **Demo workspace:** `tools/New-DemoWorkspace.ps1 -Launch` builds a throwaway set of fake projects (dirty and clean repos, fake GitHub, GitLab and Azure remotes, two `api` projects) with its own settings and a stand-in for `claude`, so you can try the picker without touching your own folders; `-Remove` deletes it. It uses the new `WORKSPACE_APP_CONFIG` environment variable, which points the app at any settings folder.
- A screenshot tour (`docs/tour.md`, images in `docs/images/`), a short animated demo (`docs/images/demo.gif`) and a gallery in the README, all captured from the demo workspace.

## 1.4.0 - 2026-11-26

### Added
- **Several project folders.** `config.json` takes a `roots` list (the single `root` still works) and a `projects` list for individual folders that are projects themselves. The first-run dialog and **Settings > Projects folders...** now let you check several folders (with the optional, on-request folder suggestions), and everything merges into one list. If two projects share a folder name, the later one is shown as `name (parentfolder)`, so tab titles, presets and saved layouts stay unique. **New project** asks which folder to create the project in when you use more than one. `-Root a,b` accepts several folders too.

## 1.3.1 - 2026-11-26

### Fixed
- **First run now always asks where your projects are.** Previously the dialog only appeared if the default `C:\code` was missing or empty, so a fresh install on a machine that has `C:\code` silently used it. Now, when there is no `config.json` and no `state.json` (new install, or settings removed), the picker shows the folder dialog first, with the likely folders pre-listed. Existing installs are not asked again; cancelling the dialog asks again next time.
- **The folder dialog no longer scans anything on its own.** It explains what suggesting folders would read (the project list in Claude Code's `~\.claude.json`, VS Code's recent-folders list, and whether common folders like `code` or `src` exist; folder names only, nothing changed, saved or sent) and only does it when you click **Look for likely folders**; **Browse...** works without it. The dialog also shows the app's hat icon instead of the concept art, which looked poor at that size.

## 1.3.0 - 2026-11-26

### Changed
- **File names no longer carry the product name**, so a fork can rebrand without renaming files: `Start-WorkspaceWrangler.ps1` is now `Start-App.ps1`, `Uninstall-WorkspaceWrangler.ps1` is `Uninstall-App.ps1`, the tools are `tools/New-AppIcon.ps1` and `tools/New-ArtAssets.ps1`, and the images are `assets/app.ico`, `app.png`, `concept.jpg`, `mark.png`, `splash.jpg` and `social-preview.jpg`.
- Settings are copied once from `~\.config\workspace_wrangler` to `~\.config\workspace_app` the first time the picker starts (the old folder is left in place as a backup; `-List`, `-DryRun` and the other switches read it in place). `Install-Shortcut.ps1` re-points existing shortcuts at `Start-App.ps1` and gives them the new icon.
- Small `Start-WorkspaceWrangler.ps1` and `Uninstall-WorkspaceWrangler.ps1` stubs remain and forward to `Start-App.ps1` / `Uninstall-App.ps1`, so shortcuts, in-place updates and old habits from 1.2.x and earlier keep working. They will be removed in v2.
- `Uninstall-App.ps1` now matches only this folder's scripts when stopping pickers and deleting shortcuts, so an unrelated `Start-App.ps1` elsewhere is never touched.
- The app icon is redrawn in the concept art's palette (night sky, sunset glow, neon cyan, cyan visor). Small sizes (16 to 48 px) are drawn natively with bolder shapes instead of shrunk from the large drawing, and 20 and 40 px sizes were added for 125% display scaling, so the title bar and taskbar are crisp.

### Added
- **Branding:** concept art on the README, a **startup splash** shown while your projects are scanned, a rider mark in the first-run folder dialog, a redrawn app icon in the same night-sky/neon palette as the art, and an **About** box (Help links, or Settings > About Workspace Wrangler...) with the full art, version and links. The image prompt is kept in `docs/concept-art.md` as the baseline for future variations; `tools/New-ArtAssets.ps1` makes the smaller derived images.

## 1.2.2 - 2026-11-26

### Changed
- The **Rename project** dialog shows the same noun-verb naming tip as New project.

## 1.2.1 - 2026-11-26

### Changed
- The **New project** dialog suggests noun-verb names (gray example text in the name box and a short tip, e.g. `page-distill`). It is a suggestion only; any valid folder name still works.

## 1.2.0 - 2026-11-26

### Added
- **State filter** dropdown beside the filter box: show only dirty (uncommitted), clean, open, not-open or non-git projects. It combines with the text filter, which now also matches the branch.
- **Click a column header to sort** the list (click again to reverse); the header shows the direction.

## 1.1.2 - 2026-11-26

### Fixed
- **Refresh** no longer freezes the window: the git re-read runs in the background, the button is disabled while it works, and the list is re-sorted by the new activity times.
- Refresh no longer blanks the git columns when git info is off, and reports an error instead of claiming success when the check fails.

## 1.1.1 - 2026-11-25

### Changed
- **Refresh** now also re-reads each project's git branch, clean/dirty state, remote and last-activity time, not just which projects have tabs open.

## 1.1.0 - 2026-11-25

### Added
- **Launch options...** on the right-click menu: edit a project's `presets.json` entry from a dialog (Claude arguments, shell tab and git summary on/off, tab color) plus two new preset fields, **`startupCommand`** (runs in the shell tab, e.g. `npm run dev`) and **`urls`** (http/https addresses opened in your default browser each time the project is launched, not when an already-open project is only raised). Other keys in the entry (extra tabs, extra apps) are preserved.

## 1.0.0 - 2026-11-25

First stable release: no more `-experimental` suffix or pre-release flag. Everything since 0.6.1 ships in it.

### Added
- **New project** (a **+ New project** button beside the filter box, also on a right-click in empty space) and **Rename project** (right-click menu). New creates the folder in your projects folder with optional `git init`, README and open-in-IDE. Rename moves the folder together with its Claude conversation history, `presets.json` entry, saved window position and remembered selection, and refuses while the project has terminal tabs open. The dialog can also leave Claude a message ("I just renamed this folder from X to Y, please update artifacts as appropriate", editable) that is sent once as the first message of the project's next launched Claude session. Both ask first and reload the list.
- **Claude session** choices under right-click > Launch: continue the last conversation, pick one to resume (`claude --resume`), start fresh, plus your own variants from the new `claudeVariants` setting (the example config has *Plan mode*).
- **Right-click menu on a project** with submenus: **Launch** (Claude + shell, Claude only, shell only, fresh session, new window even if open), **Switch** (Claude tab or shell tab), **IDE** (open in your IDE, open in File Explorer, copy path) and **Git** (the same items as the Git button). Launch, Switch and IDE act on all highlighted projects.
- **First-run folder prompt:** if the projects folder (default `C:\code`) is missing or empty, the picker asks where your projects live instead of exiting silently. It suggests the folders your tools already use (the parents of projects you opened in Claude Code, read from `~\.claude.json`, and in VS Code / Cursor / VSCodium, read from their `storage.json`; most opened projects first) plus common names like `~\source
epos`, lets you Browse, and saves the answer as `root` in `config.json`. **Settings > Change projects folder...** does the same later. Agent mode never prompts; it now says how to set `root`.

### Fixed
- **Right-click Switch, Launch and Git submenu items did nothing or got scrambled arguments** (their handlers lost their variables and passed their arguments as one array); they now work.
- **Presets:** with two or more entries in `presets.json`, each project's lookup returned all of them mixed together, so its `shell`, `diff`, `claudeArgs` and tabs came from the wrong entries. Each project now gets only its own preset.

### Changed
- Removed the **Keep open after launch** checkbox and the `keepOpen` setting: the picker always stays open after launching. (An old `keepOpen` in your `config.json` is ignored.)
- Dropped the "agent mode" framing: the README section is now a short *Command line* section, and `CLAUDE.md` no longer requires the command-line switches to stay UI-free (they just must not block on dialogs). All switches still work.
- Removed the **Fresh sessions (no --continue)** checkbox from the picker; right-click > **Launch > Claude session** covers it per launch (`-Fresh` still works on the command line).
- The cascade hotkey now also places the Wrangler: top aligned with the first window and just right of the last one (against the right edge of the screen if there is no room), keeping its own size, so it is never buried behind the cascaded windows.
- **Faster startup** (about 3.3 s to 1.5 s on a 33-project folder): each project's last-active time and git info are now gathered in parallel, and git info needs two git calls per repository instead of four or more. Results are identical.
- Every control now has a tooltip: dialog fields and buttons, the update notice, the help links, and the Arrange, Settings and Git menu items (including the provider submenus).

## 0.6.1 - 2026-11-24

### Changed
- The cascade hotkey (default **Ctrl+Alt+W**) is now built into the picker and works while it is open, so there is no second shortcut file or icon. Pressing it cascades every open workspace and brings the Wrangler itself up on top. Set `hotkey` in `config.json` to change it (needs a modifier; empty = off). The status bar says so if another program already owns the key. `Install-Shortcut.ps1` removes the *Wrangler - Cascade windows* shortcut that v0.6.0 created, and its `-Hotkey` / `-NoHotkey` switches are gone.
- The hotkey is shown in the picker: in the hint line, on the **Arrange** tooltip and next to **Cascade** in the Arrange menu.

## 0.6.0 - 2026-11-24

### Added
- **IDE button:** opens every checked and highlighted project in your IDE, one window per project (`ide`, default `code`; `ideArgs`, default `-n`).
- **Create remote repository** now supports GitHub (`gh`), GitLab (`glab`) and Azure DevOps (`az repos`) as submenus, plus **Add existing remote URL...** for any host. Configure the entries with `gitOpsTargets` (replaces the unreleased `gitOpsOrgs`).
- **Hotkey:** `Install-Shortcut.ps1` creates *Wrangler - Cascade windows* (default Ctrl+Alt+W) that finds open workspaces, restores minimized ones, cascades them and brings them to the front. Same action: `-Cascade`.
- `git` setting: point at a portable `git.exe` that is not on PATH.
- `Install-Shortcut.ps1` checks that Git and Visual Studio Code are installed and stops with instructions if not (`-SkipPrereqCheck` overrides).
- This changelog, linked from Settings and offered after an update.

### Changed
- README simplified and install steps added; the configuration reference moved to `docs/configuration.md`. Release notes now carry install instructions (`tools/release-install.md`).

### Fixed
- Azure DevOps SSH remotes now produce a working web link.

## 0.5.0 - 2026-11-24

### Added
- Renamed to **Workspace Wrangler** (`Start-WorkspaceWrangler.ps1`); `Install-Shortcut.ps1` retargets shortcuts that still use the old script name.
- **Updates from GitHub releases:** non-blocking check at startup, an update bar with What's new / Update now / Skip this version, in-place install (git fast-forward or zip) running in the background with rollback, and `-CheckUpdate` for agents.
- Cowboy-hat icon and `Uninstall-WorkspaceWrangler.ps1` (supports `-WhatIf`).

### Changed
- Pinning was removed; the list is always ordered by newest activity.

## 0.4.0 - 2026-11-24

### Added
- Window arrangement: cascade on launch, **Arrange** button (cascade, grid, side by side, stacked, reset size), saved layouts per monitor setup, `keepDesktopIconsClear`.

## 0.3.1 - 2026-11-24

### Added
- Background refresh of open-project detection (`refreshSeconds`).
### Changed
- README rewritten around the "restart your workday in one click" idea; specs refreshed.

## 0.3.0 - 2026-11-24

### Added
- Remote column for any git host; settings moved to `~\.config\workspace_picker\` (later `workspace_wrangler`); one terminal window per project; compact tab titles `cc:` / `sh:`; launching an open project focuses it (Shift+Launch opens a new copy).

## 0.2.0 - 2026-11-24

### Added
- Persistent picker with open-project detection and **Switch**; `-Focus`; `running` in `-List`; clickable GitHub column.

## 0.1.0 - 2026-11-24

- First experimental release: discover projects, pick, launch Claude Code and shell tabs in Windows Terminal.
