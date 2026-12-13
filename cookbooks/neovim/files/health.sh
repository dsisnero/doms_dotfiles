#!/bin/sh
# Validate the AstroNvim config with the user's real config loaded.
#
#   sh health.sh          run the checks (exit 1 and print the failures)
#   sh health.sh --key    print the state key, used by the cookbook's guard
#
# Nothing here is exotic: nvim --headless loads the config, health.lua inspects
# what it produced (mason names, the ruby-lsp command) and reports. The state
# file under ~/.local/state/nvim/ is written only when the checks pass, so a
# failing config is retried on the next deploy instead of being remembered as
# checked.
set -u

here=$(cd "$(dirname "$0")" && pwd)
config_dir="${NVIM_CONFIG_DIR:-$HOME/.config/nvim}"
# mason 2.x ships its package definitions as data under the state dir; info.json
# records the registry revision that decides which package names exist.
registry_glob="$HOME/.local/share/nvim/mason/registries/*/*/*/info.json"
state_file="${XDG_STATE_HOME:-$HOME/.local/state}/nvim/health"

state_key() {
  {
    git -C "$config_dir" rev-parse HEAD 2>/dev/null
    # uncommitted edits count too: they are what the next session will load
    git -C "$config_dir" status --porcelain 2>/dev/null
    # mason swaps package names between registry revisions
    sed -n 's/.*"version":"\([^"]*\)".*/\1/p' $registry_glob 2>/dev/null
  } | sed 's/[[:space:]]*$//'
}

if [ "${1:-}" = "--key" ]; then
  state_key
  exit 0
fi

if ! command -v nvim >/dev/null 2>&1; then
  echo "neovim: not installed, skipping the config check"
  exit 0
fi

# A first launch on a fresh machine installs plugins, which can take minutes;
# bound the check so a deploy cannot hang on it.
run_check() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 240 nvim --headless "+luafile $here/health.lua" +qa! 2>&1
  else
    nvim --headless "+luafile $here/health.lua" +qa! 2>&1
  fi
}

if output=$(run_check); then
  printf '%s\n' "$output"
  mkdir -p "$(dirname "$state_file")"
  state_key > "$state_file"
  exit 0
fi

printf '%s\n' "$output" >&2
echo "neovim: config health check failed" >&2
exit 1
