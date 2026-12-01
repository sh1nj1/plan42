# frozen_string_literal: true

module Collavre
  # One uploaded response chunk, held only until the waiting caller reads it.
  class GatewayTunnelChunk < ApplicationRecord
    self.table_name = "agent_gateway_tunnel_chunks"

    belongs_to :tunnel_job, class_name: "Collavre::GatewayTunnelJob", inverse_of: :chunks
  end
end
