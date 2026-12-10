# frozen_string_literal: true

require "test_helper"

class CliProxyRuntimeManifestTest < ActiveSupport::TestCase
  Manifest = Collavre::CliProxy::RuntimeManifest

  FULL = {
    "schema" => 1,
    "collectedAt" => "2026-12-09T03:00:00.000Z",
    "os" => { "family" => "macos", "version" => "15", "arch" => "arm64" },
    "cpuCount" => 10,
    "memoryGb" => "32-64",
    "engines" => { "claude" => "2.1.3", "codex" => "0.61.0", "gemini" => nil },
    "tools" => { "xcode" => "16.2", "git" => "2.47.1" },
    "labels" => [ "ios-build", "gpu" ],
    "slots" => { "active" => 1, "max" => 4 }
  }.freeze

  test "keeps every field of a contract-conforming report" do
    assert_equal FULL, Manifest.normalize(FULL.deep_dup)
  end

  test "keeps bounded GPU facts and strips hardware identifiers and invalid VRAM" do
    gpu = { "model" => "NVIDIA RTX 4090", "vramMiB" => 24_576, "uuid" => "private" }
    raw = [ nil, { "model" => "Apple M1 Max", "vramMiB" => -1 }, { "model" => "unsafe;field=1" } ] + [ gpu ] * 16

    assert_equal(
      [ { "model" => "Apple M1 Max" } ] + [ gpu.except("uuid") ] * 13,
      Manifest.normalize("gpus" => raw)["gpus"]
    )
    assert_empty Manifest.normalize("gpus" => { "model" => "Apple M1 Max" })
  end

  test "anything that is not an object, or carries no facts, is empty" do
    [ nil, "runtime", [ FULL ], 1, {}, { "schema" => 1, "collectedAt" => FULL["collectedAt"] } ].each do |raw|
      assert_equal({}, Manifest.normalize(raw), raw.inspect)
    end
  end

  test "drops unknown keys at every level" do
    raw = FULL.deep_dup.merge("hostname" => "build-01.local", "user" => "alice")
    raw["os"]["kernel"] = "Darwin 24.1"
    raw["slots"]["queued"] = 3

    normalized = Manifest.normalize(raw)

    assert_equal FULL.keys.sort, normalized.keys.sort
    assert_equal %w[arch family version], normalized["os"].keys.sort
    assert_equal %w[active max], normalized["slots"].keys.sort
  end

  test "drops values outside the contract formats" do
    raw = {
      "schema" => "1", "collectedAt" => "yesterday",
      "os" => { "family" => "beos", "version" => "15.1", "arch" => "x86_64" },
      "cpuCount" => 0, "memoryGb" => "32",
      "engines" => { "Claude" => "2.1.3", "codex" => "0.61.0 beta", "ok" => "1.0", "bad" => 3 },
      "tools" => { "vim" => "9.1", "git" => nil, "node" => "/usr/bin/node", "ruby" => "3.4.1" },
      "labels" => [ " GPU ", "has space", "x" * 33, 7, "gpu" ],
      "slots" => { "active" => -1, "max" => 0 }
    }

    assert_equal(
      { "engines" => { "ok" => "1.0" }, "tools" => { "ruby" => "3.4.1" }, "labels" => [ "gpu" ] },
      Manifest.normalize(raw)
    )
  end

  test "out-of-range numbers and non-hash sections are dropped" do
    raw = { "cpuCount" => 1025, "os" => "macos", "engines" => [ "claude" ], "tools" => "git", "labels" => "gpu",
            "slots" => [ 1 ], "memoryGb" => "128+", "schema" => 0 }

    assert_equal({ "memoryGb" => "128+" }, Manifest.normalize(raw))
    assert_equal 1024, Manifest.normalize("cpuCount" => 1024)["cpuCount"]
    assert_equal({ "max" => 4 }, Manifest.normalize("slots" => { "active" => 1.5, "max" => 4 })["slots"])
  end

  test "caps engines, tools and labels at the contract maximum" do
    raw = {
      "engines" => 20.times.to_h { |index| [ "engine-#{index}", "1.#{index}" ] },
      "labels" => 20.times.map { |index| "label-#{index}" }
    }

    normalized = Manifest.normalize(raw)

    assert_equal Manifest::MAX_ENTRIES, normalized["engines"].size
    assert_equal Manifest::MAX_ENTRIES, normalized["labels"].size
    assert_equal "label-0", normalized["labels"].first
  end

  test "normalizes the collection time to UTC" do
    normalized = Manifest.normalize("cpuCount" => 2, "collectedAt" => "2026-12-09T12:00:00+09:00")

    assert_equal "2026-12-09T03:00:00.000Z", normalized["collectedAt"]
  end

  test "name and version predicates follow the header contract" do
    assert Manifest.engine_name?("claude")
    assert_not Manifest.engine_name?("Claude")
    assert_not Manifest.engine_name?(nil)
    assert Manifest.version?("2.1.3+build_7")
    assert_not Manifest.version?("2.1.3 (Claude Code)")
    assert_not Manifest.version?(213)
  end
end
