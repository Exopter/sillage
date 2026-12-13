# Keeps the forecast of every campaign with a flight close enough up to date, with no page open.
class CampaignForecastsJob < ApplicationJob
  def perform
    FlightOperation.open.find_each(&:request_forecast)
  end
end
