#!/bin/sh
set -eu
umask 077

if [ "${1:-}" = setup ]; then
  shift
  ruby -rsecurerandom -e '
    { "secret-key-base" => 64, "initial-admin-password" => 24 }.each do |name, bytes|
      path = "/rails/storage/#{name}"
      next if File.file?(path)

      temporary = "#{path}.tmp"
      File.write(temporary, SecureRandom.hex(bytes), perm: 0o600)
      File.rename(temporary, path)
    end
  '
  export SECRET_KEY_BASE="$(cat /rails/storage/secret-key-base)"
  export DEFAULT_USER_PASSWORD="$(cat /rails/storage/initial-admin-password)"
  ./bin/rails db:prepare
  ./bin/rails runner tools/docker/setup-gateway.rb "$@"
else
  export SECRET_KEY_BASE="$(cat /rails/storage/secret-key-base)"
  exec /rails/bin/docker-entrypoint "$@"
fi
