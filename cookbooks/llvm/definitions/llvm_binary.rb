define :llvm_binary, name: nil, source: nil do
  binary_name = params[:name]
  source_name = params[:source] || binary_name
  user_bin = node[:user_bin] || File.join(node[:home], ".local", "bin")
  link_path = File.join(user_bin, binary_name)

  source_path = if node[:platform] == "darwin" || node[:platform] == "osx"
    # Resolve the Homebrew cellar here rather than in the command: the link
    # resource needs a real path, not a `$(brew --prefix llvm)` substitution.
    result = run_command("brew --prefix llvm", error: false)
    result.success? ? File.join(result.stdout.strip, "bin", source_name) : nil
  else
    "/usr/bin/#{source_name}"
  end

  directory user_bin do
    owner node[:user]
    group node[:group] || node[:user]
    mode "755"
  end

  if source_path
    link link_path do
      to source_path
      user node[:user]
      force true
      only_if "test -x '#{source_path}'"
    end
  else
    MItamae.logger.warn "llvm: cannot resolve a prefix for #{source_name}, skipping link #{link_path}"
  end
end
