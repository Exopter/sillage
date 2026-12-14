class SignalReconciliationJob < ApplicationJob
  queue_as :imports
  discard_on ActiveJob::DeserializationError

  def perform(session)
    return unless session.status == "completed" && session.flight&.waiting_for_recording?

    overlapping = Flight.where("started_at < ? AND ended_at > ?", session.ended_at, session.started_at)
    imports = FlightImport.where(import_type: "exofdr", status: "imported", target_flight_id: nil)
    imports = if session.passive?
      imports.where(device_id: session.station_metadata["recorder_device_id"])
    else
      imports.where(user: session.user)
    end
    candidates = imports.where(id: overlapping.select(:flight_import_id))
      .or(imports.where("details ->> 'signal_flight_id' = ?", session.flight_id.to_s))
    candidates = candidates.or(imports.where(log_started_at: nil)) if session.passive?
    candidates.find_each { |flight_import| Signal::ReconcileRecording.new(flight_import).call }
  end
end
