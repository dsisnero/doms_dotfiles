define :install_font do
  name = params[:name]
  # typename = File.extname(name) == 'otf' ? 'OTF' : 'TTF'
  # `~` is not expanded by file-based resources, so build the path explicitly
  install_path = File.join(node[:home], ".local", "share", "fonts")

  directory install_path
  execute "cp '#{name}' '#{install_path}'"
end
