#!/usr/bin/env bash
set -euo pipefail

# Start one Rex session per repo with an OpenCode tab and a Codex tab.

# The dotfiles export XDG_RUNTIME_DIR on macOS, which makes the CLI use a
# separate server socket from the Rex Mac app. Clear it so sessions created
# here appear in the app (and are visible to paired iPad/iPhone clients).
if [ "$(uname -s)" = "Darwin" ]; then
  unset XDG_RUNTIME_DIR
fi

REPOS="${REPOS_DIR:-/Volumes/extreme_ssd/repos/github.com/dsisnero}"
repos=(doms_dotfiles crig railcar)

for cmd in rex opencode codex; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "$cmd not found in PATH" >&2
    exit 1
  }
done

for repo in "${repos[@]}"; do
  if [ ! -d "$REPOS/$repo" ]; then
    echo "Missing repo directory: $REPOS/$repo" >&2
    exit 1
  fi
done

for repo in "${repos[@]}"; do
  echo "Starting OpenCode + Codex session: $repo"
  created=$(rex new "$repo" \
    -c "$REPOS/$repo" \
    --window opencode \
    --interactive \
    --json \
    -- opencode)

  session_id=$(printf '%s' "$created" | sed -n \
    's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
  if [ -z "$session_id" ]; then
    echo "Could not determine session ID for $repo" >&2
    exit 1
  fi
  printf '  session_id: %s\n' "$session_id"

  codex_window=$(rex window new \
    -s "$session_id" \
    codex \
    -c "$REPOS/$repo" \
    --interactive \
    --focus=false \
    --json \
    -- codex)

  codex_window_id=$(printf '%s' "$codex_window" | sed -n \
    's/.*"window_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
  if [ -n "$codex_window_id" ]; then
    printf '  codex window_id: %s\n' "$codex_window_id"
  fi
done
