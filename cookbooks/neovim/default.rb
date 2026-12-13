include_recipe "dependency.rb"
include_cookbook "mise"

node.reverse_merge!(
  neovim: {
    version: "stable"
  }
)

config_home = node[:config_home]

case node[:platform]
when "darwin"
  package "neovim"
else
  mise "neovim" do
    backend "aqua"
    exe "nvim"
  end
end

include_cookbook "ghq"

my_repos = node[:my_repos]

get_repo("dsisnero/astronvim_config")

src = File.join(my_repos, "astronvim_config")
dst = File.join(config_home, "nvim")

link dst do
  to src
  user node[:user]
  force true
  # a real config directory is not ours to replace; a link (even a stale one) is
  only_if { !File.exist?(dst) || File.symlink?(dst) }
end

# --- config health check -----------------------------------------------------
# Cloning and linking the config says nothing about whether it works. Both bugs
# found while setting Ruby up were invisible until the editor was used: a Mason
# package name the registry does not know (which aborted `:MasonToolsUpdate`,
# i.e. <leader>up) and a language-server command that only exists in projects
# whose bundle includes the gem (which left buffers with no server at all).
# files/health.lua loads the config headlessly and checks both; files/health.sh
# wraps it with a state file so a passing run is not repeated.
#
# Warn-only, like the helix cookbook's tolerant grammar fetch: Mason installs
# packages at runtime, so the first run on a fresh machine can be slow or
# offline and a config problem must not abort a deploy. The state key is written
# only when the checks pass, so failures are retried on the next run.
nvim_health_script = File.join(node[:doms_dotfiles], "cookbooks", "neovim", "files", "health.sh")
nvim_health_state = File.join(node[:state_home], "nvim", "health")
# Skip machines where nvim has never run: the first launch installs the plugin
# set, which does not belong in a deploy.
nvim_plugins_installed = File.directory?(File.join(node[:home], ".local", "share", "nvim", "lazy", "lazy.nvim"))

nvim_health_key = lambda do
  run_command("sh #{nvim_health_script} --key", error: false).stdout.strip
end

execute "neovim config health check" do
  command "if ! out=$(sh #{nvim_health_script}); then " \
    "printf '%s\n' \"$out\" >&2; echo 'neovim: config health check failed' >&2; fi"
  user node[:user]
  only_if {
    key = nvim_health_key.call
    !key.empty? && (!File.exist?(nvim_health_state) || File.read(nvim_health_state).strip != key)
  }
end if nvim_plugins_installed
