# A flight can finish through several channels. Only its first end returns the
# installed wing to maintenance, even when a recording is imported later.
class WingReturn < ApplicationRecord
  belongs_to :assembly
  belongs_to :flight, optional: true

  def self.record!(flight, at:)
    return unless flight.flight_operation_id && flight.sky? && at
    return if exists?(flight_id: flight.id)

    wing = flight.aircraft&.installed_wing(at: flight.started_at || at)
    return unless wing

    wing.with_lock do
      next if exists?(flight_id: flight.id)

      create!(flight:, assembly: wing, flight_code: flight.code, returned_at: at)
      next if wing.wing_releases.where("released_at > ?", at).exists?
      next unless wing.releasable?

      wing.update!(serviceability_state: "in_maintenance")
    end
  end
end
