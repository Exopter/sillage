# The chief pilot's approval of one version of a procedure document.
class FlightProcedureApproval < ApplicationRecord
  belongs_to :flight_operation, inverse_of: :procedure_approvals
  belongs_to :recorded_by, class_name: "User", optional: true

  validates :document, inclusion: { in: FlightProcedures::DOCUMENTS.keys }
  validates :version, :source_edited_on, :signer_name, :approved_at, presence: true
  validates :signer_name, length: { maximum: 200 }
end
