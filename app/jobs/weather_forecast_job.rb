# Runs on the single-threaded geocoding queue, which holds the OpenStreetMap request rate.
class WeatherForecastJob < ApplicationJob
  queue_as :geocoding

  # An open page asks again a few minutes later.
  discard_on Weather::PlaceFinder::Error, Weather::MetNorway::Error do |_job, error|
    Rails.logger.warn("Weather forecast unavailable: #{error.message}")
  end

  def perform(location, place = nil)
    place = Weather::PlaceFinder::Place.new(**place) if place
    Weather::Forecast.new(location, place:).refresh!
  end
end
