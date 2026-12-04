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

  # `force` lets the link resource replace a link left over from a moved
  # checkout (without it, it fails with "File exists"). The resource handles
  # this on every platform, unlike a hand-rolled `ln -sfn`.
  link dst do
    to src
    user user
    force true
  end
end
