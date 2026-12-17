module RexHelper
  REX_APP_DIR = "/Applications/Rex.app"
  REX_MAC_PLIST = "#{REX_APP_DIR}/Contents/Info.plist"
  REX_MAC_CLI = "#{REX_APP_DIR}/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
  REX_APPCAST_URL = "https://blob.superlogical.com/public/rex-app/stable/appcast.xml"
  REX_RELEASES_URL = "https://blob.superlogical.com/api/releases/rex/stable"

  def rex_installed_build
    return nil unless File.exist?(REX_MAC_PLIST)

    result = run_command("/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' '#{REX_MAC_PLIST}' 2>/dev/null", error: false)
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

  def rex_latest_version
    if windows?
      result = run_command("powershell -NoProfile -Command \"(Invoke-RestMethod -Uri '#{REX_RELEASES_URL}').version\"", error: false)
    else
      result = run_command("curl -fsSL --retry 3 '#{REX_RELEASES_URL}'", error: false)
    end
    return nil unless result.success?

    version = if windows?
      result.stdout.strip
    else
      result.stdout[/"version":\s*"([^"]+)"/, 1]
    end
    version && !version.empty? ? version : nil
  rescue => e
    MItamae.logger.warn "Failed to fetch latest Rex version: #{e.message}"
    nil
  end

  def rex_windows_cli_path
    local_app_data = ENV["LOCALAPPDATA"].to_s.tr("\\", "/")
    "#{local_app_data}/Programs/Rex/rex.exe"
  end

  def rex_windows_path(path)
    path.tr("/", "\\")
  end

  def rex_cli_path
    candidates = if windows?
      [rex_windows_cli_path]
    elsif node[:platform] == "darwin" || node[:platform] == "osx"
      [REX_MAC_CLI, "#{node[:home]}/.local/bin/rex"]
    else
      ["#{node[:user_bin]}/rex", "#{node[:home]}/.local/bin/rex", "/usr/local/bin/rex", "/usr/bin/rex"]
    end
    candidates.each do |path|
      return path if File.exist?(path)
    end
    nil
  end

  def rex_installed_version
    cli = rex_cli_path
    return nil unless cli

    if windows?
      result = run_command("powershell -NoProfile -Command \"& '#{rex_windows_path(cli)}' --autostart=false version\"", error: false)
    else
      result = run_command("'#{cli}' --autostart=false version", error: false)
    end
    return nil unless result.success?

    match = result.stdout.match(/^rex\s+(\S+)/)
    match ? match[1] : nil
  rescue => e
    MItamae.logger.warn "Failed to read installed Rex version: #{e.message}"
    nil
  end

  def rex_skills_current?(cli)
    return false if cli.nil? || !File.exist?(cli)

    args = "--autostart=false skill setup --agent codex --agent opencode --dry-run --json"
    cmd = if windows?
      "powershell -NoProfile -Command \"& '#{rex_windows_path(cli)}' #{args}\""
    else
      "'#{cli}' #{args}"
    end
    result = run_command(cmd, error: false)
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

  def rex_skill_setup_command(cli)
    if windows?
      "powershell -NoProfile -ExecutionPolicy Bypass -Command \"& '#{rex_windows_path(cli)}' --autostart=false skill setup --agent codex --agent opencode\""
    else
      "'#{cli}' --autostart=false skill setup --agent codex --agent opencode"
    end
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
    !File.exist?(RexHelper::REX_APP_DIR)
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
        rm -rf '#{RexHelper::REX_APP_DIR}'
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
    to RexHelper::REX_MAC_CLI
    user user
    force true
  end

  # Install/refresh the agent skill and hook for Codex and OpenCode. The
  # command is idempotent; the guard skips execution when both are current.
  execute "install rex agent skills" do
    command rex_skill_setup_command(RexHelper::REX_MAC_CLI)
    user user
    only_if { File.exist?(RexHelper::REX_MAC_CLI) }
    not_if { rex_skills_current?(RexHelper::REX_MAC_CLI) }
  end

when "debian", "ubuntu", "mint", "pop", "fedora", "redhat", "amazon", "arch", "opensuse", "alpine"
  user = node[:user]

  latest_version = rex_latest_version
  installed_version = rex_installed_version
  MItamae.logger.info "Rex installed version: #{installed_version || 'not installed'}"
  MItamae.logger.info "Rex latest version: #{latest_version || 'unknown'}"

  needs_install = if latest_version.nil?
    rex_cli_path.nil?
  else
    installed_version.nil? || version_less_than?(installed_version, latest_version)
  end

  directory node[:user_bin] do
    owner user
    group node[:group]
    mode "755"
  end

  # Official installer adds the Rex package repository and installs/upgrades
  # the rex package as root (or falls back to a per-user binary if unprivileged).
  execute "install rex" do
    command "curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh"
    only_if { needs_install }
  end

  execute "install rex agent skills" do
    command <<~EOCMD
      for p in '#{node[:user_bin]}/rex' /usr/local/bin/rex /usr/bin/rex; do
        if [ -x "$p" ]; then
          "$p" --autostart=false skill setup --agent codex --agent opencode
          exit $?
        fi
      done
      echo "rex binary not found" >&2
      exit 1
    EOCMD
    user user
    only_if { !rex_cli_path.nil? }
    not_if { rex_skills_current?(rex_cli_path) }
  end

when "windows"
  cli = rex_windows_cli_path

  latest_version = rex_latest_version
  installed_version = rex_installed_version
  MItamae.logger.info "Rex installed version: #{installed_version || 'not installed'}"
  MItamae.logger.info "Rex latest version: #{latest_version || 'unknown'}"

  needs_install = if latest_version.nil?
    !File.exist?(cli)
  else
    installed_version.nil? || version_less_than?(installed_version, latest_version)
  end

  # Zip install from the official release API: per-user, no admin, the same
  # layout the WinGet zip option documents.
  execute "install rex" do
    interpreter "powershell"
    command <<~PS1
      $ErrorActionPreference = 'Stop'
      [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

      $release = Invoke-RestMethod -Uri '#{RexHelper::REX_RELEASES_URL}'
      $rawArch = $env:PROCESSOR_ARCHITEW6432
      if (-not $rawArch) { $rawArch = $env:PROCESSOR_ARCHITECTURE }
      $arch = if ($rawArch -and $rawArch.ToUpperInvariant() -eq 'ARM64') { 'arm64' } else { 'amd64' }
      $filename = "rex-windows-$arch.zip"
      $artifact = $release.artifacts | Where-Object { $_.filename -eq $filename } | Select-Object -First 1
      if (-not $artifact) { throw "No Rex artifact named $filename in the stable release" }

      $dest = Join-Path $env:LOCALAPPDATA 'Programs\\Rex'
      $zip = Join-Path $env:TEMP "rex-$($release.version)-$arch.zip"
      $staging = Join-Path $env:TEMP "rex-staging-$([guid]::NewGuid().ToString('N'))"

      Invoke-WebRequest -UseBasicParsing -Uri $artifact.downloadUrl -OutFile $zip
      $hash = (Get-FileHash -Algorithm SHA256 -Path $zip).Hash.ToLowerInvariant()
      if ($hash -ne $artifact.sha256.ToLowerInvariant()) {
        Remove-Item -Force $zip
        throw "Rex checksum mismatch for $filename"
      }

      Expand-Archive -Path $zip -DestinationPath $staging -Force
      New-Item -ItemType Directory -Force -Path $dest | Out-Null
      Get-ChildItem -Path $dest -Force | Remove-Item -Recurse -Force
      Copy-Item -Path (Join-Path $staging '*') -Destination $dest -Recurse -Force
      Remove-Item -Recurse -Force $staging
      Remove-Item -Force $zip

      $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
      $parts = @()
      if ($userPath) {
        $parts = $userPath -split ';' | Where-Object { $_ -and ($_.TrimEnd('\\') -ine $dest.TrimEnd('\\')) }
      }
      $parts += $dest
      [Environment]::SetEnvironmentVariable('Path', ($parts -join ';'), 'User')
    PS1
    only_if { needs_install }
  end

  execute "install rex agent skills" do
    interpreter "powershell"
    command rex_skill_setup_command(cli)
    only_if { File.exist?(cli) }
    not_if { rex_skills_current?(cli) }
  end
else
  log "Rex install is not implemented for #{node[:platform]}"
end
