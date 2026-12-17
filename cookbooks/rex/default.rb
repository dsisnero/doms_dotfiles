module RexHelper
  REX_APP = "/Applications/Rex.app"
  REX_PLIST = "#{REX_APP}/Contents/Info.plist"
  REX_CLI = "#{REX_APP}/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
  REX_APPCAST_URL = "https://blob.superlogical.com/public/rex-app/stable/appcast.xml"

  def rex_installed_build
    return nil unless File.exist?(REX_PLIST)

    result = run_command("/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' '#{REX_PLIST}' 2>/dev/null", error: false)
    if result.success?
      build = result.stdout.strip
      return build.empty? ? nil : build
    end
    nil
  rescue => e
    MItamae.logger.warn "Failed to read installed Rex build: #{e.message}"
    nil
  end

  def rex_latest_release
    result = run_command("curl -fsSL --retry 3 '#{REX_APPCAST_URL}'", error: false)
    unless result.success?
      MItamae.logger.warn "Failed to fetch Rex appcast: #{result.stderr}"
      return nil
    end

    item = result.stdout[/<item>.*?<\/item>/m]
    return nil unless item

    build = item[/<sparkle:version>\s*(\d+)\s*<\/sparkle:version>/, 1]
    url = item[/<enclosure[^>]*\burl="([^"]+)"/, 1]
    return nil unless build && url

    {version: build, url: url}
  rescue => e
    MItamae.logger.warn "Failed to parse Rex appcast: #{e.message}"
    nil
  end

  def rex_skills_current?
    return false unless File.exist?(REX_CLI)

    result = run_command("'#{REX_CLI}' --autostart=false skill setup --agent codex --agent opencode --dry-run --json", error: false)
    return false unless result.success?

    changes = []
    result.stdout.scan(/"change":\s*"([^"]+)"/) do |match|
      changes << match[0]
    end
    !changes.empty? && changes.all? { |change| change == "unchanged" || change == "skipped" }
  rescue => e
    MItamae.logger.warn "Failed to check Rex agent skill status: #{e.message}"
    false
  end
end

::MItamae::RecipeContext.include RexHelper
::MItamae::ResourceContext.include RexHelper

case node[:platform]
when "osx", "darwin"
  home = node[:home]
  user = node[:user]

  latest = rex_latest_release
  installed_build = rex_installed_build
  MItamae.logger.info "Rex installed build: #{installed_build || 'not installed'}"
  MItamae.logger.info "Rex latest build: #{latest ? latest[:version] : 'unknown'}"

  needs_install = if latest.nil?
    !File.exist?(RexHelper::REX_APP)
  else
    installed_build.nil? || version_less_than?(installed_build, latest[:version])
  end

  if needs_install && latest
    dmg_path = "/tmp/Rex-#{latest[:version]}.dmg"
    volume = "/Volumes/Rex"

    execute "download rex dmg" do
      command "curl -fL --retry 3 -o '#{dmg_path}' '#{latest[:url]}'"
      user user
      notifies :run, "execute[mount rex dmg]", :immediately
    end

    execute "mount rex dmg" do
      action :nothing
      user user
      command "hdiutil attach '#{dmg_path}' -nobrowse -readonly -quiet"
      notifies :run, "execute[install rex app]", :immediately
    end

    execute "install rex app" do
      action :nothing
      user user
      command <<~EOCMD
        rm -rf '#{RexHelper::REX_APP}'
        cp -R '#{volume}/Rex.app' '/Applications/'
      EOCMD
      notifies :run, "execute[unmount rex dmg]", :immediately
    end

    execute "unmount rex dmg" do
      action :nothing
      user user
      command "hdiutil detach '#{volume}' -quiet"
      notifies :run, "execute[remove rex dmg]", :immediately
    end

    execute "remove rex dmg" do
      action :nothing
      user user
      command "rm -f '#{dmg_path}'"
    end
  end

  directory "#{home}/.local/bin" do
    owner user
    group node[:group]
    mode "755"
  end

  # The CLI used to live only inside the app bundle; expose it on PATH so
  # the Codex hook and `rex` invocations in agent sessions can find it.
  link "#{home}/.local/bin/rex" do
    to RexHelper::REX_CLI
    user user
    force true
  end

  # Install/refresh the agent skill and hook for Codex and OpenCode. The
  # command is idempotent; the guard skips execution when both are current.
  execute "install rex agent skills" do
    command "'#{RexHelper::REX_CLI}' --autostart=false skill setup --agent codex --agent opencode"
    user user
    only_if { File.exist?(RexHelper::REX_CLI) }
    not_if { rex_skills_current? }
  end
when "debian", "ubuntu", "mint", "pop", "fedora", "redhat", "amazon", "arch", "opensuse"
  MItamae.logger.info "Rex is only installed on macOS by this cookbook"
else
  log "Rex install is not implemented for #{node[:platform]}"
end
