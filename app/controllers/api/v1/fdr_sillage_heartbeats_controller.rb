require "openssl"

module Api
  module V1
    class FdrSillageHeartbeatsController < ApplicationController
      HEARTBEAT_FRESHNESS = SignalPresence::FRESHNESS
      SIGNATURE_CLOCK_SKEW = 60.seconds
      MAX_BODY_BYTES = 4096
      SIGNATURE_DOMAIN = "exopter/fdr/sillage-heartbeat/v1\0".b
      COMMAND_SIGNATURE_DOMAIN = "exopter/fdr/sillage-command/v1\0".b
      STATUS_KEYS = %w[
        version device_id firmware model sent_at uptime_ms state_flags
        sensor_validity alert_flags storage_free_mib storage_total_mib
        last_sync_result active_file_index last_synced_file_index diagnostics
        wifi_upload recording_control import_queue identity
      ].freeze

      allow_unauthenticated_access only: :create
      skip_forgery_protection only: :create

      def index
        presences = SignalPresence
          .fresh(HEARTBEAT_FRESHNESS.ago)
          .includes(embedded_controller: { part: { active_part_installation: { assembly: [ :fdr_functional_configuration, { installations: :aircraft } ] } } })
          .recent
        response.headers["Cache-Control"] = "no-store, max-age=0"
        render json: { heartbeats: presences.map { |presence| heartbeat_payload(presence) } }
      end

      def create
        raw_body = request.raw_post
        return head :content_too_large if raw_body.bytesize > MAX_BODY_BYTES

        payload = JSON.parse(raw_body)
        recorder = EmbeddedController.find_by(device_id: normalize_device_id(payload.fetch("device_id")))
        return head :unauthorized unless recorder
        return head :unauthorized unless valid_signature?(recorder, raw_body)
        return head :unprocessable_entity unless valid_timestamp?(payload["sent_at"])
        return head :unprocessable_entity unless payload["version"] == 1
        if payload.key?("ota")
          publication = FirmwareCheckIn.call(recorder, payload)
          if publication
            ticket = Rails.application.message_verifier(:firmware_download).generate(
              [ publication.model, publication.manifest.fetch("sha256") ], purpose: :image, expires_in: 15.minutes)
            response.headers["X-FDR-OTA-Begin"] = publication.begin_frame.unpack1("H*")
            response.headers["X-FDR-OTA-Image"] = api_app_v1_firmware_image_path(token: ticket)
          end
          response.headers["Cache-Control"] = "no-store"
          return head :accepted
        end
        response.headers["X-FDR-Live"] = FdrLiveTelemetry.wanted?(recorder) ? "1" : "0"
        if payload.key?("live_telemetry")
          return head :unprocessable_entity unless FdrLiveTelemetry.publish(recorder, payload["live_telemetry"])

          start = FdrLiveTelemetry.pending_start(recorder)
          response.headers["X-FDR-Flight"] = start if start
          return head :accepted
        end
        return head :unprocessable_entity unless valid_recording_control?(payload["recording_control"])

        return head :unprocessable_entity unless valid_import_queue?(payload["import_queue"])

        seen_at = Time.current
        status = payload.slice(*STATUS_KEYS)
        recorder.update!(
          last_identified_at: seen_at,
          last_seen_firmware: payload["firmware"].to_s.first(128),
          device_model: payload["model"].to_s.first(128)
        )
        presence = recorder.signal_presence || recorder.build_signal_presence
        status["device_id"] = recorder.device_id
        presence.update!(last_seen_at: seen_at, status:)
        reconcile_recording_command(recorder, payload["recording_control"], seen_at)
        attach_recording_command(recorder) if payload["recording_control"].is_a?(Hash)
        reconcile_import_commands(recorder, payload["import_queue"], seen_at)
        if payload["identity"].is_a?(Hash) && payload["identity"]["version"] == 1
          identity = FdrIdentity::NameProvisioning.payload(recorder)
          if identity
            response.headers["X-FDR-Identity"] = identity[:command]
            response.headers["X-FDR-Identity-Signature"] = identity[:signature]
          end
        end
        head :accepted
      rescue JSON::ParserError, KeyError, EmbeddedController::AuthenticationKeyError
        head :unauthorized
      rescue ArgumentError, ActiveRecord::RecordInvalid
        head :unprocessable_entity
      end

      private

      def valid_import_queue?(queue)
        return true if queue.nil?
        return false unless queue.is_a?(Hash) && queue["version"] == 1 && [ true, false ].include?(queue["paused"])
        return false unless %w[boot_id revision command_sequence command_result before_index next_before_index].all? { |key| queue[key].is_a?(Integer) && queue[key] >= 0 }
        files = queue["files"]
        files.is_a?(Array) && files.size <= 8 && files.all? do |file|
          file.is_a?(Hash) && %w[file_index boot_id size_bytes flags].all? { |key| file[key].is_a?(Integer) && file[key] >= 0 } && file["file_index"].between?(1, 999_999) &&
            (file["flight_id"].nil? || (file["flight_id"].is_a?(Integer) && file["flight_id"].between?(0, 0xffff_ffff))) &&
            (file["started_at_unix_ms"].nil? || (file["started_at_unix_ms"].is_a?(Integer) && file["started_at_unix_ms"].between?(1_577_836_800_000, 7_258_118_399_999))) &&
            (file["duration_ms"].nil? || (file["duration_ms"].is_a?(Integer) && file["duration_ms"].between?(0, 18_446_744_073_709_551)))
        end
      end

      def reconcile_import_commands(recorder, queue, seen_at)
        return unless queue.is_a?(Hash)
        commands = recorder.fdr_import_commands
        commands.pending.where("expires_at < ? OR recorder_boot_id != ?", seen_at, queue["boot_id"]).update_all(status: "expired", updated_at: seen_at)
        command = commands.pending.find_by(id: queue["command_sequence"])
        command&.update!(status: queue["command_result"].zero? ? "acknowledged" : "failed", result: queue["command_result"], acknowledged_at: seen_at)
        pending = commands.pending.order(:id).first
        return unless pending
        response.headers["X-FDR-Import-Command"] = pending.wire_payload.unpack1("H*")
        response.headers["X-FDR-Import-Signature"] = pending.signature
      end

      def heartbeat_payload(presence)
        recorder = presence.embedded_controller
        installation = recorder.active_installation
        aircraft = installation&.aircraft

        {
          seen_at: presence.last_seen_at.iso8601(3),
          recorder: recorder.recorder_identity,
          aircraft: aircraft && {
            registration: aircraft.registration
          },
          status: presence.status,
          recording_command: recording_command_payload(
            recorder.fdr_recording_commands.recent.first
          )
        }
      end

      def valid_recording_control?(control)
        return true if control.nil?
        return false unless control.is_a?(Hash)

        sequence = Integer(control["last_command_sequence"], exception: false)
        result = Integer(control["last_command_result"], exception: false)
        [ true, false ].include?(control["requested_enabled"])
          && [ true, false ].include?(control["effective_enabled"])
          && sequence && sequence >= 0
          && result && result.between?(0, 3)
      end

      def reconcile_recording_command(recorder, control, seen_at)
        return unless control.is_a?(Hash)

        sequence = Integer(control["last_command_sequence"], exception: false)
        result = Integer(control["last_command_result"], exception: false)
        return unless sequence&.positive? && result

        command = recorder.fdr_recording_commands.find_by(id: sequence)
        command&.acknowledge!(result:, at: seen_at) if command&.status == "pending"
      end

      def attach_recording_command(recorder)
        command = recorder.fdr_recording_commands.pending.recent.first
        return unless command

        canonical = [ command.id, command.requested_enabled ? 1 : 0 ].pack("Q<C")
        signature = OpenSSL::HMAC.hexdigest(
          "SHA256",
          recorder.fdr_auth_key,
          COMMAND_SIGNATURE_DOMAIN + canonical
        )
        response.headers["X-FDR-Command-Sequence"] = command.id.to_s
        response.headers["X-FDR-Recording-Enabled"] = command.requested_enabled ? "1" : "0"
        response.headers["X-FDR-Command-Signature"] = signature
      end

      def recording_command_payload(command)
        return unless command

        {
          sequence: command.id,
          requested_enabled: command.requested_enabled,
          status: command.status,
          result: command.result,
          acknowledged_at: command.acknowledged_at&.iso8601(3)
        }
      end

      def normalize_device_id(value)
        raise KeyError unless FdrIdentity::DeviceId.valid?(value)

        FdrIdentity::DeviceId.normalize(value)
      end

      def valid_signature?(recorder, body)
        received = request.headers["X-FDR-Signature"].to_s.downcase
        return false unless received.match?(/\A[0-9a-f]{64}\z/)

        key = recorder.fdr_auth_key
        return false unless key&.bytesize == EmbeddedController::FDR_AUTH_KEY_BYTES

        expected = OpenSSL::HMAC.hexdigest("SHA256", key, SIGNATURE_DOMAIN + body)
        ActiveSupport::SecurityUtils.secure_compare(received, expected)
      end

      def valid_timestamp?(value)
        sent_at = Time.at(Integer(value), in: "UTC")
        (Time.current - sent_at).abs <= SIGNATURE_CLOCK_SKEW
      rescue ArgumentError, TypeError
        false
      end
    end
  end
end
