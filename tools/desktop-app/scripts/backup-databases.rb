# frozen_string_literal: true

require "bundler/setup"
require "fileutils"
require "sqlite3"
require "tmpdir"

data_dir, version = ARGV
abort "Invalid desktop version" unless /\A\d+\.\d+\.\d+(?:-[\w.-]+)?(?:\+[\w.-]+)?\z/.match?(version)

backups = File.join(data_dir, "backups")
FileUtils.mkdir_p(backups, mode: 0o700)
destination = File.join(backups, "before-#{version}")

File.open(File.join(backups, ".lock"), File::RDWR | File::CREAT, 0o600) do |lock|
  lock.flock(File::LOCK_EX)
  next if File.directory?(destination)

  temporary = Dir.mktmpdir(".backup-", backups)
  begin
    %w[primary cache queue cable].each do |name|
      filename = "desktop-#{name}.sqlite3"
      source = File.join(data_dir, filename)
      next unless File.file?(source)

      SQLite3::Database.new(source, readonly: true) do |database|
        database.busy_timeout = 5_000
        database.execute("VACUUM INTO ?", [ File.join(temporary, filename) ])
      end
    end
    # Publish the complete snapshot before migration. Keep it across failed
    # migration attempts so a retry cannot replace it with migrated data.
    File.rename(temporary, destination)
  ensure
    FileUtils.remove_entry(temporary) if File.directory?(temporary)
  end
end
