# The pilot's approval of one version of a procedure document.
class FlightProcedureApproval < ApplicationRecord
  belongs_to :flight_operation, inverse_of: :procedure_approvals
  belongs_to :recorded_by, class_name: "User", optional: true

  validate :assigned_pilot, on: :create
  validates :document, inclusion: { in: FlightProcedures::DOCUMENTS.keys }
  validates :version, :source_edited_on, :signer_name, :approved_at, presence: true
  validates :signer_name, length: { maximum: 200 }

  private

  def assigned_pilot
    unless flight_operation&.signer?("pilot", recorded_by) && recorded_by.full_name&.casecmp?(signer_name.to_s.squish)
      errors.add(:base, "Only the assigned pilot can approve the checklist.")
    end
  end
end
