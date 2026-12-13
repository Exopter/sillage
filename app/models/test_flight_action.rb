# One step of a test flight. Never deleted: an undone action keeps the time it was undone.
class TestFlightAction < ApplicationRecord
  KINDS = %w[checked validated skipped reached emergency jumpCancelled stopped].freeze

  belongs_to :test_flight, inverse_of: :actions
  belongs_to :recorded_by, class_name: "User", optional: true

  validates :uid, :signer_name, :occurred_at, presence: true
  validates :signer_name, length: { maximum: 200 }
  validates :reason, length: { maximum: 2_000 }
  validates :kind, inclusion: { in: KINDS }
  validates :block, inclusion: { in: FlightProcedures::BLOCKS.keys }, if: -> { kind.in?(%w[checked validated skipped]) }
  validates :reason, presence: true, if: -> { kind.in?(%w[skipped stopped]) }
  validates :phase, inclusion: { in: 4..7 }, if: -> { kind == "reached" }
  validates :emergency_code, inclusion: { in: FlightProcedures::EMERGENCIES.keys }, if: -> { kind == "emergency" }
end
