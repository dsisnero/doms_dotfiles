include_cookbook "ghq"
include_cookbook "rust"
ghq_root = node[:ghq_root]
config_home = node[:config_home]
node[:user]
home = node[:home]
doms_dotfiles = node[:doms_dotfiles]
config_dir = node[:config_home]
node[:zshrc_config]

# mise "helix" do
#   exe "hx"
# end

dest = "#{config_dir}/helix/snippets"
src = "#{doms_dotfiles}/config/helix/snippets"

link dest do
  to src
  user node[:user]
  force true
  # a real directory is not ours to replace; a link (even a stale one) is
  only_if { !File.exist?(dest) || File.symlink?(dest) }
end

# # Special handling for snippets directory
# execute "symlink helix snippets" do
#   command "ln -sfT #{doms_dotfiles}/config/helix/snippets #{config_dir}/helix/snippets"
#   user user
#   only_if {File.directory? "#{doms_dotfiles}/config/helix/snippets" }
#   not_if "test -L #{config_dir}/helix/snippets"
# end

# Raspberry Pi specific packages (if running on ARM architecture)
if rasppi?
  mise "helix"
else
  get_repo("helix-editor/helix")

  dir = File.join(ghq_root, "github.com/helix-editor/helix")
  helix_state = File.join(node[:state_home], "helix")
  master_fetch_stamp = File.join(helix_state, "master-fetch")
  built_sha_file = File.join(helix_state, "built-sha")
  # Follow upstream but not on every run: master is where the newest grammar
  # revs, their query files and language-server defaults come from, and those
  # three only make sense as a set (see the grammars section below).
  refresh_interval = 2 * 24 * 60 * 60

  execute "helix fetch origin master" do
    # The stamp is only touched when the fetch succeeded, so an offline run is
    # retried next time instead of being remembered for two days.
    command "mkdir -p #{helix_state} && { git fetch --quiet origin master && " \
      "touch #{master_fetch_stamp}; } || echo 'helix: git fetch failed, keeping the current checkout'"
    cwd dir
    user node[:user]
    only_if {
      File.directory?(File.join(dir, ".git")) &&
        (!File.exist?(master_fetch_stamp) ||
          (Time.now.to_i - File.stat(master_fetch_stamp).mtime.to_i) >= refresh_interval)
    }
  end

  # Fast-forward only: when upstream is already an ancestor of HEAD (equal, or
  # this checkout has its own commits) there is nothing to do. A diverged branch
  # is not merged here -- that would quietly mix trees -- and only warns.
  execute "helix fast-forward master" do
    command "git merge --ff-only --quiet origin/master || echo 'helix: origin/master is not " \
      "a fast-forward (local commits?); building the checkout as it is'"
    cwd dir
    user node[:user]
    not_if {
      run_command("git -C #{dir} merge-base --is-ancestor origin/master HEAD", error: false).success?
    }
  end

  # Build only when the checkout moved. The sha is recorded after a successful
  # install, so a master that does not compile is retried on the next run
  # instead of being remembered as built.
  cargo_bin = File.join((node[:rust] || {})[:cargo_home].to_s, "bin", "cargo")
  cargo_bin = File.join(home, ".cargo", "bin", "cargo") unless File.exist?(cargo_bin)
  cargo_bin = "cargo" unless File.exist?(cargo_bin)
  execute "helix build from checkout" do
    command "( cd #{dir} && #{cargo_bin} install --locked --path helix-term ) && " \
      "git -C #{dir} rev-parse HEAD > #{built_sha_file}"
    user node[:user]
    not_if {
      head = run_command("git -C #{dir} rev-parse HEAD", error: false).stdout.strip
      !head.empty? && File.exist?(built_sha_file) && File.read(built_sha_file).strip == head
    }
  end

  # Two helix installs cannot share one runtime. `mise use -g helix@latest` puts
  # its own hx directory ahead of ~/.cargo/bin in interactive shells, so `hx`
  # silently runs an old release instead of the checkout built above. That is not
  # cosmetic: the 25.07.1 release cannot drive lldb-dap at all (every
  # :debug-start fails with "Failed to start debug client: server closed the
  # stream"), and its tree-sitter ABI does not match grammars built here against
  # this checkout. Since the editor is the checkout, drop the mise copy; it is
  # easy to re-add by accident (`mise use -g helix`) and fails silently.
  #
  # The shim is removed alongside the install: `mise uninstall` leaves
  # ~/.local/share/mise/shims/hx behind. mise regenerates shims later in a deploy
  # (and at shell activation), so this only matters right after the uninstall and
  # is deliberately not guarded on the shim's presence -- a leftover shim
  # dispatches to the next hx on PATH, i.e. the build above, which is correct.
  mise_hx_shim = File.join(home, ".local", "share", "mise", "shims", "hx")
  execute "helix: remove mise-managed helix" do
    command "mise uninstall helix >/dev/null 2>&1; " \
      "mise use -g --rm helix >/dev/null 2>&1; mise reshim >/dev/null 2>&1; " \
      "rm -f #{mise_hx_shim}; true"
    user node[:user]
    only_if { run_command("mise ls helix 2>/dev/null | grep -q .", error: false).success? }
  end

  src = File.expand_path(File.join(dir, "runtime"))
  dest = "#{config_home}/helix/runtime"
  link dest do
    to src
    user node[:user]
    force true
    only_if { !File.exist?(dest) || File.symlink?(dest) }
  end

end

# --- grammars ---------------------------------------------------------------
# Background, worth keeping in mind when touching this file:
#
# * https://docs.helix-editor.com/guides/adding_languages.html - supporting a
#   language takes three separate pieces, not one:
#     1. a [[language]] entry in languages.toml (file types, servers, formatter)
#     2. a [[grammar]] entry (where the tree-sitter parser comes from)
#     3. runtime/queries/<name>/ query files (highlights, indents, textobjects...)
#   The guide also notes that after switching branches/revisions you must run
#   `hx --grammar fetch` and `hx --grammar build`, and that queries are only
#   found if HELIX_RUNTIME points at the runtime dir being developed.
# * https://github.com/helix-editor/helix/discussions/11379 - answered by helix
#   maintainer kirawi: fetching a grammar does *not* install its queries. "Yes,
#   you have to copy over the queries over to
#   ~/.config/helix/runtime/queries/<lang> and likely do some tinkering. Queries
#   are supposed to be tailored to each editor so it's not desirable in most
#   cases to use the queries in the grammar source folder." Whatever .scm files a
#   fetched grammar repo ships are therefore ignored by helix.
# * `hx --health <lang>` only reports whether the query files *exist*, it does
#   not compile them. A broken query shows up as `helix_core::syntax [ERROR]
#   Failed to compile highlights for '<lang>'` in the helix log
#   (~/.cache/helix/helix.log here), so that is the way to verify edits.
#
# In practice: `--grammar fetch|build` only installs what is declared under
# [[grammar]] in the *merged* languages.toml (built-in defaults + the user file
# written by cookbooks/dotfiles), it only produces the parser, and it writes to
# runtime_dirs().first() - always <config>/helix/runtime, i.e. the link above ->
# the helix checkout. Queries are installed separately below (see "queries"), and
# any language helix does not ship must be declared by hand in
# cookbooks/dotfiles/templates/helix/languages.toml.erb.
#
# Read that "merged" carefully: ruby and crystal are *built in*, so their pins
# live in the editor, not in our template. They therefore go stale the moment the
# editor moves -- a fast-forward on desktop, a mise release bump on a Pi -- while
# the parsers already built in runtime/grammars stay at the old rev. `hx
# --grammar fetch` does fix that (it re-clones any grammar whose pinned rev
# moved), but only if it is actually run, so the fetch/build guards below also
# compare against the editor that built them (grammar_state_id_cmd).
helix_languages = File.join(config_home, "helix", "languages.toml")
grammar_root = File.join(config_home, "helix", "runtime", "grammars")
dylib_ext = windows? ? "dll" : "so"
helix_checkout = File.join(ghq_root, "github.com/helix-editor/helix")
grammar_state_file = File.join(node[:state_home], "helix", "grammars-state")

# [[grammar]] entries as rendered into languages.toml, as [name, rev, subpath].
# The template writes them as inline tables, e.g.
#   source = { git = "https://...", rev = "abc123", subpath = "tree-sitter-x" }
declared_grammars = []
if File.exist?(helix_languages)
  entry = nil
  File.read(helix_languages).each_line do |line|
    stripped = line.strip
    if stripped.start_with?("[[grammar]]")
      entry = [nil, nil, nil]
      declared_grammars << entry
    elsif stripped.start_with?("[")
      entry = nil
    elsif entry && stripped.start_with?("name = ")
      match = stripped.match(/name = "([^"]+)"/)
      entry[0] = match[1] if match
    elsif entry && stripped.start_with?("source = ")
      match = stripped.match(/rev = "([^"]+)"/)
      entry[1] = match[1] if match
      match = stripped.match(/subpath = "([^"]+)"/)
      entry[2] = match[1] if match
    end
  end
  declared_grammars = declared_grammars.select { |grammar| grammar[0] }
end

rust_cargo_home = (node[:rust] || {})[:cargo_home].to_s
hx_candidates = [
  File.join(rust_cargo_home, "bin", "hx"),               # cargo build below
  File.join(home, ".local", "bin", "hx"),                # mise shims / manual
  File.join(home, ".local", "share", "mise", "shims", "hx")
]
hx_cmd = hx_candidates.find { |candidate| File.exist?(candidate) } || ""

# What grammar_state_file is keyed to, as a shell command whose stdout is the id.
# Two shapes, because the editor comes from two places:
#
#  * desktop: helix is built from the checkout above, so its built-in grammar
#    pins (ruby, crystal, the queries) track the checkout's commit.
#  * a Pi: `mise "helix"` installs a release, there is no checkout to compare,
#    and `git -C <missing>` yields an empty id -- which made grammars_recorded
#    permanently false and re-ran the whole fetch/build sweep on every deploy.
#    The release version is the equivalent key there: a mise upgrade moves the
#    built-in pins exactly like a fast-forward does.
grammar_state_id_cmd =
  if File.directory?(File.join(helix_checkout, ".git"))
    "git -C #{helix_checkout} rev-parse HEAD"
  else
    "#{hx_cmd} --version"
  end

if hx_cmd.empty?
  MItamae.logger.warn "helix: hx not found in #{hx_candidates.inspect}, skipping grammar install"
else
  # Guards run at resource-run time (and are lambdas so `run_command` runs in
  # recipe context): after `--grammar fetch` sees a rev mismatch it *deletes* and
  # re-clones the grammar dir, so a stale `.so` is only visible once fetch ended.
  grammar_source_dir = lambda do |grammar|
    File.join(grammar_root, "sources", grammar[0])
  end

  # A grammar is current when its source is checked out at the pinned rev. A
  # branch/tag pin (asciidoc uses rev = "master") can't be compared to a HEAD sha
  # without hitting the network, so it only has to exist.
  grammars_current = lambda do
    declared_grammars.all? do |grammar|
      rev = grammar[1]
      source_dir = grammar_source_dir.call(grammar)
      if !File.directory?(source_dir)
        false
      elsif rev && rev.match(/\A[0-9a-f]{7,40}\z/)
        run_command("git -C #{source_dir} rev-parse HEAD", error: false).stdout.strip.start_with?(rev)
      else
        true
      end
    end
  end

  # A declared parser library is present. Its *freshness* is left to helix: `hx
  # --grammar build` recompiles exactly what its own needs_recompile says. mtime
  # comparisons against parser.c are deliberately avoided -- branch-pinned
  # grammars (asciidoc pins rev = "master") are re-cloned by every fetch, so
  # identical sources come back with new timestamps and any lib-older-than-source
  # test would be permanently false.
  parsers_present = lambda do
    declared_grammars.all? do |grammar|
      File.exist?(File.join(grammar_root, "#{grammar[0]}.#{dylib_ext}"))
    end
  end

  # Everything the parsers depend on, in one comparable blob: the editor (see
  # grammar_state_id_cmd -- checkout commit, or release version on a Pi) plus the
  # rendered languages.toml (our own [[grammar]] pins and any language we add).
  # Recording it after a successful build is what makes fetch/build run exactly
  # when a pin moved, and stay out of the way otherwise.
  grammars_recorded = lambda do
    return false unless File.exist?(grammar_state_file) && File.exist?(helix_languages)

    id = run_command(grammar_state_id_cmd, error: false).stdout.strip
    !id.empty? && File.read(grammar_state_file) == "#{id}\n#{File.read(helix_languages)}"
  end

  # fetch is all-or-nothing (it re-clones every grammar in the merged config), so
  # it runs when any declared grammar is missing or not at its pinned rev: first
  # install, a newly declared language, a bumped rev in the template, or a
  # checkout that moved (built-in pins such as ruby/crystal). It also fails
  # wholesale when *any* upstream grammar repo has moved or vanished, which is
  # common enough that it must not abort the run: our own grammars are verified
  # below instead.
  execute "helix fetch grammars" do
    command "#{hx_cmd} --grammar fetch || echo 'helix: some grammars failed to fetch, continuing'"
    user node[:user]
    not_if { grammars_current.call && grammars_recorded.call }
  end

  # build sweeps every grammar but is incremental, so it is cheap once current.
  # The state is only recorded when the build succeeded, so a failed grammar is
  # retried on the next run rather than being remembered as done.
  execute "helix build grammars" do
    command "mkdir -p #{File.dirname(grammar_state_file)} && " \
      "( #{hx_cmd} --grammar build && { #{grammar_state_id_cmd}; " \
      "cat #{helix_languages}; } > #{grammar_state_file} ) || " \
      "echo 'helix: some grammars failed to build, continuing'"
    user node[:user]
    not_if { parsers_present.call && grammars_recorded.call }
  end

  # ... but a declared grammar is not optional: without its parser the language
  # silently degrades to plain text. This only runs when the parser is missing, so
  # it is silent on healthy runs and loud when fetch/build could not deliver.
  declared_grammars.each do |grammar|
    name = grammar[0]
    lib = File.join(grammar_root, "#{name}.#{dylib_ext}")

    execute "helix verify #{name} grammar" do
      command "echo 'helix: #{name} parser is missing (#{lib}); " \
        "run `hx --grammar fetch` and `hx --grammar build` and check the output' >&2; exit 1"
      user node[:user]
      not_if { File.exist?(lib) }
    end
  end

  # Ruby and crystal come from helix's built-in languages.toml, so they are not in
  # declared_grammars - but they are the two languages this repo is for, and the
  # same silent-degradation rule applies when a fast-forward changes their pins
  # and the rebuild did not deliver.
  %w[ruby crystal].each do |name|
    lib = File.join(grammar_root, "#{name}.#{dylib_ext}")

    execute "helix verify #{name} parser" do
      command "echo 'helix: #{name} parser is missing (#{lib}); " \
        "run `hx --grammar fetch` and `hx --grammar build` and check the output' >&2; exit 1"
      user node[:user]
      not_if { File.exist?(lib) }
    end
  end
end

# --- queries ----------------------------------------------------------------
# The third piece from the header: a grammar plus its queries, or nothing
# highlights. `--grammar fetch/build` produces the parser (<name>.so) and
# nothing else, and helix ignores the .scm files a grammar repo may ship, so any
# language helix does not ship needs its queries installed here. Ours live in
# config/helix/queries/<lang> and are linked next to the parsers.
queries_src_root = File.join(doms_dotfiles, "config", "helix", "queries")
queries_dest_root = File.join(config_home, "helix", "runtime", "queries")

if File.directory?(queries_src_root)
  # not mydir: the runtime lives in the helix checkout, which may sit on a
  # filesystem that ignores chmod, and a directory resource would then report a
  # change on every run.
  execute "helix create runtime queries dir" do
    command "mkdir -p #{queries_dest_root}"
    user node[:user]
    not_if { File.directory?(queries_dest_root) }
  end

  (Dir.entries(queries_src_root).sort - [".", ".."]).each do |lang|
    query_src = File.join(queries_src_root, lang)
    next unless File.directory?(query_src)

    query_dest = File.join(queries_dest_root, lang)
    # `force` replaces our own link when the checkout moved; a real directory
    # means helix ships its own queries, so leave those alone.
    link query_dest do
      to query_src
      user node[:user]
      force true
      only_if { !File.exist?(query_dest) || File.symlink?(query_dest) }
    end
  end
end

# every grammar we declare must have queries somewhere, otherwise the parser
# loads but nothing highlights. This catches languages added to
# cookbooks/dotfiles/templates/helix/languages.toml.erb without .scm files.
declared_grammars.map { |grammar| grammar[0] }.uniq.each do |grammar|
  next if File.directory?(File.join(queries_dest_root, grammar))

  MItamae.logger.warn "helix: grammar '#{grammar}' has no queries in #{queries_dest_root}, " \
    "so it will parse but not highlight. Add config/helix/queries/#{grammar}/"
end

# share_dir = "#{home}/.local/share"

# mydir share_dir
# mydir "#{share_dir}/icons"
# mydir "#{share_dir}/applications"
# # copy the desktop icons
# execute "copy helix desktop icons" do
#   user user
#   command <<~EOS
#       cp #{dir}/contrib/Helix.desktop #{share_dir}/applications
#     cp #{dir}/contrib/helix.png  #{share_dir}/icons
#   EOS
# end

# change_links_cmd = <<~EOS
#   sed -i -e "s|Exec=hx %F|Exec=$(readlink -f ~/.cargo/bin/hx) %F|g" \
#     -e "s|Icon=helix|Icon=$(readlink -f #{share_dir}/icons/helix.png)|g" #{share_dir}/applications/Helix.desktop
# EOS

# execute "change links in helix .desktop file to absolute paths" do
#   user user
#   command change_links_cmd
# end

# # add HELIX_RUNTIME to .bashrc
# execute "add HELIX_RUNTIME to .bashrc" do
#   command "echo 'export HELIX_RUNTIME=#{dir}/runtime' >> #{home}/.bashrc"
#   not_if "grep 'export HELIX_RUNTIME' #{home}/.bashrc"
# end

# cargo = "#{home}/.cargo/bin/cargo"
#   # execute "#{sudo(node[:user])}ghq get helix-editor/helix"
#   execute 'install helix' do
# dir = File.join( ghq_root, "github.com/helix-editor/helix")
#     command <<-EOL
#       set -eu
#       #{sudo(node[:user])}cd #{dir}
#       #{cargo} install --path #{dir}/helix-term --locked
#     EOL
#     user user

#     not_if 'test -e /usr/local/bin/helix'
#   end

file "#{home}/.bashrc" do
  action :edit
  not_if "grep 'export EDITOR=hx' #{home}/.bashrc"
  content %(export EDITOR=hx)
end

zshrc_config = node[:zshrc_config]
file zshrc_config do
  action :edit
  not_if "grep 'export EDITOR=hx' #{zshrc_config}"
  content %(export EDITOR=hx)
end

include_cookbook "language_servers"
