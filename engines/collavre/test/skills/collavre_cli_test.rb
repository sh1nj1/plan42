# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"
require "socket"

class CollavreCliTest < ActiveSupport::TestCase
  NODE = File.realpath(ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, "node") }.find { |f| File.executable?(f) })

  test "auth creates and repairs credential paths with owner-only modes" do
    [ false, true ].each do |preexisting|
      Dir.mktmpdir do |home|
        config_dir = File.join(home, ".config", "collavre")
        config_file = File.join(config_dir, "config.json")
        exposed_file = nil
        original_inode = nil
        if preexisting
          FileUtils.mkdir_p(config_dir)
          File.write(config_file, "{}")
          File.chmod(0o755, config_dir)
          File.chmod(0o644, config_file)
          original_inode = File.stat(config_file).ino
          exposed_file = File.open(config_file)
        end

        stdout, stderr, status = run_auth(home)

        assert_predicate status, :success?, stderr
        assert_includes stdout, "Saved config"
        assert_equal 0o700, File.stat(config_dir).mode & 0o777
        assert_equal 0o600, File.stat(config_file).mode & 0o777
        assert_equal({ "url" => "https://collavre.example", "token" => "callback-token" },
          JSON.parse(File.read(config_file)))
        assert_empty Dir.glob(File.join(config_dir, ".config.json.*.tmp"))
        if exposed_file
          assert_not_equal original_inode, File.stat(config_file).ino
          exposed_file.rewind
          assert_equal "{}", exposed_file.read
        end
      ensure
        exposed_file&.close
      end
    end
  end

  test "attach sends COLLAVRE_TASK_ID as the X-Collavre-Task header" do
    [ [ "77", "77" ], [ nil, nil ] ].each do |task_id, expected|
      headers = capture_attach_headers(task_id)

      if expected
        assert_equal expected, headers["x-collavre-task"]
      else
        assert_not headers.key?("x-collavre-task")
      end
      assert_equal "Bearer callback-token", headers["authorization"]
    end
  end

  test "git-credential get borrows the GitHub token for the repository git names" do
    request, (stdout, stderr, status) = with_fake_server(200, { token: "gho_abc", login: "octo", expires_at: "2026-12-05T10:30:00Z" }) do |home, port|
      run_cli(home, port, [ "git-credential", "get" ], stdin: "protocol=https\nhost=github.com\npath=acme/app.git\n", task_id: "42")
    end

    assert_predicate status, :success?, stderr
    assert_equal "username=octo\npassword=gho_abc\npassword_expiry_utc=#{Time.utc(2026, 12, 5, 10, 30).to_i}\n", stdout
    assert_equal "POST /github/api/token", request[:line]
    assert_equal({ "repo" => "acme/app.git" }, JSON.parse(request[:body]))
    assert_equal "42", request[:headers]["x-collavre-task"]
    assert_equal "Bearer callback-token", request[:headers]["authorization"]
  end

  test "git-credential get without an expiry or login still answers git" do
    _request, (stdout, _stderr, status) = with_fake_server(200, { token: "gho_abc", expires_at: nil }) do |home, port|
      run_cli(home, port, [ "git-credential", "get" ], stdin: "protocol=https\nhost=github.com\n")
    end

    assert_predicate status, :success?
    assert_equal "username=x-access-token\npassword=gho_abc\n", stdout
  end

  test "git-credential get stops git from prompting when Collavre refuses" do
    _request, (stdout, stderr, status) = with_fake_server(403, { error: "agent_access_disabled", message: "Not allowed" }) do |home, port|
      run_cli(home, port, [ "git-credential", "get" ], stdin: "protocol=https\nhost=github.com\npath=acme/app.git\n")
    end

    assert_predicate status, :success?
    assert_equal "quit=1\n", stdout
    assert_includes stderr, "collavre: Not allowed"
  end

  test "git-credential reports the HTTP status when the refusal has no message" do
    _request, (stdout, stderr, _status) = with_fake_server(500, nil) do |home, port|
      run_cli(home, port, [ "git-credential", "get" ], stdin: "protocol=https\nhost=github.com\n")
    end

    assert_equal "quit=1\n", stdout
    assert_includes stderr, "HTTP 500"
  end

  test "git-credential ignores other hosts, plain http, store and erase" do
    Dir.mktmpdir do |home|
      [ [ "get", "protocol=https\nhost=gitlab.com\n" ], [ "get", "protocol=http\nhost=github.com\n" ],
        [ "store", "protocol=https\nhost=github.com\npassword=x\n" ], [ "erase", "" ] ].each do |action, input|
        stdout, stderr, status = run_cli(home, 1, [ "git-credential", action ], stdin: input)

        assert_predicate status, :success?, stderr
        assert_empty stdout
      end
    end
  end

  test "git-credential needs a configured CLI" do
    Dir.mktmpdir do |home|
      script = Rails.root.join("engines/collavre/skills/collavre/scripts/collavre").to_s
      stdout, stderr, = Open3.capture3({ "HOME" => home }, "node", script, "git-credential", "get",
                                        stdin_data: "protocol=https\nhost=github.com\n")

      assert_equal "quit=1\n", stdout
      assert_includes stderr, "Not configured"
    end
  end

  test "gh runs with the borrowed token in GH_TOKEN for the --repo repository" do
    [ [ [ "pr", "list", "--repo", "acme/app" ], "acme/app" ], [ [ "pr", "list", "--repo=acme/b" ], "acme/b" ],
      [ [ "pr", "view", "-R", "acme/c" ], "acme/c" ] ].each do |args, repo|
      request, (stdout, stderr, status) = with_fake_server(200, { token: "gho_gh", login: "octo" }) do |home, port|
        run_cli(home, port, [ "gh", *args ], path: fake_gh(home))
      end

      assert_predicate status, :success?, stderr
      assert_equal "token=gho_gh args=#{args.join(" ")}\n", stdout
      assert_equal({ "repo" => repo }, JSON.parse(request[:body]))
    end
  end

  test "gh takes the repository from the origin remote and passes gh's exit code" do
    request, (_stdout, _stderr, status) = with_fake_server(200, { token: "gho_gh" }) do |home, port|
      repo_dir = File.join(home, "work")
      system("git", "init", "-q", repo_dir, exception: true)
      system("git", "-C", repo_dir, "remote", "add", "origin", "git@github.com:acme/from-origin.git", exception: true)
      run_cli(home, port, [ "gh", "fail" ], path: fake_gh(home), chdir: repo_dir)
    end

    assert_equal 3, status.exitstatus
    assert_equal({ "repo" => "acme/from-origin" }, JSON.parse(request[:body]))
  end

  test "gh without a GitHub origin sends no repository and fails when gh is missing" do
    request, (_stdout, stderr, status) = with_fake_server(200, { token: "gho_gh" }) do |home, port|
      run_cli(home, port, [ "gh", "pr", "list" ], path: :none, chdir: home)
    end

    assert_equal 1, status.exitstatus
    assert_includes stderr, "failed to run gh"
    assert_equal({ "repo" => nil }, JSON.parse(request[:body]))
  end

  test "gh fails before running gh when Collavre refuses" do
    _request, (stdout, stderr, status) = with_fake_server(403, { message: "Not linked" }) do |home, port|
      run_cli(home, port, [ "gh", "pr", "list", "-R", "acme/app" ], path: fake_gh(home))
    end

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, "Not linked"
  end

  test "git-setup makes Collavre the only github.com credential helper" do
    Dir.mktmpdir do |home|
      env = { "HOME" => home, "XDG_CONFIG_HOME" => File.join(home, ".xdg"), "GIT_CONFIG_NOSYSTEM" => "1" }
      system(env, "git", "config", "--global", "credential.https://github.com.helper", "osxkeychain", exception: true)
      script = Rails.root.join("engines/collavre/skills/collavre/scripts/collavre").to_s

      2.times do
        stdout, stderr, status = Open3.capture3(env, "node", script, "git-setup")
        assert_predicate status, :success?, stderr
        assert_includes stdout, "Configured git (global)"
      end

      helpers, = Open3.capture2(env, "git", "config", "--global", "--get-all", "credential.https://github.com.helper")
      assert_equal "", helpers.lines.first.chomp
      assert_match(/\A!'[^']*node[^']*' '#{Regexp.escape(File.realpath(script))}' git-credential\z/, helpers.lines.last.chomp)
      assert_equal 2, helpers.lines.size
      use_path, = Open3.capture2(env, "git", "config", "--global", "credential.https://github.com.useHttpPath")
      assert_equal "true", use_path.strip
    end
  end

  test "git-setup --local fails outside a repository" do
    Dir.mktmpdir do |home|
      script = Rails.root.join("engines/collavre/skills/collavre/scripts/collavre").to_s
      _stdout, stderr, status = Open3.capture3({ "HOME" => home, "GIT_CONFIG_NOSYSTEM" => "1" }, "node", script, "git-setup", "--local", chdir: home)

      assert_equal 1, status.exitstatus
      assert_match(/git (repository|directory)/i, stderr)
    end
  end

  private

  # Serves one request with the given JSON (nil = non-JSON body) and returns
  # [captured request, block result].
  def with_fake_server(code, json)
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    request = { headers: {} }
    reader = Thread.new do
      client = server.accept
      request[:line] = client.gets.to_s.split[0, 2].join(" ")
      while (line = client.gets) && line != "\r\n"
        name, value = line.split(":", 2)
        request[:headers][name.downcase] = value.strip if value
      end
      request[:body] = client.read(request[:headers]["content-length"].to_i)
      payload = json.nil? ? "oops" : json.to_json
      client.write("HTTP/1.1 #{code} X\r\nContent-Type: application/json\r\nContent-Length: #{payload.bytesize}\r\nConnection: close\r\n\r\n#{payload}")
      client.close
    rescue IOError
      nil
    end
    result = Dir.mktmpdir { |home| yield home, port }
    reader.join(5)
    [ request, result ]
  ensure
    server&.close
  end

  def run_cli(home, port, args, stdin: "", task_id: nil, path: nil, chdir: nil)
    config_dir = File.join(home, ".config", "collavre")
    FileUtils.mkdir_p(config_dir)
    File.write(File.join(config_dir, "config.json"), { url: "http://127.0.0.1:#{port}/mcp", token: "callback-token" }.to_json)
    env = { "HOME" => home, "COLLAVRE_TASK_ID" => task_id, "GIT_CONFIG_NOSYSTEM" => "1" }
    env["PATH"] = path == :none ? "/nonexistent" : "#{path}:#{ENV.fetch("PATH")}" if path
    script = Rails.root.join("engines/collavre/skills/collavre/scripts/collavre").to_s
    options = { stdin_data: stdin }
    options[:chdir] = chdir if chdir
    Open3.capture3(env, NODE, script, *args, **options)
  end

  # A gh stand-in that echoes what it got and exits 3 for "fail".
  def fake_gh(home)
    bin = File.join(home, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "gh"), "#!/bin/sh\necho \"token=$GH_TOKEN args=$*\"\n[ \"$1\" = fail ] && exit 3\nexit 0\n")
    File.chmod(0o755, File.join(bin, "gh"))
    bin
  end

  def capture_attach_headers(task_id)
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    headers = {}
    reader = Thread.new do
      client = server.accept
      while (line = client.gets) && line != "\r\n"
        name, value = line.split(":", 2)
        headers[name.downcase] = value.strip if value
      end
      client.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
      client.close
    end

    Dir.mktmpdir do |home|
      config_dir = File.join(home, ".config", "collavre")
      FileUtils.mkdir_p(config_dir)
      File.write(File.join(config_dir, "config.json"), { url: "http://127.0.0.1:#{port}/mcp", token: "callback-token" }.to_json)
      file = File.join(home, "note.txt")
      File.write(file, "hello")
      env = { "HOME" => home, "COLLAVRE_TASK_ID" => task_id }
      script = Rails.root.join("engines/collavre/skills/collavre/scripts/collavre")
      _stdout, stderr, status = Open3.capture3(env, "node", script.to_s, "attach", "--creative", "5", "--file", file)
      assert_predicate status, :success?, stderr
    end
    reader.join(5)
    headers
  ensure
    server&.close
  end

  def run_auth(home)
    script = Rails.root.join("engines/collavre/skills/collavre/scripts/collavre")
    Open3.capture3(
      { "HOME" => home },
      "sh", "-c", 'umask 022; exec "$@"', "sh",
      "node", script.to_s, "auth",
      "--url", "https://collavre.example",
      "--token", "callback-token"
    )
  end
end
