# dotfileリポジトリ内へのシンボリックリンク設定
define :dotfile, source: nil, user: nil do
  dst = File.join(node[:config_home], params[:name])
  src = params[:source].nil? ? File.join(node[:doms_dotfiles], "config", params[:name]) : params[:source]
  user = params[:user].nil? ? node[:user] : params[:user]

  execute "remove existing file/directory before symlink #{dst}" do
    command "rm -rf '#{dst}'"
    user user
    only_if { File.exist?(dst) && !File.symlink?(dst) }
  end

  # Replace the link when it points somewhere else (e.g. an old checkout
  # location after the repo moved to another volume). `ln -sfn` rewrites the
  # link itself instead of linking inside an existing directory symlink.
  execute "symlink #{dst}" do
    command "ln -sfn '#{src}' '#{dst}'"
    user user
    not_if { File.symlink?(dst) && File.readlink(dst) == src }
  end
end
