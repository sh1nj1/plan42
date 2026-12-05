#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/../.."
data="$(mktemp -d)"
trap 'rm -rf "$data"' EXIT
backup_script=tools/desktop-app/scripts/backup-databases.rb

bundle exec ruby -rsqlite3 -e '
  %w[primary cache queue cable].each do |name|
    SQLite3::Database.new(File.join(ARGV.fetch(0), "desktop-#{name}.sqlite3")) do |db|
      db.execute("PRAGMA journal_mode = WAL")
      db.execute("CREATE TABLE sample (value INTEGER)")
      db.execute("INSERT INTO sample VALUES (1)")
      db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
      db.execute("INSERT INTO sample VALUES (2)")
      abort "WAL fixture missing" unless File.size?("#{db.filename}-wal")
      if name == "cable"
        abort "backup failed" unless system("ruby", ARGV.fetch(1), ARGV.fetch(0), "0.2.0")
      end
      db.execute("INSERT INTO sample VALUES (3)")
    end
  end
' "$data" "$backup_script"

bundle exec ruby "$backup_script" "$data" 0.2.0
bundle exec ruby -rsqlite3 -e '
  %w[primary cache queue cable].each do |name|
    path = File.join(ARGV.fetch(0), "backups", "before-0.2.0", "desktop-#{name}.sqlite3")
    SQLite3::Database.new(path, readonly: true) do |db|
      expected = name == "cable" ? [[1], [2]] : [[1], [2], [3]]
      abort "incorrect snapshot for #{name}" unless db.execute("SELECT value FROM sample ORDER BY value") == expected
    end
  end
' "$data"

printf 'corrupt' > "$data/desktop-queue.sqlite3"
if bundle exec ruby "$backup_script" "$data" 0.3.0 2>/dev/null; then
  echo "backup accepted a corrupt database" >&2
  exit 1
fi
test ! -e "$data/backups/before-0.3.0"
