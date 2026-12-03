include_cookbook "dotfiles"
include_cookbook "ghq"

repos = [
  "bundai223/dotfiles",
  "fujiwara/isucon11-f",
  "itamae-kitchen/mitamae",
  "AstroNvim/astrocommunity",
  # llvm/llvm-project
  "crystal-ameba/ameba",
]
repos.each { |name| get_repo name.chomp }

pip_pkgs = %w[
  powerline-status
  powerline-gitstatus
  python-language-server
]
%w[pip pip3].each do |pip|
  pip_pkgs.each do |pkg|
    execute "mise exec -- #{pip} install #{pkg}" do
      user node[:user]
      only_if as_user(node[:user], "mise exec -- which #{pip} >/dev/null")
    end
  end
end

package "fontforge"
