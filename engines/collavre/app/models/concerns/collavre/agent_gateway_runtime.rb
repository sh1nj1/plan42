# frozen_string_literal: true

module Collavre
  # Read side of the runtime manifest the health probe stores. Every reader goes
  # through CliProxy::RuntimeManifest again, so a value that reached the column
  # any other way still cannot reach a page or a prompt unvalidated.
  module AgentGatewayRuntime
    extend ActiveSupport::Concern

    # Product names, the same in every locale.
    OS_NAMES = { "macos" => "macOS", "linux" => "Linux", "windows" => "Windows" }.freeze

    def runtime
      CliProxy::RuntimeManifest.normalize(runtime_manifest)
    end

    def runtime_reported?
      runtime_reported_at.present? && runtime.present?
    end

    # e.g. "macOS 15 · arm64"; nil when the proxy reported no usable OS.
    def runtime_summary
      os = runtime.fetch("os", {})
      name = [ OS_NAMES[os["family"]], os["version"] ].compact.join(" ") if OS_NAMES.key?(os["family"])
      arch = os["arch"] unless os["arch"] == "other"
      [ name, arch ].compact.join(" · ").presence
    end

    # e.g. "macOS · arm64": the short form an execution badge carries.
    def runtime_platform
      os = runtime.fetch("os", {})
      arch = os["arch"] unless os["arch"] == "other"
      [ OS_NAMES[os["family"]], arch ].compact.join(" · ").presence
    end

    def runtime_engines
      runtime.fetch("engines", {})
    end

    def runtime_gpus
      runtime.fetch("gpus", [])
    end

    def runtime_tools
      runtime.fetch("tools", {})
    end

    def runtime_labels
      runtime.fetch("labels", [])
    end

    # { "active" => Integer, "max" => Integer }, either key absent when unknown.
    def runtime_slots
      runtime.fetch("slots", {})
    end

    private

    def reset_runtime_report_columns
      { runtime_manifest: {}, runtime_reported_at: nil }
    end
  end
end
