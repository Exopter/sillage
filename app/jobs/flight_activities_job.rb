class FlightActivitiesJob < ApplicationJob
  def self.refresh(id)
    perform_later(id) if id && PushNotifications::ActivityKit.configured?
  end

  def perform(flight_id = nil)
    return unless PushNotifications::ActivityKit.configured?

    if flight_id
      flight = Flight.find_by(id: flight_id)
      FlightOperations::LiveActivity.new(flight).sync! if flight&.flight_operation_id
    else
      return unless AppToken.where.not(activity_token: nil).exists? || FlightActivity.exists?

      recent = Flight.where(flight_operation: FlightOperation.open, flown_on: Date.current.yesterday..Date.current.tomorrow)
      undated = Flight.where(flight_operation: FlightOperation.open, flown_on: nil, updated_at: 8.hours.ago..)
      recent.or(undated).or(Flight.where(id: FlightActivity.select(:flight_id))).ids.each { |id| self.class.perform_later(id) }
    end
  end
end
