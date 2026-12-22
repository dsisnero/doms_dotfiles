module RexHelper
  REX_APP_DIR = "/Applications/Rex.app"
  REX_MAC_PLIST = "#{REX_APP_DIR}/Contents/Info.plist"
  REX_MAC_CLI = "#{REX_APP_DIR}/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
  REX_APPCAST_URL = "https://blob.superlogical.com/public/rex-app/stable/appcast.xml"
  REX_RELEASES_URL = "https://blob.superlogical.com/api/releases/rex/stable"
  REX_LINUX_LOGIND_CONF = "/etc/systemd/logind.conf.d/90-rex-ac-power.conf"
  REX_LINUX_SYSTEMD_DROPIN = "rex.service.d/10-tailscale.conf"
  REX_MAC_LAUNCH_AGENT_LABEL = "com.dsisnero.rex.autostart"
  REX_MAC_KEEP_AWAKE_LABEL = "com.dsisnero.rex.keep-awake"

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

  def rex_user_uid(user)
    result = run_command("id -u #{user}", error: false)
    result.success? ? result.stdout.strip : nil
  end

  def rex_linux_systemd?
    run_command("command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]", error: false).success?
  end

  def rex_linux_gsettings_command(user, args)
    uid = rex_user_uid(user)
    return nil unless uid

    env = "XDG_RUNTIME_DIR=/run/user/#{uid} DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/#{uid}/bus"
    run_as(user, "env #{env} gsettings #{args}")
  end

  def rex_gnome_power_schema_available?(user)
    uid = rex_user_uid(user)
    return false unless uid
    return false unless File.exist?("/run/user/#{uid}/bus")

    cmd = rex_linux_gsettings_command(user, "list-schemas 2>/dev/null | grep -qx org.gnome.settings-daemon.plugins.power")
    !cmd.nil? && run_command(cmd, error: false).success?
  end

  def rex_gnome_ac_idle_disabled?(user)
    cmd = rex_linux_gsettings_command(user, "get org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type")
    return false unless cmd

    result = run_command(cmd, error: false)
    result.success? && result.stdout.strip == "'nothing'"
  end

  def rex_linux_server_installed?(user)
    uid = rex_user_uid(user)
    return false unless uid

    env = "XDG_RUNTIME_DIR=/run/user/#{uid}"
    service = run_command(run_as(user, "env #{env} systemctl --user is-enabled rex.service"), error: false)
    return false unless service.success? && service.stdout.strip == "enabled"

    active = run_command(run_as(user, "env #{env} systemctl --user is-active rex.service"), error: false)
    return false unless active.success? && active.stdout.strip == "active"

    socket = run_command(run_as(user, "env #{env} systemctl --user is-enabled rex.socket"), error: false)
    return false if socket.success? && socket.stdout.strip == "enabled"

    linger = run_command("loginctl show-user '#{user}' 2>/dev/null", error: false)
    linger.success? && !linger.stdout.match(/^Linger=yes$/).nil?
  end

  def rex_mac_login_agent_loaded?(label, uid)
    run_command("launchctl print gui/#{uid}/#{label} >/dev/null 2>&1", error: false).success?
  end

  def rex_pmset_ac_sleep_disabled?
    result = run_command("pmset -g custom 2>/dev/null", error: false)
    return false unless result.success?

    ac = result.stdout[/(?:^|\n)AC Power:\s*\n(.*?)(?=\n(?:Battery|UPS) Power:|\z)/m, 1].to_s
    !ac.match(/^\s*sleep\s+0\s*$/).nil?
  rescue => e
    MItamae.logger.warn "Failed to read macOS power settings: #{e.message}"
    false
  end

  def rex_passwordless_sudo?
    run_command("sudo -n true 2>/dev/null", error: false).success?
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

  # The Mac app owns the Rex server and keeps sessions across restarts. Disable
  # idle system sleep while on AC so paired devices can still reach the server.
  # The caffeinate LaunchAgent below does this without sudo; also persist the
  # pmset setting when passwordless sudo is available so the setting survives
  # reboots before anyone logs in.
  if rex_passwordless_sudo?
    execute "disable macOS idle sleep on AC power" do
      command "sudo -n pmset -c sleep 0"
      not_if { rex_pmset_ac_sleep_disabled? }
    end
  else
    MItamae.logger.info "Skipping system-wide pmset: passwordless sudo is unavailable; caffeinate will keep the Mac awake on AC"
  end

  uid = rex_user_uid(user)
  launch_agents_dir = "#{home}/Library/LaunchAgents"
  launch_agent = "#{RexHelper::REX_MAC_LAUNCH_AGENT_LABEL}.plist"
  launch_agent_path = "#{launch_agents_dir}/#{launch_agent}"
  launch_agent_content = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>Label</key>
      <string>#{RexHelper::REX_MAC_LAUNCH_AGENT_LABEL}</string>
      <key>ProgramArguments</key>
      <array>
        <string>/usr/bin/open</string>
        <string>-g</string>
        <string>-W</string>
        <string>-a</string>
        <string>#{RexHelper::REX_APP_DIR}</string>
      </array>
      <key>LimitLoadToSessionType</key>
      <string>Aqua</string>
      <key>RunAtLoad</key>
      <true/>
      <key>KeepAlive</key>
      <true/>
      <key>ProcessType</key>
      <string>Interactive</string>
    </dict>
    </plist>
  XML

  keep_awake_label = RexHelper::REX_MAC_KEEP_AWAKE_LABEL
  keep_awake_path = "#{launch_agents_dir}/#{keep_awake_label}.plist"
  keep_awake_content = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>Label</key>
      <string>#{keep_awake_label}</string>
      <key>ProgramArguments</key>
      <array>
        <string>/usr/bin/caffeinate</string>
        <string>-s</string>
      </array>
      <key>LimitLoadToSessionType</key>
      <string>Aqua</string>
      <key>RunAtLoad</key>
      <true/>
      <key>KeepAlive</key>
      <true/>
    </dict>
    </plist>
  XML

  # `caffeinate -s` holds a PreventSystemSleep assertion that applies only on AC
  # power and releases automatically on battery, so the Rex server stays
  # reachable on AC without requiring root or a global pmset change.
  if uid
    directory launch_agents_dir do
      owner user
      group node[:group]
      mode "755"
    end

    file keep_awake_path do
      owner user
      group node[:group]
      mode "644"
      content keep_awake_content
      notifies :run, "execute[reload rex keep-awake agent]", :immediately
    end

    execute "load rex keep-awake agent" do
      command "launchctl bootstrap gui/#{uid} '#{keep_awake_path}' 2>/dev/null || launchctl load -w '#{keep_awake_path}'"
      user user
      not_if { rex_mac_login_agent_loaded?(keep_awake_label, uid) }
    end

    execute "reload rex keep-awake agent" do
      action :nothing
      command <<~EOCMD
        launchctl bootout gui/#{uid}/#{keep_awake_label} >/dev/null 2>&1 || true
        launchctl bootstrap gui/#{uid} '#{keep_awake_path}' 2>/dev/null || launchctl load -w '#{keep_awake_path}'
      EOCMD
      user user
    end
  end

  # Keep the app (and its embedded server) running at login and restart it if
  # it exits. `open -W` waits for the app to exit, so launchd's KeepAlive can
  # relaunch it; `open -a` also reuses an already-running Rex instead of
  # starting a second instance.
  if uid && File.exist?(RexHelper::REX_APP_DIR)
    file launch_agent_path do
      owner user
      group node[:group]
      mode "644"
      content launch_agent_content
      notifies :run, "execute[reload rex login agent]", :immediately
    end

    execute "load rex login agent" do
      command "launchctl bootstrap gui/#{uid} '#{launch_agent_path}' 2>/dev/null || launchctl load -w '#{launch_agent_path}'"
      user user
      not_if { rex_mac_login_agent_loaded?(RexHelper::REX_MAC_LAUNCH_AGENT_LABEL, uid) }
    end

    execute "reload rex login agent" do
      action :nothing
      command <<~EOCMD
        launchctl bootout gui/#{uid}/#{RexHelper::REX_MAC_LAUNCH_AGENT_LABEL} >/dev/null 2>&1 || true
        launchctl bootstrap gui/#{uid} '#{launch_agent_path}' 2>/dev/null || launchctl load -w '#{launch_agent_path}'
      EOCMD
      user user
    end
  else
    MItamae.logger.warn "Skipping Rex login agent: #{RexHelper::REX_APP_DIR} is unavailable"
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

  # Stay awake on AC power so remote clients can reach this machine.
  if rex_gnome_power_schema_available?(user)
    execute "disable GNOME idle suspend on AC power" do
      command rex_linux_gsettings_command(user, "set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type nothing")
      not_if { rex_gnome_ac_idle_disabled?(user) }
    end
  else
    MItamae.logger.info "Skipping GNOME AC idle setting: gsettings power schema is unavailable"
  end

  # COSMIC's idle daemon has its own suspend timer (default 30 min on AC)
  # that GNOME gsettings and logind IdleAction do not control.
  cosmic_config_dir = "#{node[:config_home]}/cosmic"
  if File.exist?("/usr/bin/cosmic-idle") || File.directory?(cosmic_config_dir)
    cosmic_idle_dir = "#{cosmic_config_dir}/com.system76.CosmicIdle/v1"

    [cosmic_config_dir, File.dirname(cosmic_idle_dir), cosmic_idle_dir].each do |dir|
      directory dir do
        owner user
        group node[:group]
        mode "755"
      end
    end

    file "#{cosmic_idle_dir}/suspend_on_ac_time" do
      owner user
      group node[:group]
      mode "644"
      content "None"
    end
  end

  cli = rex_cli_path
  if cli && rex_linux_systemd?
    logind_dir = File.dirname(RexHelper::REX_LINUX_LOGIND_CONF)
    directory logind_dir do
      owner "root"
      group "root"
      mode "755"
    end

    file RexHelper::REX_LINUX_LOGIND_CONF do
      owner "root"
      group "root"
      mode "644"
      content <<~CONF
        # Managed by doms_dotfiles. Keep remote clients reachable on AC power.
        [Login]
        IdleAction=ignore
        HandleLidSwitchExternalPower=ignore
        HandleLidSwitchDocked=ignore
      CONF
      notifies :run, "execute[reload systemd-logind]", :immediately
    end

    execute "reload systemd-logind" do
      action :nothing
      command "systemctl kill --signal=SIGHUP systemd-logind"
    end

    uid = rex_user_uid(user)
    if uid
      user_systemd_dir = "#{node[:config_home]}/systemd/user"
      dropin_path = "#{user_systemd_dir}/#{RexHelper::REX_LINUX_SYSTEMD_DROPIN}"

      directory user_systemd_dir do
        owner user
        group node[:group]
        mode "755"
      end

      directory File.dirname(dropin_path) do
        owner user
        group node[:group]
        mode "755"
      end

      # On Linux `rex server install` rejects server flags; persistent flags
      # such as built-in Tailscale belong in a systemd user drop-in.
      file dropin_path do
        owner user
        group node[:group]
        mode "644"
        content <<~CONF
          # Managed by doms_dotfiles.
          [Service]
          ExecStart=
          ExecStart=#{cli} server run --log-format text --tailscale
        CONF
        notifies :run, "execute[reload rex user systemd units]", :immediately
      end

      execute "reload rex user systemd units" do
        action :nothing
        command run_as(user, "env XDG_RUNTIME_DIR=/run/user/#{uid} systemctl --user daemon-reload")
      end

      # Run the server at boot and keep it running while logged out. The
      # package install enables rex.socket (start on first connection); switch
      # to rex.service directly so there is never an "inactive (dead)" server
      # waiting for a client. Lingering keeps the user manager alive across
      # logouts and reboots.
      execute "install rex server service" do
        command <<~EOCMD
          set -e
          #{run_as(user, "env XDG_RUNTIME_DIR=/run/user/#{uid} DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/#{uid}/bus '#{cli}' server install")}
          #{run_as(user, "env XDG_RUNTIME_DIR=/run/user/#{uid} DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/#{uid}/bus systemctl --user disable --now rex.socket")}
          #{run_as(user, "env XDG_RUNTIME_DIR=/run/user/#{uid} DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/#{uid}/bus systemctl --user enable --now rex.service")}
        EOCMD
        not_if { rex_linux_server_installed?(user) }
      end

      execute "enable lingering for rex server" do
        command "loginctl enable-linger '#{user}'"
        not_if "loginctl show-user '#{user}' 2>/dev/null | grep -qx 'Linger=yes'"
      end
    else
      MItamae.logger.warn "Skipping Rex server service install: could not determine uid for #{user}"
    end
  elsif cli.nil?
    MItamae.logger.warn "Skipping Rex server service install: rex binary not found"
  else
    MItamae.logger.info "Skipping Rex server service install: systemd is unavailable"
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
