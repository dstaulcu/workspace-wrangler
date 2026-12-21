# Configuration reference

Three small files, each with one job:

```mermaid
flowchart LR
    CFG["config.json<br/>global defaults"] --> RUN(("Run"))
    PRE["presets.json<br/>per-project overrides"] --> RUN
    STA["state.json<br/>last session<br/>(auto-written)"] --> RUN
    CLI["Command-line switches"] --> RUN
```

Precedence: command-line switch > per-project preset > `config.json`.

All three files live in `~\.config\workspace-wrangler\` (outside the repo, so updates never touch them; files from older versions next to the script are moved there on first run). Open `config.json` or `presets.json` from the picker with the **Settings** button, which creates them from [`config.example.json`](../config.example.json) / [`presets.example.json`](../presets.example.json) if missing. Changes apply the next time the picker starts. Both files have JSON schemas ([`config.schema.json`](../config.schema.json), [`presets.schema.json`](../presets.schema.json)) (`config.example.json` already references its schema; for `presets.json` map `presets.schema.json` in your editor's JSON settings) so editors like VS Code give hover help and validation. To use a different settings folder (a portable setup, or the demo workspace from `tools/New-DemoWorkspace.ps1`), set the `WORKSPACE_APP_CONFIG` environment variable to its path before starting the picker.

## `config.json`

| Key | Type | Default | Meaning | Override |
|---|---|---|---|---|
| `roots` | string[] | `[]` | Folders whose subfolders are the projects; several can be used at once and are merged into one list. Takes precedence over `root`. Set from the first-run dialog or **Settings > Projects folders...** (which also writes `root`). If a project folder name appears in more than one folder, the later ones are shown as `name (parentfolder)`. | `-Root a,b` |
| `root` | string | `C:\code` | The single projects folder, used when `roots` is empty (older configs keep working). | `-Root` |
| `projects` | string[] | `[]` | Individual folders that are projects themselves (not parents of projects), added to the list in addition to `roots`; handy for a one-off project in another place. Ignored when `-Root` is given. | |
| `showStatus` | bool | `true` | Show the Status column: whether Claude in each open project is `working`, `needs you` (waiting for a permission, an answer or a plan approval) or `done`, and for a project that is no longer open how its last session ended (`exited`, `closed` or `ended mid-turn`). Claude sessions launched by the app start with `--settings <settings folder>\status-hooks.json` and `WORKSPACE_APP_PROJECT` set, so a few Claude Code hooks run `Write-ClaudeStatus.ps1`, which writes a tiny file per project to `status\` in the settings folder. Claude Code's own `settings.json` is not changed; nothing is sent anywhere. Projects already open report after their next launch. **Settings > Show Claude status** sets it (asks first). Adds `claudeStatus` (`working`, `waiting`, `done`) to `-List` when true. | |
| `compileCache` | bool | `true` | Compile the C# helpers once into `cache\types-<hash>.dll` in the settings folder and load that on later starts (about 0.5 s faster). If loading fails (policy, read-only profile) the app compiles in memory as before and writes `cache\unusable.txt` so it does not retry until the next version. `false` never writes or loads a DLL. Delete the `cache` folder to reset | none |
| `statusNotify` | bool | `true` | With `showStatus` on: a Windows notification when an open project changes to `needs you` or `done`; click it to switch to that project. **Settings > Notify when a project needs you** sets it. | |
| `speakStatus` | bool | `true` | With `showStatus` on: say aloud, with the built-in Windows speech engine, when an open project changes to `needs you` or `done` (same events and same "not the one in front" rule as the notification; either, both or neither can be on; it also says "Yee-haw!" when the picker opens). **Settings > Speak status changes** sets it. | |
| `speakVoice` | string | `""` | The installed voice that reads the announcements; empty = the Windows default. A voice that is no longer installed falls back to the default (noted in `app.log`). **Settings > Voice...** sets it, with a Test button. | |
| `skipForeground` | bool | `false` | Stay quiet (no notification, no speech) for a project whose terminal is the window in front. Off by default, so you hear about every change. **Settings > Skip the project in front** sets it. | |
| `top` | int | `0` | Show only the N most recent; `0` = all (with `-All`: how many to launch, `0` = 15) | `-Top` |
| `ignore` | string[] | `[]` | Folder names to leave out of the list (the name only, so it applies in every projects folder). Right-click a project > **Hide from list** adds to it; **Settings > Hidden folders...** shows them again. Nothing in the folders changes. | `-Ignore` |
| `noiseDirs` | string[] | `.git`, `node_modules`, `.venv`, ... | Directories skipped when scanning a non-git project for its newest file | none |
| `maxScanFiles` | int | `5000` | Max files examined per non-git project | none |
| `maxScanDepth` | int | `6` | Max folder depth of that scan | none |
| `picker` | `Forms` \| `Grid` | `Forms` | Picker UI | `-Picker` |
| `shell` | bool | `true` | Open a shell tab per project | `-NoShell`, preset |
| `gitBash` | bool | `true` | Also open a Git Bash tab (`bash.exe --login -i` from Git for Windows, titled `bash:<project>`) per project | preset, Launch options |
| `gitToolsOnPath` | bool | `true` | Add Git for Windows' Unix tools (`usr\bin`: ssh, less, grep, ...) to the end of `PATH` in the shell tab, so Windows' own `find` / `sort` still win | |
| `gitBashPath` | string | `""` | `git-bash.exe`, `bash.exe` or the Git folder, when Git is not found automatically (git on PATH, then `Program Files\Git`) | |
| `diff` | bool | `true` | Run `git status -sb; git diff --stat` in git shell tabs | `-NoDiff`, preset |
| `tabColors` | bool | `true` | Color tabs by project name | `-NoColor`, preset `tabColor` |
| `gitInfo` | bool | `true` | Show branch / state / remote columns | none |
| `checkForUpdates` | bool | `true` | Look for a newer GitHub release on startup and offer to update | none |
| `updateCheckHours` | number | `24` | Minimum hours between automatic update checks | Settings > Check for updates now |
| `updateRepo` | string | `dstaulcu/workspace-wrangler` | GitHub `owner/repo` whose releases are checked (for forks) | none |
| `arrangeOnLaunch` | bool | `true` | After launching 2+ projects, arrange the new windows on the primary screen | none |
| `keepDesktopIconsClear` | bool | `true` | Arranged windows start at desktop-icon row 2, column 2 (first column/row of desktop icons stay visible) | none |
| `windowWidth` / `windowHeight` | int | `1100` / `750` | Default window size in pixels for Cascade and Reset window size (clamped to the screen) | none |
| `arrangeStyle` | `cascade` \| `grid` \| `columns` \| `rows` | `cascade` | How windows are arranged (overlapping cascade, grid, side by side, stacked) | Arrange menu |
| `restoreLayouts` | bool | `true` | Put each project's new window where you last saved it (**Settings > Save window layout**; stored per monitor setup in `layouts.json`) | none |
| `gitOpsOrg` | string | `""` | Organization pre-filled as owner in **Git > Create remote repository on GitHub** (blank = your own account) | dialog |
| `gitOpsTargets` | array | `[]` | Entries for the **Git > Create remote repository** submenus: a string = GitHub organization, or `{ "provider": "gitlab", "owner": "group/sub", "host": "gitlab.example.com" }` (`github`, `gitlab` or `azure`; Azure owner = `org/project`) | submenu |
| `gitOpsVisibility` | `private` \| `internal` \| `public` | `private` | Visibility pre-selected in that dialog | dialog |
| `defaultBranch` | string | `main` | Branch name for new repositories created by the Git menu, **+ New project** and **Create remote repository** (`git init -b <name>`). git's own `init.defaultBranch` is ignored (a machine-wide setting often still says `master`). Existing repositories are never renamed. | |
| `refreshSeconds` | int | `60` | While the picker is open, re-check which projects have tabs open every N seconds (min 5; `0` = off) | none |
| `git` | string | `git` | git to use: a command on PATH, or the full path to `git.exe` (portable installs) | all git calls |
| `theme` | `system` \| `light` \| `dark` | `system` | Colors of the picker and its dialogs. `system` follows Windows (**Settings > Personalization > Colors > Choose your default app mode**) and switches open windows when you change it there; `light` or `dark` always uses that one. High contrast mode always wins. Message boxes and the folder and color pickers are drawn by Windows and keep its own look. | **Settings > Theme** |
| `archiveIdleDays` | integer 1-3650 | `7` | **Disk usage audit** > **Select idle projects** selects every project not used for at least this many days that can be archived or deleted. The window remembers the number you set. | |
| `cleanupDays` | integer 0-3650 | `90` | **Free up space** offers a project for deleting its local copy when it is a clean git repository with a remote and its last commit, file change and Claude Code session are all at least this many days old; `0` means any age (the **Any age** box in the window sets and remembers it). Also the idle time behind **Cleanup candidates** in the state dropdown and `-CleanupScan`. | |
| `quotaGB` / `quotaFiles` | number / integer | `0` | Your home folder's size and file-count quota (0 = unset). **Settings > Disk usage audit...** shows how much of it the project folders use. | |
| `archiveFolder` | string | empty | Where **Archive selected...** writes its zip files. Empty (default) = next to each project, in the folder that holds it (for `C:\code\foo`, `C:\code\foo-<date>.zip`). Answering "No = choose a different folder" in the Archive window sets it; use a folder outside your home folder (another drive or a share) to free quota, and clear it to go back to the default. | |
| `cleanupParallel` | integer 1-8 | `3` | How many folders **Delete local copy** removes at once (each is its own background `cmd.exe /d /c rmdir /s /q` process). | |
| `zoom` | integer 70-250 | `100` | Size of the picker and its dialogs in percent: text, buttons and layout together. Change it while the picker is open with **Ctrl+scroll** (or Ctrl+plus / Ctrl+minus, Ctrl+0 to reset); the picker saves the choice here. Terminal windows are not affected. | Ctrl+scroll |
| `hotkey` | string | `Ctrl+Alt+W` | Global hotkey while the picker is open: cascade all open workspace windows to the front (needs a modifier; empty = off) | none |
| `claudeVariants` | `{name, args}[]` | `[]` | Extra entries under right-click > Launch > Claude session; each starts Claude + shell with these arguments added (no double quotes), e.g. `{ "name": "Plan mode", "args": "--permission-mode plan" }` | menu |
| `ide` | string | `code` | Command the **IDE** button runs (VS Code by default; e.g. `cursor`, or a full path) | button |
| `ideArgs` | string | `-n` | Arguments before the folder (`-n` = new window per project) | button |
| `claudeArgs` | string | `""` | Extra `claude` arguments (no double quotes) | preset |

## `presets.json`

See [`presets.example.json`](../presets.example.json). An array of objects matched to projects by folder `name`; every other key is optional.

| Key | Type | Meaning |
|---|---|---|
| `name` | string | Project folder name (required) |
| `extraTabs` | `{title, path}[]` | Additional shell tabs in other folders |
| `launch` | `{exe, args[]}[]` | Extra apps started with the project |
| `claudeArgs` | string | Replaces the global `claudeArgs` for this project |
| `startupCommand` | string | Runs in the project's shell tab on launch (e.g. `npm run dev`) instead of the git summary; no double quotes |
| `urls` | string[] | http(s) addresses opened in your default browser each time the project is launched (not when an already-open project is just raised) |
| `shell`, `gitBash`, `diff` | bool | Override the global setting for this project |
| `tabColor` | `#RRGGBB` | Fixed tab color |
