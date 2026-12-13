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

  after_create :return_wing_if_complete, if: -> { flight_id? && list == "flight_7" }

  private

  def return_wing_if_complete
    items = flight_operation.checklist_for(flight).phase(list)["items"].pluck("id")
    signed = flight_operation.checks.signed.where(flight_id:, list:).pluck(:item_key)
    WingReturn.record!(flight, at: signed_at) if items.any? && (items - signed).empty?
  end

  def flight_phase
    unless flight&.flight_operation_id == flight_operation_id && flight_operation.checklist_for(flight).flight_phases.any? { |phase| phase["key"] == list }
      errors.add(:list, "must be a phase of this flight")
    end
  end
end
