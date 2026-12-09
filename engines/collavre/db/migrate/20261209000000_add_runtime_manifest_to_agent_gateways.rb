# frozen_string_literal: true

class AddRuntimeManifestToAgentGateways < ActiveRecord::Migration[8.1]
  def change
    # The proxy's last validated runtime report (see CliProxy::RuntimeManifest).
    add_column :agent_gateways, :runtime_manifest, :json, default: {}, null: false
    add_column :agent_gateways, :runtime_reported_at, :datetime
  end
end
