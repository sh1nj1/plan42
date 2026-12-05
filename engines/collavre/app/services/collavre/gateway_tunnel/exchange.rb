# frozen_string_literal: true

module Collavre
  module GatewayTunnel
    # The caller's half of one tunnelled request: queue it, then read the
    # proxy's events back from the database as they arrive. Whatever ends the
    # wait early — a deadline, a cancelled agent run raising out of the chunk
    # callback — cancels the job, so the proxy's next upload or heartbeat is
    # answered 410 and the CLI run is killed.
    class Exchange
      POLL_INTERVAL = 0.1
      MAX_POLL_INTERVAL = 0.5

      Head = Struct.new(:status, :headers)

      # `deadline` bounds the whole exchange; `idle_timeout` bounds the gap
      # between response bytes, like a socket read timeout. Proxy heartbeats
      # keep the job alive but are not response bytes.
      def initialize(gateway:, method:, path:, headers:, body:, deadline: nil, idle_timeout: nil,
                     clock: -> { Time.current })
        @gateway = gateway
        @method = method.to_s.upcase
        @path = path
        @headers = headers.to_h.transform_keys(&:to_s)
        @body = body
        @deadline = deadline
        @idle_timeout = idle_timeout
        @clock = clock
      end

      # Yields the Head once, then each body chunk. Returns the Head.
      def perform(on_head:, on_chunk:)
        @job = enqueue
        @progress_at = @clock.call
        stream(on_head, on_chunk)
      ensure
        @job&.cancel!
      end

      private

      def enqueue
        @gateway.tunnel_jobs.create!(
          http_method: @method,
          path: @path,
          request_headers: @headers.to_json,
          request_body: Base64.strict_encode64(@body.to_s)
        )
      end

      def stream(on_head, on_chunk)
        @cursor = -1
        interval = POLL_INTERVAL
        loop do
          job = refresh!
          progressed = deliver(job, on_head, on_chunk)
          return finish(job) if job.finished?

          @progress_at = @clock.call if progressed
          interval = progressed ? POLL_INTERVAL : [ interval * 2, MAX_POLL_INTERVAL ].min
          pause(interval)
        end
      end

      # The head and the first chunk can commit between the row read and the
      # chunk read; a chunk must never reach the caller before its head.
      def deliver(job, on_head, on_chunk)
        new_head = @head.nil? && deliver_head(job, on_head)
        return new_head unless @head

        delivered = deliver_chunks(on_chunk)
        new_head || delivered
      end

      def refresh!
        @job.reload
        check_deadline!
        now = @clock.call
        @job.touch_caller!(now)
        @job.reload if @job.expiry_reason(now) && @job.fail_if_expired!(now)
        @job
      end

      def check_deadline!
        now = @clock.call
        expired = (@deadline && now >= @deadline) || (@idle_timeout && now >= @progress_at + @idle_timeout)
        raise Error.new("Reverse tunnel request timed out", code: "tunnel_timeout") if expired
      end

      def deliver_head(job, on_head)
        return false unless job.response_status

        @head = Head.new(job.response_status, job.response_headers.to_h)
        on_head.call(@head)
        true
      end

      def deliver_chunks(on_chunk)
        chunks = @job.chunks.where(seq: (@cursor + 1)..).order(:seq).pluck(:seq, :data)
        return false if chunks.empty?

        chunks.each { |(_seq, data)| on_chunk.call(data) }
        @cursor = chunks.last.first
        @job.chunks.where(seq: ..@cursor).delete_all
        true
      end

      def finish(job)
        return @head if job.completed? && @head

        raise Error.new(job.error_message.presence || "Reverse tunnel request ended without a response",
                        code: failure_code(job))
      end

      def failure_code(job)
        return "tunnel_cancelled" if job.cancelled?
        return "tunnel_gateway_interrupted" if GatewayTunnel.interruption?(job.error_message)

        "tunnel_gateway_error"
      end

      def pause(seconds)
        sleep(seconds)
      end
    end
  end
end
