# One signed line of a preparation list.
class FlightOperationCheck < ApplicationRecord
  belongs_to :flight_operation, inverse_of: :checks
  belongs_to :recorded_by, class_name: "User", optional: true

  validates :list, inclusion: { in: FlightProcedures::LISTS.keys }
  validates :item_key, :signer_name, :signed_at, presence: true
  validates :item_key, :signer_name, length: { maximum: 200 }
  validates :note, :skipped_reason, length: { maximum: 1_000 }

  scope :in_force, -> { where(removed_at: nil) }
end
