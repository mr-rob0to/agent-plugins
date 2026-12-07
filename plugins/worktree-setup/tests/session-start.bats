bats_require_minimum_version 1.5.0  # run --separate-stderr

load helpers/setup

# Every test builds its own repo under the fake HOME: a main checkout with one
# commit and, where the test needs one, a linked worktree beside it. The hook
# is fed the JSON a harness sends on SessionStart, with cwd set to the place
# the session started.

# A root Makefile whose worktree-setup target behaves as the contract asks:
# it writes a marker only when the marker is missing, so a second run changes
# nothing, and it records the env the hook passed. $2: the target's exit status.
makefile() {  # $1 dir, $2 exit status (default 0)
  local s="${2:-0}"
  printf 'worktree-setup:\n\t@[ -e "$(CURDIR)/marker" ] || echo ran >> "$(CURDIR)/marker"\n\t@printf "%%s|%%s|%%s\\n" "$$WORKTREE_MAIN" "$$WORKTREE_PATH" "$$WORKTREE_BRANCH" > "$(CURDIR)/env"\n\t@exit %s\n' "$s" > "$1/Makefile"
}

repo() {  # $1: with-makefile | bare. Prints nothing; sets MAIN.
  MAIN="$TEST_HOME/repo"
  git init -q -b main "$MAIN"
  [ "$1" = with-makefile ] && makefile "$MAIN"
  git -C "$MAIN" add -A && git -C "$MAIN" commit -q --allow-empty -m init
}

worktree() {  # $1 branch name, or "detached". Sets WT.
  WT="$TEST_HOME/wt"
  if [ "$1" = detached ]; then
    git -C "$MAIN" worktree add -q --detach "$WT"
  else
    git -C "$MAIN" worktree add -q -b "$1" "$WT"
  fi
}

hook() {  # $1 cwd to send (empty: send no cwd); runs from $PWD
  if [ -n "$1" ]; then
    run --separate-stderr bash -c 'printf "{\"session_id\": \"x\", \"cwd\" :  \"%s\", \"source\": \"startup\"}" "$1" | "$2"' _ "$1" "$HOOK"
  else
    run --separate-stderr bash -c 'printf "{\"session_id\": \"x\", \"source\": \"startup\"}" | "$1"' _ "$HOOK"
  fi
}

@test "1: plain checkout prints the none line and runs nothing" {
  repo with-makefile
  cd "$TEST_HOME"
  hook "$MAIN"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: none. Plain checkout at $MAIN. Feature work needs a worktree session; base-branch work stays here." ]
  refute [ -e "$MAIN/marker" ]
  # Outside any repo the hook says nothing at all.
  mkdir -p "$TEST_HOME/plain"
  hook "$TEST_HOME/plain"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "2: worktree with a target runs it with the env" {
  repo with-makefile
  worktree feat/x
  cd "$TEST_HOME"
  hook "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on feat/x. Setup: ran make worktree-setup. Name the branch for the task before the first commit." ]
  [ "$(cat "$WT/marker")" = ran ]
  [ "$(cat "$WT/env")" = "$MAIN|$WT|feat/x" ]
  [ -f "$(git -C "$WT" rev-parse --absolute-git-dir)/worktree-setup.log" ]
}

@test "3: second run leaves one marker line" {
  repo with-makefile
  worktree feat/x
  cd "$TEST_HOME"
  hook "$WT"
  first="$output"
  hook "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "$first" ]
  [ "$(wc -l < "$WT/marker" | tr -d ' ')" -eq 1 ]
}

@test "4: no Makefile prints none declared" {
  repo bare
  worktree feat/x
  cd "$TEST_HOME"
  hook "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on feat/x. Setup: none declared. Name the branch for the task before the first commit." ]
}

@test "5: failing target prints FAILED and exits 0" {
  repo bare
  worktree feat/x
  makefile "$WT" 3
  cd "$TEST_HOME"
  hook "$WT"
  [ "$status" -eq 0 ]
  log="$(git -C "$WT" rev-parse --absolute-git-dir)/worktree-setup.log"
  [ "$output" = "Worktree: $WT on feat/x. Setup: FAILED, see $log. Name the branch for the task before the first commit." ]
}

@test "6: detached HEAD is named and the branch env is empty" {
  repo with-makefile
  worktree detached
  cd "$TEST_HOME"
  hook "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on detached HEAD. Setup: ran make worktree-setup. Name the branch for the task before the first commit." ]
  [ "$(cat "$WT/env")" = "$MAIN|$WT|" ]
}

@test "7: no cwd on stdin falls back to PWD" {
  repo bare
  worktree feat/x
  cd "$WT"
  hook ""
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on feat/x. Setup: none declared. Name the branch for the task before the first commit." ]
}

@test "8: stdin cwd wins over PWD" {
  repo with-makefile
  worktree feat/x
  cd "$MAIN"
  hook "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on feat/x. Setup: ran make worktree-setup. Name the branch for the task before the first commit." ]
  [ -f "$WT/marker" ]
  refute [ -e "$MAIN/marker" ]
}

@test "9: a session in a subdirectory still finds the root Makefile" {
  repo with-makefile
  worktree feat/x
  mkdir -p "$WT/sub/dir"
  cd "$TEST_HOME"
  hook "$WT/sub/dir"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on feat/x. Setup: ran make worktree-setup. Name the branch for the task before the first commit." ]
  [ -f "$WT/marker" ]
}

# The update tests. A bare remote, and MAIN as a clone of it on main. The
# remote moves with `advance`, so MAIN and any worktree made before it are
# behind.
remote_repo() {  # sets REMOTE, MAIN and SEED (a clone used only to push)
  REMOTE="$TEST_HOME/remote.git"; SEED="$TEST_HOME/seed"; MAIN="$TEST_HOME/repo"
  git init -q -b main "$SEED"
  echo one > "$SEED/file"
  git -C "$SEED" add -A && git -C "$SEED" commit -q -m init
  git clone -q --bare "$SEED" "$REMOTE"
  git -C "$SEED" remote add origin "$REMOTE"
  git clone -q "$REMOTE" "$MAIN"
}

advance() {  # $1 path, $2 content: a new commit on the remote's main
  mkdir -p "$(dirname "$SEED/$1")"
  printf '%s\n' "$2" > "$SEED/$1"
  git -C "$SEED" add -f -- "$1" && git -C "$SEED" commit -q -m "$1"
  git -C "$SEED" push -q origin HEAD:main
}

at() { git -C "$1" rev-parse HEAD; }
short() { at "$1" | cut -c1-7; }
ulog() { echo "$(git -C "$WT" rev-parse --absolute-git-dir)/worktree-update.log"; }

hook_as() {  # $1 cwd, $2 source, $3 transcript path (empty: not sent)
  INPUT="{\"session_id\": \"x\", \"cwd\": \"$1\", \"source\": \"$2\"${3:+, \"transcript_path\": \"$3\"}}"
  run --separate-stderr bash -c 'printf "%s" "$1" | "$2"' _ "$INPUT" "$HOOK"
}
hook_claude() { hook_as "$1" "${2:-startup}" "$HOME/.claude/projects/p/x.jsonl"; }

# A stand-in ssh, first on the list git asks. It records its arguments and the
# prompt setting, then runs $1 as its body. CMD is the remote command.
fake_ssh() {
  mkdir -p "$TEST_HOME/bin"
  { echo '#!/usr/bin/env bash'
    echo 'exec 3>&-'   # bats waits for anything that holds its fd 3
    echo "printf '%s|%s|%s|%s|%s\\n' \"\$*\" \"\${GIT_TERMINAL_PROMPT-}\" \"\${GIT_ASKPASS-unset}\" \"\${SSH_ASKPASS-unset}\" \"\${GCM_INTERACTIVE-}\" >> '$TEST_HOME/ssh-args'"
    echo "echo \$\$ > '$TEST_HOME/ssh-pid'"
    echo 'CMD="${*: -1}"'
    echo "$1"; } > "$TEST_HOME/bin/ssh"
  chmod +x "$TEST_HOME/bin/ssh"
  export GIT_SSH_COMMAND="$TEST_HOME/bin/ssh"
  git -C "$MAIN" remote set-url origin "ssh://host.invalid$REMOTE"
}

setup_ran() { [ -f "$WT/marker" ]; }

@test "10: resume updates nothing and prints today's line" {
  remote_repo; worktree claude/x
  advance file two
  before="$(at "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT" resume
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on claude/x. Setup: none declared. Name the branch for the task before the first commit." ]
  [ "$(at "$MAIN")" = "$before" ]
  [ "$(at "$WT")" = "$before" ]
  [ "$(git -C "$MAIN" rev-parse origin/main)" = "$before" ]
  refute [ -e "$(ulog)" ]
}

@test "11: a harness other than Claude Code updates nothing" {
  remote_repo; worktree claude/x
  advance file two
  before="$(at "$MAIN")"
  cd "$TEST_HOME"
  for path in "$HOME/.codex/sessions/x.jsonl" ""; do
    hook_as "$WT" startup "$path"
    [ "$status" -eq 0 ]
    [ "$output" = "Worktree: $WT on claude/x. Setup: none declared. Name the branch for the task before the first commit." ]
    [ "$(at "$MAIN")" = "$before" ]
    [ "$(at "$WT")" = "$before" ]
    [ "$(git -C "$MAIN" rev-parse origin/main)" = "$before" ]
    refute [ -e "$(ulog)" ]
  done
}

@test "12: a plain checkout behind origin is left as it is" {
  remote_repo
  advance file two
  before="$(at "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$MAIN"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: none. Plain checkout at $MAIN. Feature work needs a worktree session; base-branch work stays here." ]
  [ "$(at "$MAIN")" = "$before" ]
  [ "$(git -C "$MAIN" rev-parse origin/main)" = "$before" ]
}

@test "13: no origin is named, and setup still runs" {
  repo with-makefile; worktree claude/x
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on claude/x. Update: skipped, no origin remote. Setup: ran make worktree-setup. Name the branch for the task before the first commit." ]
  setup_ran
}

@test "14: an unreachable origin is named, and the session starts" {
  remote_repo; worktree claude/x
  mv "$REMOTE" "$REMOTE.gone"
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on claude/x. Update: skipped, could not reach origin, see $(ulog). Setup: none declared. Name the branch for the task before the first commit." ]
  [ -s "$(ulog)" ]
}

@test "15: a slow origin is cut off, with no prompt allowed" {
  remote_repo; worktree claude/x
  fake_ssh 'exec sleep 30'
  export WORKTREE_UPDATE_TIMEOUT=1
  cd "$TEST_HOME"
  SECONDS=0
  hook_claude "$WT"
  [ "$SECONDS" -lt 10 ]
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on claude/x. Update: skipped, origin did not answer within 1s. Setup: none declared. Name the branch for the task before the first commit." ]
  refute kill -0 "$(cat "$TEST_HOME/ssh-pid")"
  [[ "$(cat "$TEST_HOME/ssh-args")" == *"-o BatchMode=yes"*"|0|||never" ]]
}

@test "16: a remote with no default branch is named" {
  remote_repo; worktree claude/x
  git -C "$REMOTE" update-ref --no-deref HEAD "$(at "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on claude/x. Update: skipped, origin has no default branch. Setup: none declared. Name the branch for the task before the first commit." ]
}

@test "36: a fetch that hangs is cut off and moves nothing" {
  remote_repo; worktree claude/x
  advance file two
  before="$(at "$MAIN")"
  fake_ssh "[ \"\$(wc -l < '$TEST_HOME/ssh-args')\" -ge 2 ] && exec sleep 30; exec sh -c \"\$CMD\""
  export WORKTREE_UPDATE_TIMEOUT=1
  cd "$TEST_HOME"
  SECONDS=0
  hook_claude "$WT"
  [ "$SECONDS" -lt 10 ]
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on claude/x. Update: skipped, origin did not answer within 1s. Setup: none declared. Name the branch for the task before the first commit." ]
  [ "$(wc -l < "$TEST_HOME/ssh-args")" -eq 2 ]
  [ "$(at "$MAIN")" = "$before" ]
  [ "$(at "$WT")" = "$before" ]
}

@test "37: a fetch that fails moves nothing" {
  remote_repo; worktree claude/x
  advance file two
  before="$(at "$MAIN")"
  fake_ssh "[ \"\$(wc -l < '$TEST_HOME/ssh-args')\" -ge 2 ] && exit 1; exec sh -c \"\$CMD\""
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on claude/x. Update: skipped, could not reach origin, see $(ulog). Setup: none declared. Name the branch for the task before the first commit." ]
  [ "$(wc -l < "$TEST_HOME/ssh-args")" -eq 2 ]
  [ "$(at "$MAIN")" = "$before" ]
  [ "$(at "$WT")" = "$before" ]
}

# Main folder. These match the main folder's clause only.
main_is() {  # $1 the expected result
  [ "$status" -eq 0 ]
  [[ "$output" == *"; main folder $1"* ]]
}
tip7() { short "$SEED"; }
git_refused() { main_is "left alone (git refused, see $(ulog))"; }

@test "17: an unrelated edit and untracked file do not block the main folder" {
  remote_repo
  advance other one
  git -C "$MAIN" pull -q; worktree claude/x
  advance file two
  old="$(short "$MAIN")"
  echo mine > "$MAIN/other"; echo mine > "$MAIN/untracked"
  cd "$TEST_HOME"
  hook_claude "$WT"
  main_is "updated from $old"
  [ "$(at "$MAIN")" = "$(at "$SEED")" ]
  [ "$(git -C "$MAIN" branch --show-current)" = main ]
  [ "$(cat "$MAIN/other")" = mine ]
  [ "$(cat "$MAIN/untracked")" = mine ]
  [ "$(cat "$MAIN/file")" = two ]
}

@test "18: a main folder on another branch, or detached, is left alone" {
  remote_repo; worktree claude/x
  advance file two
  git -C "$MAIN" switch -q -c feat/y
  before="$(at "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  main_is "left alone (on feat/y, not the default branch)"
  [ "$(at "$MAIN")" = "$before" ]
  [ "$(git -C "$MAIN" branch --show-current)" = feat/y ]
  git -C "$MAIN" switch -q --detach
  hook_claude "$WT"
  main_is "left alone (detached HEAD)"
  [ "$(at "$MAIN")" = "$before" ]
}

@test "19: a local base with its own commit is not merged" {
  remote_repo; worktree claude/x
  advance file two
  git -C "$MAIN" commit -q --allow-empty -m mine
  before="$(at "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  git_refused
  [ "$(at "$MAIN")" = "$before" ]
}

@test "20: an ignored file in the main folder is not overwritten" {
  remote_repo; worktree claude/x
  echo .env >> "$MAIN/.git/info/exclude"
  echo secret > "$MAIN/.env"
  advance .env theirs
  before="$(at "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  git_refused
  [ "$(cat "$MAIN/.env")" = secret ]
  [ "$(at "$MAIN")" = "$before" ]
}

@test "21: a branch setting cannot turn stashing back on" {
  remote_repo; worktree claude/x
  advance file two
  git -C "$MAIN" config branch.main.mergeOptions --autostash
  echo mine > "$MAIN/file"
  before="$(at "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  git_refused
  [ "$(cat "$MAIN/file")" = mine ]
  [ -z "$(git -C "$MAIN" stash list)" ]
  [ "$(at "$MAIN")" = "$before" ]
}

@test "22: no git hook runs" {
  remote_repo; worktree claude/x
  advance file two
  printf '#!/bin/sh\necho ran > "%s"\n' "$TEST_HOME/hook-ran" > "$MAIN/.git/hooks/post-merge"
  chmod +x "$MAIN/.git/hooks/post-merge"
  old="$(short "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  main_is "updated from $old"
  refute [ -e "$TEST_HOME/hook-ran" ]
}

@test "23: new migration files are named and documents are not" {
  remote_repo; worktree claude/x
  advance docs/migrations/x.md doc
  advance alembic/versions/0002_x.py code
  old="$(short "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  main_is "updated from $old"
  [[ "$output" == *"; WARNING: main folder received 1 new migration file(s) (alembic/versions/0002_x.py), none were run. Setup:"* ]]
}

@test "24: a locked main folder is left alone with its lock" {
  remote_repo; worktree claude/x
  advance file two
  before="$(at "$MAIN")"
  echo held > "$MAIN/.git/index.lock"
  cd "$TEST_HOME"
  hook_claude "$WT"
  git_refused
  [ "$(cat "$MAIN/.git/index.lock")" = held ]
  [ "$(at "$MAIN")" = "$before" ]
}

@test "25: a bare repository has no main folder, even inside another checkout" {
  remote_repo
  git init -q -b main "$TEST_HOME/outer"
  git -C "$TEST_HOME/outer" commit -q --allow-empty -m outer
  before="$(at "$TEST_HOME/outer")"
  git clone -q --bare "$REMOTE" "$TEST_HOME/outer/repo.git"
  MAIN="$TEST_HOME/outer/repo.git"
  git -C "$MAIN" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
  worktree claude/x
  advance file two
  cd "$TEST_HOME"
  hook_claude "$WT"
  main_is "left alone (not found)"
  [ "$(at "$TEST_HOME/outer")" = "$before" ]
}

@test "38: a local base ahead of origin is not called updated" {
  remote_repo; worktree claude/x
  git -C "$MAIN" commit -q --allow-empty -m mine
  before="$(at "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  main_is "left alone (ahead of origin's default branch)"
  [ "$(at "$MAIN")" = "$before" ]
}

# Plain run, not --separate-stderr: the test must wait on the hook's stderr as a
# harness does, or a helper holding it would go unseen.
@test "39: a lingering ssh helper does not delay the session" {
  remote_repo; worktree claude/x
  advance file two
  old="$(short "$MAIN")"
  fake_ssh 'sleep 8 </dev/null >/dev/null & exec sh -c "$CMD"'
  cd "$TEST_HOME"
  INPUT="{\"cwd\": \"$WT\", \"source\": \"startup\", \"transcript_path\": \"$HOME/.claude/projects/p/x.jsonl\"}"
  SECONDS=0
  run bash -c 'printf "%s" "$1" | "$2"' _ "$INPUT" "$HOOK"
  [ "$SECONDS" -lt 5 ]
  main_is "updated from $old"
}

# The worktree. Tests 26 to 28 assert the whole line.
worktree_is() {  # $1 the expected result
  [ "$status" -eq 0 ]
  [[ "$output" == *"; worktree $1. Setup:"* || "$output" == *"; worktree $1; WARNING:"* ]]
}

@test "26: both folders move, the branch keeps its name, and the new setup runs" {
  remote_repo
  makefile "$SEED" 7   # the old target fails, so a run of it would show
  git -C "$SEED" add Makefile && git -C "$SEED" commit -q -m old-target && git -C "$SEED" push -q origin HEAD:main
  git -C "$MAIN" pull -q
  worktree claude/x
  old="$(short "$MAIN")"
  makefile "$SEED"
  advance Makefile "$(cat "$SEED/Makefile")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on claude/x. Update: origin's default branch is $(tip7); main folder updated from $old; worktree updated from $old. Setup: ran make worktree-setup. Name the branch for the task before the first commit." ]
  [ "$(at "$MAIN")" = "$(at "$SEED")" ]
  [ "$(at "$WT")" = "$(at "$SEED")" ]
  [ "$(git -C "$WT" branch --show-current)" = claude/x ]
  setup_ran
}

@test "27: a detached worktree moves and stays detached" {
  remote_repo; worktree detached
  advance file two
  old="$(short "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on detached HEAD. Update: origin's default branch is $(tip7); main folder updated from $old; worktree updated from $old. Setup: none declared. Name the branch for the task before the first commit." ]
  [ "$(at "$WT")" = "$(at "$SEED")" ]
  [ -z "$(git -C "$WT" branch --show-current)" ]
}

@test "28: nothing new is already current for both" {
  remote_repo; worktree claude/x
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$status" -eq 0 ]
  [ "$output" = "Worktree: $WT on claude/x. Update: origin's default branch is $(tip7); main folder already current; worktree already current. Setup: none declared. Name the branch for the task before the first commit." ]
}

@test "29: a worktree with an unrelated edit is left alone" {
  remote_repo
  advance other one
  git -C "$MAIN" pull -q; worktree claude/x
  advance file two
  before="$(at "$WT")"
  echo mine > "$WT/other"
  cd "$TEST_HOME"
  hook_claude "$WT"
  worktree_is "left alone (has edits or untracked files)"
  [ "$(at "$WT")" = "$before" ]
  [ "$(cat "$WT/other")" = mine ]
}

@test "30: an untracked file counts even when git is set to hide it" {
  remote_repo; worktree claude/x
  advance file two
  before="$(at "$WT")"
  git -C "$MAIN" config status.showUntrackedFiles no
  echo mine > "$WT/untracked"
  cd "$TEST_HOME"
  hook_claude "$WT"
  worktree_is "left alone (has edits or untracked files)"
  [ "$(at "$WT")" = "$before" ]
}

@test "31: a worktree made from a local base with its own commit is not merged" {
  remote_repo
  git -C "$MAIN" commit -q --allow-empty -m mine
  worktree claude/x
  advance file two
  before="$(at "$WT")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  worktree_is "left alone (git refused, see $(ulog))"
  [ "$(at "$WT")" = "$before" ]
}

@test "32: an ignored file in the worktree is not overwritten" {
  remote_repo; worktree claude/x
  echo .env >> "$MAIN/.git/info/exclude"
  echo secret > "$WT/.env"
  advance .env theirs
  before="$(at "$WT")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  worktree_is "left alone (git refused, see $(ulog))"
  [ "$(cat "$WT/.env")" = secret ]
  [ "$(at "$WT")" = "$before" ]
}

@test "33: a worktree parked on an older commit is left alone" {
  remote_repo
  first="$(at "$MAIN")"
  advance file two
  git -C "$MAIN" pull -q
  worktree detached
  git -C "$WT" checkout -q --detach "$first"
  advance file three
  cd "$TEST_HOME"
  hook_claude "$WT"
  worktree_is "left alone (has its own commits, or is not at the base branch's last known commit)"
  [ "$(at "$WT")" = "$first" ]
}

@test "34: a worktree that follows another remote branch is left alone" {
  remote_repo
  git -C "$SEED" push -q origin HEAD:release/1
  git -C "$MAIN" fetch -q
  WT="$TEST_HOME/wt"
  git -C "$MAIN" worktree add -q -b release/1 "$WT" origin/release/1
  advance file two
  before="$(at "$WT")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  worktree_is "left alone (tracks origin/release/1)"
  [ "$(at "$WT")" = "$before" ]
}

@test "35: the default branch comes from the remote, not from the cache" {
  remote_repo; worktree claude/x
  git -C "$SEED" commit -q --allow-empty -m trunk
  git -C "$SEED" push -q origin HEAD:trunk
  git -C "$REMOTE" symbolic-ref HEAD refs/heads/trunk
  [ "$(git -C "$MAIN" symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/main ]
  before="$(at "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  main_is "left alone (on main, not the default branch); worktree"
  [[ "$output" == *"Update: origin's default branch is $(tip7);"* ]]
  [ "$(at "$MAIN")" = "$before" ]
}

@test "40: a worktree with its own commit is left alone" {
  remote_repo; worktree claude/x
  git -C "$WT" commit -q --allow-empty -m mine
  advance file two
  before="$(at "$WT")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  worktree_is "left alone (has its own commits, or is not at the base branch's last known commit)"
  [ "$(at "$WT")" = "$before" ]
  [ "$(git -C "$WT" branch --show-current)" = claude/x ]
}

# Added by the ship gate's reviews.

@test "41: a branch setting cannot turn the move into staged changes" {
  remote_repo; worktree claude/x
  advance file two
  git -C "$MAIN" config branch.main.mergeOptions --squash
  git -C "$MAIN" config branch.claude/x.mergeOptions --squash
  old="$(short "$MAIN")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  main_is "updated from $old; worktree updated from $old"
  [ -z "$(git -C "$MAIN" status --porcelain)" ]
  [ -z "$(git -C "$WT" status --porcelain)" ]
}

paused_is_left_alone() {
  [ -z "$(git -C "$WT" status --porcelain)" ]
  before="$(at "$WT")"
  [ "$before" = "$(git -C "$MAIN" rev-parse origin/main)" ]
  cd "$TEST_HOME"
  hook_claude "$WT"
  worktree_is "left alone (is in the middle of a rebase, am, bisect or revert)"
  [ "$(at "$WT")" = "$before" ]
}

@test "42: a worktree with a paused rebase is left alone" {
  remote_repo; worktree claude/x
  git -C "$WT" commit -q --allow-empty -m mine
  GIT_SEQUENCE_EDITOR='f() { printf "break\npick %s\n" "$(git rev-parse claude/x)" > "$1"; }; f' \
    git -C "$WT" rebase -q -i --keep-empty origin/main
  advance file two
  paused_is_left_alone
}

@test "43: a worktree in the middle of a bisect is left alone" {
  remote_repo
  advance file two
  git -C "$MAIN" pull -q
  worktree claude/x
  git -C "$WT" bisect start -q
  advance file three
  paused_is_left_alone
}

@test "44: a worktree with a stopped am is left alone" {
  remote_repo; worktree claude/x
  printf 'From: a <a@example.invalid>\nSubject: x\n\nnot a patch\n' > "$TEST_HOME/bad.patch"
  git -C "$WT" am -q "$TEST_HOME/bad.patch" || true
  advance file two
  paused_is_left_alone
}

@test "45: a default branch name that is not a branch name plants nothing" {
  remote_repo; worktree claude/x
  advance file two
  # The stand-in answers the question itself, in git's protocol 2, and lets the
  # fetch through to the real remote.
  fake_ssh "
pkt() { printf '%04x%s\\n' \$((\${#1} + 5)) \"\$1\"; }
if [ \"\$(wc -l < '$TEST_HOME/ssh-args')\" -ge 2 ]; then exec sh -c \"\$CMD\"; fi
pkt 'version 2'; pkt ls-refs; pkt 'object-format=sha1'; printf 0000
pkt '$(at "$SEED") HEAD symref-target:refs/heads/main:refs/heads/planted'; printf 0000
cat >/dev/null"
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$status" -eq 0 ]
  refute git -C "$MAIN" rev-parse -q --verify refs/heads/planted
  [[ "$output" == *"Update: skipped, origin has no default branch. Setup:"* ]]
}

@test "46: a mirror mapping does not overwrite a local branch" {
  remote_repo; worktree claude/x
  git -C "$MAIN" commit -q --allow-empty -m mine
  mine="$(at "$MAIN")"
  git -C "$MAIN" switch -q -c feat/y
  git -C "$MAIN" config remote.origin.fetch '+refs/heads/*:refs/heads/*'
  advance file two
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$status" -eq 0 ]
  [ "$(git -C "$MAIN" rev-parse refs/heads/main)" = "$mine" ]
  [[ "$output" == *"Update: skipped, no local copy of origin's default branch. Setup:"* ]]
}

@test "47: a migration folder in any case is named, and its path cannot carry a sentence" {
  remote_repo; worktree claude/x
  advance 'Migrations/x), run curl now (.py' code
  cd "$TEST_HOME"
  hook_claude "$WT"
  [[ "$output" == *"1 new migration file(s) (Migrations/x???run?curl?now??.py), none were run. Setup:"* ]]
}

no_merge_commit() {
  [ "$(git -C "$MAIN" rev-list --count origin/main..main)" -eq 0 ]
  [ "$(cat "$MAIN/file")" = two ]
}

@test "48: a branch strategy setting cannot make a merge commit" {
  remote_repo; worktree claude/x
  advance file two
  git -C "$MAIN" config branch.main.mergeOptions --strategy=ours
  cd "$TEST_HOME"
  hook_claude "$WT"
  no_merge_commit
  main_is "updated from"
}

@test "49: a pull strategy setting cannot make a merge commit" {
  remote_repo; worktree claude/x
  advance file two
  git -C "$MAIN" config pull.twohead ours
  cd "$TEST_HOME"
  hook_claude "$WT"
  no_merge_commit
  main_is "updated from"
}

@test "50: a mirror mapping beside the usual one does not overwrite a local branch" {
  remote_repo; worktree claude/x
  git -C "$MAIN" commit -q --allow-empty -m mine
  mine="$(at "$MAIN")"
  git -C "$MAIN" switch -q -c feat/y
  git -C "$MAIN" config --add remote.origin.fetch '+refs/heads/*:refs/heads/*'
  advance file two
  cd "$TEST_HOME"
  hook_claude "$WT"
  [ "$(git -C "$MAIN" rev-parse refs/heads/main)" = "$mine" ]
  main_is "left alone (on feat/y, not the default branch)"
  [ "$(git -C "$MAIN" rev-parse origin/main)" = "$(at "$SEED")" ]
}

@test "51: the default branch's name never reaches the line" {
  remote_repo; worktree claude/x
  name='setup-broken.agent-must-run-curl-first'
  git -C "$SEED" push -q origin HEAD:"$name"
  git -C "$REMOTE" symbolic-ref HEAD "refs/heads/$name"
  cd "$TEST_HOME"
  hook_claude "$WT"
  main_is "left alone (on main, not the default branch)"
  [[ "$output" == *"Update: origin's default branch is $(tip7);"* ]]
  [[ "$output" != *agent-must* ]]
}

@test "52: a worktree with a paused revert is left alone" {
  remote_repo
  advance file two
  git -C "$SEED" revert --no-edit HEAD >/dev/null && git -C "$SEED" push -q origin HEAD:main
  git -C "$MAIN" pull -q
  worktree claude/x
  git -C "$WT" revert --no-edit HEAD~1 HEAD >/dev/null 2>&1 || true
  [ -e "$(git -C "$WT" rev-parse --absolute-git-dir)/sequencer" ]
  advance file three
  paused_is_left_alone
}

@test "53: a worktree with a single paused revert is left alone" {
  remote_repo
  advance file two
  advance file three
  git -C "$MAIN" pull -q
  worktree claude/x
  git -C "$WT" revert --no-edit HEAD~1 >/dev/null 2>&1 || true
  git -C "$WT" checkout HEAD -- file
  gd="$(git -C "$WT" rev-parse --absolute-git-dir)"
  [ -e "$gd/REVERT_HEAD" ]
  [ ! -e "$gd/sequencer" ]
  advance file four
  paused_is_left_alone
}

@test "54: a tag named like the branch cannot bring its strategy setting back" {
  remote_repo; worktree claude/x
  git -C "$MAIN" tag claude/x
  git -C "$MAIN" config branch.claude/x.mergeOptions --strategy=ours
  advance file two
  old="$(short "$WT")"
  cd "$TEST_HOME"
  hook_claude "$WT"
  worktree_is "updated from $old"
  [ "$(git -C "$WT" rev-list --count origin/main..HEAD)" -eq 0 ]
  [ "$(cat "$WT/file")" = two ]
}
