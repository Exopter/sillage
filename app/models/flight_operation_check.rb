# One signed item, scoped to an operation, a day or an individual flight.
class FlightOperationCheck < ApplicationRecord
  belongs_to :flight_operation, inverse_of: :checks
  belongs_to :recorded_by, class_name: "User", optional: true

  belongs_to :flight, optional: true
  belongs_to :checklist_version, optional: true
  before_create { self.checklist_version_id = (flight || flight_operation).checklist_version_id }
  validates :list, inclusion: { in: FlightProcedures::LISTS.keys }, unless: :flight_id?
  validate :flight_phase, if: :flight_id?

  validates :item_key, :signer_name, :signed_at, presence: true
  validates :item_key, :signer_name, length: { maximum: 200 }
  validates :note, :skipped_reason, length: { maximum: 1_000 }

  scope :in_force, -> { where(removed_at: nil) }
  scope :signed, -> { in_force.where(skipped_reason: nil) }

  after_create :return_wing_for_flight
  after_create_commit :close_telemetry
  after_update_commit :withdraw_telemetry, if: :saved_change_to_removed_at?

  private

  def withdraw_telemetry
    return unless flight_id? && list == "flight_2" && removed_at
    return if flight.reload.operational_status == "in_flight"

    flight.signal_sessions.where(status: "live").each do |stream|
      stream.with_lock { stream.retire_stream!(removed_at) if stream.passive? && stream.status == "live" }
    end
  end

  def close_telemetry
    return unless flight_id? && list == "flight_7" && skipped_reason.blank? && removed_at.nil?

    SignalSession.finish_telemetry!(flight, signed_at)
  end

  def return_wing_for_flight
    # Match FlightProgress. Taxi also covers flights without an Ascent signature.
    return unless flight_id? && list.in?(%w[flight_2 flight_7]) && skipped_reason.blank? && removed_at.nil?

    WingReturn.record!(flight, at: signed_at)
  end

  def flight_phase
    unless flight&.flight_operation_id == flight_operation_id && flight_operation.checklist_for(flight).flight_phases.any? { |phase| phase["key"] == list }
      errors.add(:list, "must be a phase of this flight")
    end
  end
end
