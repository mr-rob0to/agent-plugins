# worktree-setup

A `SessionStart` hook for Claude Code and Codex. When a session starts, it
tells the agent where it is: the plain checkout, or a linked worktree on a
named branch or a detached HEAD. In a linked worktree, it also brings a new
Claude Code session up to the remote's default branch, and runs the
repository's own setup, if the repository declares one.

The plugin knows nothing about any repository. Each repository says what its
worktrees need through one Makefile target.

## What the agent sees

One line, added to the session's context:

```
Worktree: none. Plain checkout at <path>. Feature work needs a worktree session; base-branch work stays here.
Worktree: <path> on <branch>|detached HEAD. Update: <update>. Setup: ran make worktree-setup|none declared|FAILED, see <log>. Name the branch for the task before the first commit.
```

The `Update:` part appears only when an update was tried. Outside a git
repository it prints nothing.

## The update

When a **new** Claude Code session starts in a linked worktree, the hook asks
the remote named `origin` which branch is its default, fetches that branch, and
moves two folders forward to it: the repository's main folder and the worktree.
It happens before `make worktree-setup`, so a newly pulled target is the one
that runs. Every new session counts, headless `claude -p` runs included.

Nothing is updated on resume, in Codex, or in a plain checkout.

Both folders move by fast-forward only (moves forward, never merges). Nothing is
stashed, reset, cleaned or forced, no branch is switched, and no git hook runs.
Git refuses when a local file would be overwritten, ignored files included.

- **The main folder** moves only when it is on the default branch. Unrelated
  edits and untracked files do not stop it.
- **The worktree** moves only when it is not in the middle of a rebase, `am`,
  bisect or revert, it has no edits and no untracked files, its branch follows no remote branch but the default one, and its commit is exactly
  where this clone last saw the default branch. A worktree parked on an older
  commit is left alone. The branch name, or the detached HEAD, stays.

**No migration is ever run.** When the main folder receives new files under a
folder named `migration`, `migrations`, `migrate` or `alembic/versions`, in any
case, the line says so. Unusual characters in the path print as `?`. Other layouts get no warning, and `.md` files never count.

### What `Update:` says

| Value | Meaning |
|---|---|
| `skipped, no origin remote` | there is no remote named `origin` |
| `skipped, origin did not answer within <N>s` | a network call hit the time limit |
| `skipped, could not reach origin, see <log>` | a network call failed |
| `skipped, origin has no default branch` | the remote names none, or a name git does not accept |
| `skipped, no local copy of origin's default branch` | this clone does not track that branch |
| `origin's default branch is <commit>; main folder <result>; worktree <result>` | origin was reached. The branch's name is not printed, because the remote chooses it |

When new migration files arrived, the last one ends with `; WARNING: main folder
received <n> new migration file(s) (<first path>), none were run`.

| `<result>` | Folder |
|---|---|
| `updated from <commit>` | both |
| `already current` | both |
| `left alone (ahead of origin's default branch)` | both |
| `left alone (git refused, see <log>)` | both |
| `left alone (not found)` | main folder: a bare repository has none |
| `left alone (on <branch>, not the default branch)` | main folder |
| `left alone (detached HEAD)` | main folder |
| `left alone (has edits or untracked files)` | worktree |
| `left alone (is in the middle of a rebase, am, bisect or revert)` | worktree |
| `left alone (tracks <upstream>)` | worktree |
| `left alone (has its own commits, or is not at the base branch's last known commit)` | worktree |

The log is `<git-dir>/worktree-update.log`, emptied at the start of each run.

### Limits

- Each network call, two at most, has `WORKTREE_UPDATE_TIMEOUT` seconds, 15 by
  default. The hook never asks for a password. A failure is named in the line and
  the session starts.
- File contents that large-file or partial-clone repositories download during
  the fast-forward are outside that limit.
- Tags and submodules are not fetched. A moved submodule shows as changed, as
  after a plain pull.
- A stopped `git am` on the default branch does not stop the main folder moving.
  `git am --abort` copes.
- The default branch's `Makefile` takes effect in the session before a person
  reads it. So can anything Claude Code reads from the repository: permission
  rules, hooks, `.mcp.json` and `CLAUDE.md`. Tested: a newly pulled deny rule
  applied to the session's first command (3 of 3 runs, Claude Code 2.1.335). The
  others were not tested.
- A worktree left behind while the main folder moved on stays behind: it is then
  no longer where this clone last saw the default branch. Move it by hand.

## The repository contract

**Detection.** The root `Makefile` of the worktree has a line that starts with
the literal text `worktree-setup:`. Nothing else is looked for.

**How it runs.** `make worktree-setup`, with the working directory set to the
worktree's root, these variables set, and output written to
`<git-dir>/worktree-setup.log`:

| Variable | Value |
|---|---|
| `WORKTREE_MAIN` | the main checkout's path |
| `WORKTREE_PATH` | this worktree's root |
| `WORKTREE_BRANCH` | the current branch, empty on a detached HEAD |

The target should derive the same values from git when the variables are unset,
so it also works when run by hand.

**What the target must guarantee.**

- Run twice, it changes nothing the second time.
- Run twice at once, it is safe (for example, a `mkdir` lock that the second
  run sees and exits 0 on).
- Nothing to do is exit 0.

**Failure.** A non-zero exit is reported in the line as `Setup: FAILED, see
<log>`. The hook itself always exits 0, so the session starts and the agent
reads why.

**Example.**

```make
worktree-setup:
	@[ -e .env ] || cp "$${WORKTREE_MAIN:-$$(dirname "$$(git rev-parse --path-format=absolute --git-common-dir)")}/.env" .env
	@[ -d node_modules ] || npm ci
	@echo "worktree ready"
```

## Hook

`SessionStart`, matcher `startup|resume`, timeout 300 seconds. The session's
directory comes from the `cwd` field the harness sends on stdin, falling back to
the hook's own working directory. A session started in a subdirectory still
finds the worktree's root `Makefile`.

In Codex, a plugin hook runs only after you trust it; until then it is skipped
without a message. Any update of this plugin needs that trust again.
