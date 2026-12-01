# frozen_string_literal: true

module Collavre
  module GatewayTunnel
    # Applies one uploaded batch to a job under its row lock. Retried and
    # shutdown batches may repeat seqs, so anything below `next_seq` is
    # already stored and skipped. An empty batch is a heartbeat.
    class EventBatch
      MAX_EVENTS = 1_000
      MAX_CHUNK_BYTES = 1.megabyte
      TYPES = %w[head chunk end error].freeze

      Result = Struct.new(:status, :message)

      def initialize(job, events, now: Time.current)
        @job = job
        @events = events
        @now = now
      end

      def apply
        return Result.new(:unprocessable_entity, "events must be an array of objects with integer seqs") unless valid_shape?

        result = nil
        @job.with_lock do
          next result = Result.new(:gone, "Job is no longer wanted") unless accepting?

          result = record_events
          # A rejected batch must leave no chunks behind, or its corrected
          # retry collides with them on (tunnel_job_id, seq).
          raise ActiveRecord::Rollback unless result.status == :ok
        end
        result
      end

      private

      # `0.0 == 0` in Ruby, so only real integers may name a seq.
      def valid_shape?
        @events.is_a?(Array) && @events.size <= MAX_EVENTS &&
          @events.all? { |event| event.is_a?(Hash) && event["seq"].is_a?(Integer) }
      end

      # A job past its liveness window was (or is about to be) failed by the
      # caller; late events must not revive it.
      def accepting?
        return false if @job.finished? || @job.queued?

        reason = @job.expiry_reason(@now)
        return true unless reason

        @job.fail!(reason)
        false
      end

      def record_events
        attributes = { last_event_at: @now, lease_expires_at: @now + LEASE }
        @events.sort_by { |event| event["seq"] }.each do |event|
          seq = event["seq"]
          next if seq < @job.next_seq
          return Result.new(:conflict, "Expected seq #{@job.next_seq}") unless seq == @job.next_seq

          error = apply_event(event, attributes)
          return Result.new(:unprocessable_entity, error) if error

          @job.next_seq += 1
          break if @job.finished?
        end
        @job.update!(attributes)
        Result.new(:ok, nil)
      end

      def apply_event(event, attributes)
        type = event["type"]
        return "unknown event type" unless TYPES.include?(type)

        @job.state = :running if @job.leased?
        case type
        when "head" then apply_head(event, attributes)
        when "chunk" then apply_chunk(event)
        when "end" then apply_end(attributes)
        else apply_error(event, attributes)
        end
      end

      def apply_head(event, attributes)
        status = event["status"]
        return "head requires an HTTP status" unless status.is_a?(Integer) && status.between?(100, 599)

        headers = event["headers"].is_a?(Hash) ? event["headers"].transform_values(&:to_s) : {}
        attributes.merge!(response_status: status, response_headers: headers)
        nil
      end

      def apply_chunk(event)
        data = Base64.strict_decode64(event["data_base64"].to_s)
        return "chunk exceeds #{MAX_CHUNK_BYTES} bytes" if data.bytesize > MAX_CHUNK_BYTES

        @job.chunks.create!(seq: event["seq"], data: data, created_at: @now)
        nil
      rescue ArgumentError
        "chunk data_base64 is not valid base64"
      end

      def apply_end(attributes)
        return "end before head" unless attributes[:response_status] || @job.response_status

        @job.state = :completed
        nil
      end

      def apply_error(event, attributes)
        @job.state = :failed
        attributes[:error_message] = "Gateway error: #{event['message']}".truncate(255)
        nil
      end
    end
  end
end
