module Signal
  # The checklist owns campaign progress, even when no ground station is online.
  class FlightContext
    attr_reader :flight, :session, :problem, :device_id

    def initialize(user, heard: nil)
      scope = Flight.visible_to(user)
      signed = FlightOperationCheck.signed.where.not(flight_id: nil)
      climbing = scope.where(id: signed.where(list: "flight_2").select(:flight_id))
        .where.not(id: signed.where(list: "flight_7").select(:flight_id))
      remote = scope.where(status: "preparation", flight_operation_id: nil).where.not(remote_start_requested_at: nil)
      candidates = climbing.or(remote).or(scope.where(id: TestFlight.where(debriefed_at: nil).select(:flight_id)))
        .or(scope.where(status: "live", flight_operation_id: nil))
        .includes(:aircraft, :fdr, flight_operation: :checks, test_flight: :actions)
        .select { |entry| self.class.active?(entry) }
      heard = FdrIdentity::DeviceId.normalize(heard) if heard.present?
      if candidates.many? && heard.present?
        matches = candidates.select { |entry| self.class.recorder(entry)&.device_id == heard }
        candidates = matches if matches.one?
      end
      if candidates.many?
        @problem = "Multiple active flights. Waiting for an unambiguous recorder assignment."
        return
      end
      @flight = candidates.first
      return unless flight

      @device_id = self.class.recorder(flight)&.device_id
      @session = flight.signal_sessions.where(status: %w[live syncing]).recent.first
      @problem = if device_id.blank?
        "No SEAT assigned. Check the flight equipment in Sillage."
      elsif session && session.station_metadata["recorder_device_id"] != device_id
        "Recorder assignment changed. Telemetry isolated."
      elsif heard.present? && heard != device_id
        "Wrong recorder. Expected #{device_id}, received #{heard}. Telemetry isolated."
      end
    end

    def self.active?(flight)
      flight.operational_status == "in_flight" ||
        (flight.preparation? && !flight.flight_operation_id && flight.remote_start_requested_at.present?)
    end

    def self.recorder(flight)
      assembly = flight.fdr || flight.aircraft&.installed_fdr
      return unless assembly
      return assembly.embedded_controller unless assembly.fdr_system?

      seats = assembly.fdr_modules_at.select { |part| part.fdr_component_type == "SEAT" }
      seats.first.embedded_controller if seats.one?
    end
  end
end
