# frozen_string_literal: true

# Tunnel event uploads carry completion output (base64 is reversible) and
# relayed headers; keep them out of request logs.
Rails.application.config.filter_parameters += [ :data_base64, /\Aevents\.(headers|message)\z/ ]
