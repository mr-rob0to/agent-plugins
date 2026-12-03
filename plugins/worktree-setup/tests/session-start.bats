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
    echo "printf '%s|%s\\n' \"\$*\" \"\${GIT_TERMINAL_PROMPT-}\" >> '$TEST_HOME/ssh-args'"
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
  [[ "$(cat "$TEST_HOME/ssh-args")" == *"-o BatchMode=yes"*"|0" ]]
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
