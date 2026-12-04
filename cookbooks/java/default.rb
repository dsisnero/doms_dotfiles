case node[:platform]
when "debian", "ubuntu", "mint", "pop"
when "darwin"
  package "java"

  src = "/opt/homebrew/opt/openjdk/libexec/openjdk.jdk"
  dst = "/Library/Java/JavaVirtualMachines/openjdk.jdk"

  link dst do
    to src
    user "root"
    force true
    # a real JVM bundle is not ours to replace; a link (even a stale one) is
    only_if { !File.exist?(dst) || File.symlink?(dst) }
  end
end
