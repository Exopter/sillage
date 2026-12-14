class FlightWeatherJob < ApplicationJob
  queue_as :geocoding

  retry_on Weather::Observations::Error, Weather::Metar::Error, Weather::PlaceFinder::Error, wait: 5.minutes, attempts: 3

  def perform(id = nil)
    return schedule_recent unless id

    flight = Flight.find_by(id:)
    Weather::Archive.new(flight).capture if flight
  end

  private

  # Checklist landings need not change the flight row. Also pick up delayed imports.
  def schedule_recent
    recent = 1.day.ago
    landed = FlightOperationCheck.signed.where(list: "flight_7", updated_at: recent..).select(:flight_id)
    candidates = Flight.where(updated_at: recent..).or(Flight.where(id: landed))
    candidates.where(environment: "sky").where.not(status: %w[cancelled live])
      .where.not(id: FlightWeather.where.not(observation: {}).select(:flight_id)).find_each do |flight|
      next unless Weather::Archive.new(flight).eligible?
      next unless Rails.cache.write("flight-weather/#{flight.id}/#{flight.updated_at.to_i}", true, expires_in: 1.hour, unless_exist: true)

      self.class.perform_later(flight.id)
    end
  end
end
