# One step of a test flight. Never deleted: an undone action keeps the time it was undone.
class TestFlightAction < ApplicationRecord
  after_commit { FlightActivitiesJob.refresh(test_flight&.flight_id) if PushNotifications::ActivityKit.configured? }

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
  validates :emergency_code, format: { with: /\A[1-7][A-K]\z/ }, if: -> { kind == "emergency" }
end
