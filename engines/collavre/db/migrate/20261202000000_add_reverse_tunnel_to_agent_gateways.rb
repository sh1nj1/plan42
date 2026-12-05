# frozen_string_literal: true

# Reverse-mode gateways have no URL: the proxy dials Collavre and long-polls for
# work. Queue and event state live in the database, not in Puma memory, so any
# web task behind the load balancer can serve any poll or event upload.
class AddReverseTunnelToAgentGateways < ActiveRecord::Migration[8.1]
  def change
    change_column_null :agent_gateways, :base_url, true

    change_table :agent_gateways, bulk: true do |t|
      t.integer :connection_mode, null: false, default: 0
      t.string :tunnel_registration_token_digest
      t.datetime :tunnel_registration_token_expires_at
      t.string :tunnel_credential_digest
      t.datetime :tunnel_registered_at
      t.datetime :tunnel_last_seen_at
      t.string :tunnel_client_name
      t.string :tunnel_client_version
    end
    add_index :agent_gateways, :tunnel_registration_token_digest, unique: true
    add_index :agent_gateways, :tunnel_credential_digest, unique: true

    create_table :agent_gateway_tunnel_jobs do |t|
      t.references :agent_gateway, null: false, foreign_key: { on_delete: :cascade }
      t.string :public_id, null: false
      t.integer :state, null: false, default: 0
      t.string :http_method, null: false
      t.string :path, null: false
      t.text :request_headers
      t.text :request_body
      t.integer :delivery_count, null: false, default: 0
      t.datetime :lease_expires_at
      t.datetime :last_event_at
      t.datetime :caller_seen_at, null: false
      t.integer :next_seq, null: false, default: 0
      t.integer :response_status
      t.json :response_headers
      t.string :error_message
      t.timestamps
    end
    add_index :agent_gateway_tunnel_jobs, :public_id, unique: true
    add_index :agent_gateway_tunnel_jobs, [ :agent_gateway_id, :state, :id ]
    add_index :agent_gateway_tunnel_jobs, [ :state, :updated_at ]

    create_table :agent_gateway_tunnel_chunks do |t|
      t.references :tunnel_job, null: false,
                                foreign_key: { to_table: :agent_gateway_tunnel_jobs, on_delete: :cascade },
                                index: false
      t.integer :seq, null: false
      t.binary :data, null: false
      t.datetime :created_at, null: false
    end
    add_index :agent_gateway_tunnel_chunks, [ :tunnel_job_id, :seq ], unique: true
  end
end
