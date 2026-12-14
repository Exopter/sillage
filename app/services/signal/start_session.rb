module Signal
  # Attach a telemetry stream, never start a flight or control the recorder.
  class StartSession
    InvalidFlight = Class.new(StandardError)

    def initialize(user:, flight_id:, device_id:, token:, transport: nil)
      @user, @flight_id, @device_id, @token, @transport = user, flight_id, device_id, token, transport
    end

    def call
      raise InvalidFlight, "A gateway token is required." unless SignalStation::KEY_FORMAT.match?(@token.to_s)

      SignalSession.transaction do
        access = RecorderAccess.resolve!(@device_id)
        raise InvalidFlight, "Unknown recorder." unless access.recorder
        access.recorder.lock!
        context = FlightContext.new(@user, heard: access.device_id)
        flight = context.flight
        raise InvalidFlight, context.problem if context.problem
        raise InvalidFlight, "No matching active flight." unless flight && flight.id == @flight_id.to_i
        raise InvalidFlight, "Recording already imported." if flight.flight_import_id

        digest = Digest::SHA256.hexdigest(@token)
        if (existing = context.session)
          existing.lock!
          raise InvalidFlight, "Flight has ended." unless existing.status == "live"
          return existing if existing.gateway_token_digest == digest
          raise InvalidFlight, "Gateway already connected." if existing.gateway_seen_at && existing.gateway_seen_at > 15.seconds.ago
          raise InvalidFlight, "Legacy acquisition still active." unless existing.passive?

          existing.retire_stream!(Time.current)
        end
        flight.lock!
        raise InvalidFlight, "Flight has ended." unless FlightContext.active?(flight) && !flight.flight_import_id
        raise InvalidFlight, "Recorder changed." unless FlightContext.recorder(flight)&.device_id == access.device_id
        @user.signal_sessions.create!(flight:, gateway_token_digest: digest, gateway_seen_at: Time.current,
          station_metadata: { "source" => "telemetry", "telemetry_only" => true, "transport" => @transport,
            "recorder_device_id" => access.device_id, "recorder_assembly_id" => access.assembly&.id, "environment" => flight.environment })
      end
    end
  end
end
