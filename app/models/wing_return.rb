# Consume the release once per flight, even when landing checks or a
# recording arrive after the next release.
class WingReturn < ApplicationRecord
  belongs_to :aircraft
  belongs_to :assembly, optional: true
  belongs_to :flight, optional: true

  def self.record!(flight, at:)
    return unless flight.flight_operation_id && flight.sky? && at
    return if exists?(flight_id: flight.id)

    aircraft = flight.aircraft
    return unless aircraft&.exowing?(at: flight.started_at || at)

    aircraft.with_lock do
      next if exists?(flight_id: flight.id)

      create!(flight:, aircraft:, flight_code: flight.code, returned_at: at)
    end
  end
end
