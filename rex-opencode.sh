#!/usr/bin/env bash
set -euo pipefail

# The dotfiles export XDG_RUNTIME_DIR on macOS, which makes the CLI use a
# separate server socket from the Rex Mac app. Clear it so sessions created
# here appear in the app (and are visible to paired iPad/iPhone clients).
if [ "$(uname -s)" = "Darwin" ]; then
  unset XDG_RUNTIME_DIR
fi

REPOS="${REPOS_DIR:-/Volumes/extreme_ssd/repos/github.com/dsisnero}"
repos=(doms_dotfiles crig railcar)

command -v rex >/dev/null 2>&1 || {
  echo "rex not found in PATH" >&2
  exit 1
}
command -v opencode >/dev/null 2>&1 || {
  echo "opencode not found in PATH" >&2
  exit 1
}

for repo in "${repos[@]}"; do
  if [ ! -d "$REPOS/$repo" ]; then
    echo "Missing repo directory: $REPOS/$repo" >&2
    exit 1
  fi
done

for repo in "${repos[@]}"; do
  echo "Starting OpenCode session: $repo"
  created=$(rex new "$repo" \
    -c "$REPOS/$repo" \
    --window opencode \
    --interactive \
    --json \
    -- opencode)

  session_id=$(printf '%s' "$created" | sed -n \
    's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
  if [ -n "$session_id" ]; then
    printf '  session_id: %s\n' "$session_id"
  fi
done
