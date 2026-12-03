case node[:platform]
when "darwin", "osx"
  package "opencode"
when "windows"
  log "Not implemented"
else
  include_cookbook "mise"

  # Older revisions registered opencode through npm, whose postinstall script
  # aube blocks. Drop those entries first so they cannot shadow the aqua
  # binary; the aqua install below is the source of truth.
  {
    "npm:@opencode/cli" => 'tools."npm:@opencode/cli"',
    "opencode" => "tools.opencode"
  }.each do |tool, key|
    execute "remove legacy mise entry #{tool}" do
      user node[:user]
      command "mise unuse -g '#{tool}'"
      only_if "mise config get --global '#{key}' >/dev/null 2>&1"
    end
  end

  # Use the prebuilt binary on Linux: it has no postinstall scripts.
  mise "aqua:anomalyco/opencode" do
    exe "opencode"
  end
end
