# worktree-setup: start every new worktree session on the latest base branch. Plan

**Where this stands:** approved 2026-12-03, tasks 1 to 4, with the recommended answer to open questions 1 to 3
/ done: Tasks 1 to 4 before merge; next: ship gate, then the after-merge checklist
/ blocked on: nothing

**Divergence, from the ship gate's reviews:** the fast-forward empties the branch's own merge options and uses the default merge strategy; the fetch names its own destination and needs the usual `origin` mapping; a default branch name git does not accept counts as none; the line never prints the default branch's name (approved 2026-12-07), so `origin/<base> is <sha7>` reads `origin's default branch is <sha7>`, and `not <base>`, `ahead of origin/<base>` and `no local copy of origin/<base>` say `the default branch` instead; a worktree in the middle of a rebase, am, bisect or revert is left alone, with that reason printed; migration folders match in any case and the printed path is cleaned. Tests 41 to 54.

**Why a plan:** the operator asked for one, and a trust boundary moves: base-branch content now lands, and its Makefile runs, before a person reads it. That also requires the design review.

## Intent

**Goal:** when a new Claude Code session starts in a linked git worktree, bring that worktree and the repository's main folder up to the remote's default branch (the base), before the repository's own setup runs.

**Decided already:** update both folders. Branch `feat/auto-update-base`. Delivery through `/qed:ship`; no merge without the operator.

**Exclusions:** no change to Codex hooks, to the operator's other repositories, or to the operator's settings. No migration is ever run.

**Acceptance criteria (verbatim):**
1. Update on startup only. On resume, update nothing.
2. Update the worktree only if it has no edits, untracked files, or commits of its own. Keep its branch name. Handle detached HEAD.
3. Update the main folder only if it is on the base branch, and only by fast-forward. Never stash, reset, clean, force, or switch branches there. Git must refuse to overwrite local files. Unrelated untracked files must not block the update.
4. If offline, slow, locked, or missing a default branch: warn in one line, exit 0, and let the session start. Limit the fetch time and never ask for credentials.
5. Update before running make worktree-setup.
6. Never run migrations. Warn when the main folder receives new ones.
7. Sessions started in a plain checkout behave as they do today.
8. Write tests first. Break each data-loss protection on purpose and record the failing test.
9. Test the installed plugin in a real new worktree session, using a disposable repo whose main folder is behind. Check whether newly pulled permission rules apply to the first command.

## Approach

One block of bash in `hooks/session-start`, between "this is a linked worktree" and "run make worktree-setup". It asks the remote which branch is the default, fetches that one branch under a time limit, then fast-forwards (moves forward, never merges) the main folder and the worktree with `git merge --ff-only --no-overwrite-ignore`. Git does the refusing; the hook adds only the checks git does not make. Every outcome is a clause in the one line the hook already prints.

`hooks.json` does not change. Its matcher already limits the hook to `startup|resume`, and the hook reads `source` from its input to tell them apart. This does not keep Codex's approval: Codex also hashes the whole plugin folder, so any change to the plugin, even its README, makes it stop running the hook until the operator approves it again (see Risks).

Rejected:
- `git pull`, `reset --hard` or `switch -C` to move a folder: each can stash, rebase, or discard.
- The cached `origin/HEAD` as the base name: it stays stale after the remote's default changes, even after a full fetch (checked). Asking costs about 0.6 seconds per start.
- `timeout` or a perl wrapper for the time limit: stock macOS has no `timeout`. A pure-bash limit works on bash 3.2 and 5 (checked) and is one code path.
- A lock of our own for two sessions starting at once: git's own lock makes the second one fail cleanly (checked), and it prints a warning.
- Explicit checks for hidden edits and half-done rebases: git already refuses or the folder is not on the base (checked, see Facts).

## Assumptions

- **Claude Code only.** The update runs only when the input's `transcript_path` starts with `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/`. The path comes from the program that started the hook, on stdin, so an inherited environment variable cannot fake it. Missing or elsewhere means no update. Solidity: observed for the Claude Code CLI and for a desktop session on 2.1.335. Codex sends the same field and keeps its sessions under its own folder; the value it sends was not observed.
- **Every new session counts**, headless `claude -p` runs included. A reviewer run in a feature worktree asks the remote once and may move the main folder.
- **"Nothing of its own" is read strictly.** The worktree is updated only when it is clean, its branch follows no remote branch other than the base, and its commit is exactly where this clone last saw the base: the old `origin/<base>` or the local `<base>` branch. A folder parked on an older commit on purpose is left alone. See open question 1.
- **Migration files** are new files under a folder named `migration`, `migrations`, `migrate`, or `alembic/versions`. Other layouts get no warning, and `.md` files never count.
- **Only the remote named `origin`** is used. Only the base branch is fetched; tags and submodules are not.
- **Submodule folders are left alone.** The pointer moves and `git status` shows the submodule as changed, as a plain pull does (checked).
- The main folder is the parent of the shared git folder, accepted only when git confirms that folder uses it. A bare repository has no main folder.
- On resume, in Codex, and in a plain checkout the printed line is byte-for-byte today's line.

## Constraints

- bash 3.2, `shellcheck -s bash` clean, CI on Ubuntu and on macOS under bash 3.2.
- The hook prints exactly one line and exits 0, whatever happens. Git's output goes to `<git-dir>/worktree-update.log`, emptied at the start of each run.
- Every git command in the update block, reads included, runs through one wrapper with `-c core.hooksPath=/dev/null -c merge.autoStash=false -c submodule.recurse=false -c gc.auto=0 -c maintenance.auto=false`.
- Fast-forwards pass `--no-autostash` on the command line. `branch.<name>.mergeOptions` beats any `-c` setting, so the flag is what protects.
- Stderr of both network calls goes to the log, never to the hook's own stderr: a leftover ssh helper would otherwise delay the session. `set -m` is on only around the two background starts, and the watcher and its `sleep` are both ended. Tests do not assert an empty stderr (bash 3.2 prints `Terminated`).
- The whole update block runs with `GIT_TERMINAL_PROMPT=0`, empty `GIT_ASKPASS` and `SSH_ASKPASS`, `GCM_INTERACTIVE=never`, and `-o BatchMode=yes` appended to the user's own ssh command (`GIT_SSH_COMMAND`, else `core.sshCommand`, else `ssh`).
- Time limit: `WORKTREE_UPDATE_TIMEOUT` seconds per network call, default 15, two calls at most. The fetch is skipped when the remote's tip is already here.
- No home paths, account names, or private project names in tracked files, this plan included.
- Version `0.1.0` to `0.2.0` in `plugins/worktree-setup/.claude-plugin/plugin.json`.

## Risks

- **Base content takes effect unread.** A new Makefile runs as `make worktree-setup`, and new permission rules may apply to the first command. Who: someone who can merge to the base branch. They can already get code run by the next test run, so this adds little. See open question 3.
- **The main folder moves while something else uses it** (another session, a running server). Files change under it, as with a pull. Git refuses when a local file would be overwritten.
- **Codex will probably stop running this hook after the release, without a message, until it is approved again.** Until then Codex worktree sessions get no `Worktree:` line and no `make worktree-setup`. The installed Codex 0.170.0 contains the check; its effect here was not run. No version of this change avoids it.
- **A stopped `git am` on the base branch** is not refused: the main folder moves mid-operation. `git am --abort` copes. README note only.
- **Large-file and partial-clone repositories** download file contents during the fast-forward, outside the time limit. Only the two network calls are limited.
- **The time limit uses `set -m`** (each background job gets its own process group). Checked on macOS under bash 3.2 and 5; Ubuntu is proven by CI.

## Facts checked in disposable repositories (git 2.52)

- Without `--no-overwrite-ignore`, a fast-forward replaced an ignored `.env` (exit 0). With it, git refused (exit 1) in the main folder, a branch worktree, and a detached worktree.
- `merge.autoStash=true` with an overlapping edit: exit 0, the commit moved, a stash was left behind, the file held conflict markers. With `-c merge.autoStash=false`: exit 1, nothing changed.
- A `post-merge` hook ran in a linked worktree. With `core.hooksPath=/dev/null` no hook ran, on fetch or merge.
- Edits hidden by `assume-unchanged` or `skip-worktree`: git refused, file kept. No extra check needed.
- `status.showUntrackedFiles=no` hides untracked files unless `--untracked-files=normal` is passed.
- A stopped rebase or a bisect leaves the main folder off its branch, so it is skipped. A half-done merge, an `index.lock`, or a locked ref: git exits non-zero and changes nothing. A stopped `git am` is the exception (see Risks).
- `branch.main.mergeOptions=--autostash` beats `-c merge.autoStash=false`: exit 0, stash left, conflict markers. `--no-autostash` on the command line: exit 1, nothing changed (checked twice, separately).
- `merge --ff-only` from a commit ahead of the base prints `Already up to date`, exit 0, moves nothing.
- Two fast-forwards of one folder at once: one succeeded, one failed on the lock, the folder ended clean.
- A fast-forward keeps the branch name and keeps a detached HEAD detached. A harness-made branch has no upstream; `git worktree add -b x <path> origin/main` sets `origin/main`.
- The pure-bash limit ended a slow command and its child in 2 seconds, kept a fast command's exit status, and left no process holding the output pipe. A stand-in `ssh` received `-o BatchMode=yes`, also after a custom `core.sshCommand`.
- A bare clone has no main folder and no `origin/<base>` copy.

Headless `claude -p` runs (2.1.335, untrusted folder): updating only the worktree made a pulled deny rule apply to the first command (1 of 1); updating only the main folder did not (0 of 4). A separate `CLAUDE_CONFIG_DIR` can install this plugin without touching the operator's settings, but it starts signed out.

Not verified: what Codex sends as `transcript_path`; desktop behavior with the plugin; whether `--plugin-dir` replaces an installed plugin of the same name; Codex re-approval after the change. Owners are named in Task 4.

## Files

- Modify `plugins/worktree-setup/hooks/session-start`: the update block, and reading `source` and `transcript_path` the way `cwd` is read now.
- Modify `plugins/worktree-setup/tests/session-start.bats`: tests 10 to 40.
- Modify `plugins/worktree-setup/tests/helpers/setup.bash`: also unset `CLAUDE_CONFIG_DIR`, `GIT_SSH_COMMAND`, `WORKTREE_UPDATE_TIMEOUT`.
- Modify `plugins/worktree-setup/README.md`: what is updated, when it is not, every `Update:` value, the limit, that no migration runs, and that Codex needs the hook approved again after any plugin update. Also modify the root `README.md` sentence that says Codex asks once.
- Modify `plugins/worktree-setup/.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json`: version, and one matching description.
- Unchanged: `plugins/worktree-setup/hooks/hooks.json`.

## The printed line

```
Worktree: <path> on <branch>|detached HEAD. Update: <update>. Setup: <setup>. Name the branch for the task before the first commit.
```

`<update>` is one of:
- `skipped, <why>`: `no origin remote` | `origin did not answer within <N>s` | `could not reach origin, see <log>` | `origin has no default branch` | `no local copy of origin/<base>`
- `origin/<base> is <sha7>; main folder <result>; worktree <result>`, then, when it applies, `; WARNING: main folder received <n> new migration file(s) (<first path>), none were run`

`<result>` is `updated from <sha7>` | `already current` | `left alone (<why>)`. `updated` is printed only when the commit really changed; `ff` exit 0 with no change is `left alone (ahead of origin/<base>)`.
- Main folder why: `not found` | `on <branch>, not <base>` | `detached HEAD` | `git refused, see <log>`
- Worktree why: `has edits or untracked files` | `tracks <upstream>` | `has its own commits, or is not at the base branch's last known commit` | `git refused, see <log>`

## Task 1: decide whether to update, and reach origin safely

**Files:** `hooks/session-start`, `tests/session-start.bats`, `tests/helpers/setup.bash`
**Interfaces:** produces `limited <seconds> <command...>` (own process group, TERM at the limit, KILL two seconds later, returns the command's status); `g <git args...>` (the wrapper in Constraints); variables `base`, `tip`, `old_remote`, `local_base`, `ulog`, and `update` (empty means print no `Update:` clause). Test helpers: `remote_repo` (a bare remote plus a cloned main folder), `advance <path> <content>` (a new commit on the remote), `hook_claude <cwd> [source]` (Claude-shaped input).
- [x] Write tests 10 to 16 and 36 to 37 and see each fail.
- [x] Read `source` and `transcript_path`. Continue only when `source` is `startup` and the path passes the Claude check.
- [x] No `origin`: `skipped, no origin remote`.
- [x] Ask with `limited "$t" g ls-remote --symref origin HEAD`. Status 143 or 137 means it did not answer in time. Any other failure means it could not be reached. No `ref:` line means no default branch.
- [x] Record `old_remote` and `local_base` before anything moves. Fetch `origin <base>` with `--no-tags --no-recurse-submodules` under the same limit, unless `tip` equals `old_remote`. A fetch that fails or times out gives the same two messages as a failed question, and nothing moves. If `origin/<base>` still does not resolve: `skipped, no local copy of origin/<base>`.
- [x] Make breaks B1 to B3 and B11, paste each failure into the commit message, restore.
**Done when:** `cd plugins/worktree-setup && bats tests` prints `ok` for every test so far, and tests 1 to 9 are unedited.

## Task 2: fast-forward the main folder

**Files:** `hooks/session-start`, `tests/session-start.bats`
**Interfaces:** consumes Task 1's names. Produces `ff <dir>`: `g -C <dir> merge --ff-only --no-overwrite-ignore --no-autostash refs/remotes/origin/$base`, output appended to `$ulog`.
- [x] Write tests 17 to 25 and 38 to 39 and see each fail. They match the `main folder` clause, not the whole line.
- [x] Find the main folder and confirm it with git; otherwise `not found`.
- [x] Not on `<base>`: leave alone. Already at `tip`: `already current`. Otherwise `ff`. No status check here, so unrelated files never block.
- [x] After a successful move, list files added between the old and new commit that match the migration folders and do not end in `.md`, and add the warning.
- [x] Make breaks B4 to B8 and B12, paste each failure, restore.
**Done when:** `bats tests` prints `ok` for every test so far.

## Task 3: fast-forward the worktree, then run setup

**Files:** `hooks/session-start`, `tests/session-start.bats`
**Interfaces:** consumes `ff`, `old_remote`, `local_base`, `tip`.
- [x] Write tests 26 to 35 and 40 and see each fail. Tests 26 to 28 assert the whole line.
- [x] In order: already at `tip` is `already current`; `git status --porcelain --untracked-files=normal --ignore-submodules=none` prints anything is `has edits or untracked files`; an upstream other than `origin/<base>` is `tracks <upstream>`; a commit that is neither `old_remote` nor `local_base` is `not at the base branch's last known commit`; otherwise `ff`.
- [x] Keep the Makefile check and `make worktree-setup` after the update, so a newly pulled target is the one that runs.
- [x] Make breaks B9, B10 and B13. Repeat B5 and B6 and record tests 31 and 32 failing, which proves the worktree reaches those lines.
- [x] Re-read the whole script top to bottom: every path still prints one line and exits 0.
**Done when:** `bats tests` prints `ok` for tests 1 to 40; `make check PLUGIN=worktree-setup` and `make check-bash32 PLUGIN=worktree-setup` exit 0.

## Task 4: document, raise the version, run the installed build

**Files:** `README.md` of the plugin, `plugin.json`, `marketplace.json`
- [x] Update the README and both descriptions. Version `0.2.0`.
- [x] Build a disposable repository in the scratch folder: a bare remote and a main folder that is three commits behind. The commits add a deny rule for `echo wt-deny-probe` in `.claude/settings.json`, a changed `worktree-setup` target, and `alembic/versions/0002_probe.py`.
- [x] Install this branch's plugin under a throwaway `CLAUDE_CONFIG_DIR`. It is signed out, so the operator signs in there once (open question 2). If they prefer not to, use `--plugin-dir` and label the evidence "branch build, not installed". Record the commit used, and that one `Worktree:` line appears, not two.
- [x] Make a worktree in the disposable repository that is behind, accept the folder-trust question there, then start a new session in it. Three runs. Each asks for two commands: `echo wt-deny-probe` and the control `echo wt-control`, both pre-allowed with `--allowedTools`, output as JSON. The result counts only if the control ran and the probe's refusal names a deny rule. Then one run with `claude --worktree`, noting whether its worktree was already current.
- [x] Record for each run: both folders' commits before and after, the printed line, which setup target ran, the migration warning, and whether the probe was denied. A rule that does not apply is reported and stated in the README; it does not fail the task.
- [x] Force the failure states on the same build: remote moved away (session still starts, one warning), main folder on another branch, a planted `index.lock`, and a resumed session (nothing moves).
- [ ] After merge, one operator checklist, kept as a separate receipt. First: in Codex, approve the worktree-setup hook again. Desktop app, Claude Code, plugin 0.2.0: open the disposable repository, start a new worktree session, send "run: echo wt-deny-probe". Expected: the line has an `Update:` clause, the main folder is at the remote's commit, the command is denied or the result is noted. Codex, plugin 0.2.0: start a session in a worktree. Expected: today's line with no `Update:` clause. No line means the hook is not approved yet.
**Done when:** the pull request body carries the three recorded runs and the forced failures, and `/qed:ship` has run.

## Tests

Task 1, gates and reaching origin:
- 10 resume: both folders behind, nothing moves, no fetch, today's line (criterion 1).
- 11 not Claude: transcript path elsewhere, then missing. Same result as 10.
- 12 plain checkout behind origin: today's `Worktree: none` line, nothing moves (criterion 7).
- 13 no `origin`: `skipped, no origin remote`, setup still runs, exit 0.
- 14 remote path gone: `skipped, could not reach origin, see <log>`.
- 15 slow remote: an `ssh://` address and a stand-in `ssh` that sleeps 30 seconds, limit 1. The line says `origin did not answer within 1s`, the test ends in under 10 seconds, the stand-in is gone, and it recorded `-o BatchMode=yes` and `GIT_TERMINAL_PROMPT=0` (criterion 4).
- 16 remote with no default branch: `skipped, origin has no default branch`.

Task 2, main folder:
- 17 behind, with an unrelated untracked file and an unrelated edit: updated, both kept (criterion 3).
- 18 on another branch: `left alone (on feat/y, not main)`, commit and branch unchanged.
- 19 local base has its own commit: `git refused`, no merge commit made.
- 20 ignored `.env` that the base now tracks: `git refused`, contents kept.
- 21 `branch.main.mergeOptions=--autostash` and an overlapping edit: `git refused`, edit intact, no stash.
- 22 a `post-merge` hook that writes a marker: updated, no marker (criterion 6).
- 23 base adds `alembic/versions/0002_x.py` and a decoy `docs/migrations/x.md`: the warning names one file.
- 24 `index.lock` present: `git refused`, lock untouched, exit 0.
- 25 bare repository stored inside another checkout, with a fetch mapping added: `main folder left alone (not found)`.

Task 3, worktree:
- 26 branch `claude/x`, both behind: the exact line, branch name kept, both at the tip, and the setup target from the new commit ran (criteria 2 and 5).
- 27 detached: updated and still detached.
- 28 nothing new: `already current` for both.
- 29 unrelated tracked edit: `has edits or untracked files`, commit unchanged.
- 30 unrelated untracked file with `status.showUntrackedFiles=no`: same.
- 31 worktree made from a local base that has its own commit: `git refused`, no merge commit.
- 32 ignored `.env` in the worktree that the base now tracks: `git refused`, contents kept.
- 33 detached on an older commit on purpose: `not at the base branch's last known commit`.
- 34 branch `release/1` following `origin/release/1`: `tracks origin/release/1`.
- 35 remote default changed to `trunk` while the cache says `main`: the line says `origin/trunk is <sha7>` and the main folder is `on main, not trunk`.

Added by the design review:
- 36 the remote answers the question, then the fetch hangs (stand-in `ssh`, limit 1): `origin did not answer within 1s`, neither folder moves.
- 37 same, but the fetch fails: `could not reach origin, see <log>`, neither folder moves.
- 38 local base one commit ahead of origin: `left alone (ahead of origin/main)`, commit kept.
- 39 normal update with the default limit, and a stand-in `ssh` whose helper lingers holding stderr: the hook finishes in under 5 seconds.
- 40 worktree branch with its own commit on top of the old base: left alone, commit and branch kept.

## Deliberate breaks

One at a time. Each records the line broken, the test that failed, its output, and the restore, in that task's commit message. A break that leaves the suite green stops the task.

| Break | Line removed or changed | Must fail |
|---|---|---|
| B1 | the `source = startup` check | 10 |
| B2 | the Claude transcript check | 11 |
| B3 | `limited` around the remote question | 15 |
| B4 | the main folder's on-base check | 18 |
| B5 | `--ff-only` | 19, and 31 in Task 3 |
| B6 | `--no-overwrite-ignore` | 20, and 32 in Task 3 |
| B7 | `--no-autostash` | 21 |
| B8 | `-c core.hooksPath=/dev/null` | 22 |
| B9 | the worktree status check | 29 |
| B10 | `--untracked-files=normal` | 30 |
| B11 | `limited` around the fetch; then, separately, the fetch status check | 36; 37 |
| B12 | the watcher cleanup, then stderr to the log (one at a time) | 39 |
| B13 | the base-position check | 33 |

B4 to B10 and B13 are the data-loss protections criterion 8 names. The rest guard the two "do nothing" gates and the time limit.

## Open questions for the operator

1. **A clean worktree parked on an older commit.** Criterion 2 read literally moves it. Recommended, and what this plan builds: leave it alone unless it sits exactly where this clone last saw the base. Yes protects a worktree put on an old release on purpose, but an idle one that fell behind is not moved either. No moves any clean worktree with no commits of its own; tests 33 and 34, B13 and that check go.
2. **Evidence for criterion 9.** Recommended: the operator signs in once to a throwaway Claude config, so the branch build is really installed and their settings stay untouched. No means `--plugin-dir` runs, labelled as not installed. Either way the desktop app is checked after merge, because it loads only the released plugin.
3. **Codex pauses this hook until it is approved again.** Any change to the plugin causes it. Recommended: accept, and approve it right after the release. No means splitting the Claude hook into a separate new plugin, so this one does not change.

Accepted in the plan unless the operator objects: base-branch Makefile and permission-rule changes take effect unread (see Risks). Dropped: an off switch, which nobody asked for.

## Design review findings

One review by a fresh planning-model session. Verdict: ready after fixes. None disputed.

| Finding | Severity | Outcome |
|---|---|---|
| F1 a per-branch git setting turns stashing back on | Medium | fixed: `--no-autostash`, test 21, B7; reproduced |
| F2 a failed fetch was treated as success | Medium | fixed: tests 36 and 37, B11 |
| F3 Codex will stop running the hook until re-approved | Medium | corrected; question 3; check string found in the installed Codex |
| F4 "updated" printed when nothing moved | Medium | fixed: test 38 |
| F5 a slow exit could pass every test | Medium | fixed: test 39, B12 |
| F6 the permission probe could be denied for another reason | Medium | fixed: control command, worktree that is behind |
| F7 wrapper and no-prompt settings did not cover every command | Low | fixed |
| F8 migration warning would fire on documents | Low | fixed: `.md` ignored, test 23 |
| F9 smaller notes | Low | mostly taken; left as is: a branch following local `main` is not updated, and the user's own `fetch.prune` still applies |
