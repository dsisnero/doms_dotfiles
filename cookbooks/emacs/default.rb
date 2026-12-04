case node[:platform]
when "debian", "ubuntu", "mint"
  include_cookbook "aspell"

  package "emacs"
when "fedora", "redhat", "amazon"
  raise NotImplementedError
when "osx", "darwin"
  raise NotImplementedError
when "arch"
  include_cookbook "yay"
  include_cookbook "aspell"
  yay "cmigemo"

  package "emacs"
when "opensuse"
  raise NotImplementedError
else
  raise NotImplementedError
end

get_repo "kenjimyzk/spacemacs-japanese"
get_repo "syl20bnr/spacemacs"

emacs_d = File.join(node[:home], ".emacs.d")
spacemacs_src = File.join(node[:repos], "github.com", "syl20bnr", "spacemacs")
japanese_link = File.join(node[:config_home], "spacemacs", "layers", "japanese")
japanese_src = File.join(node[:repos], "github.com", "kenjimyzk", "spacemacs-japanese")

# Only create the link when nothing is there or when it is already a link: a
# real directory is the user's own config and must never be clobbered.
link emacs_d do
  to spacemacs_src
  user node[:user]
  force true
  only_if { !File.exist?(emacs_d) || File.symlink?(emacs_d) }
end

# spacemacs-japanese
link japanese_link do
  to japanese_src
  user node[:user]
  force true
  only_if { !File.exist?(japanese_link) || File.symlink?(japanese_link) }
end
