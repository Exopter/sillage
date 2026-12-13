# Runs every minute: what each crew should hear is read from the current state of its campaign.
class CampaignNoticesJob < ApplicationJob
  def perform
    FlightOperation.open.where(starts_on: ..2.days.from_now, ends_on: 2.days.ago..).find_each do |operation|
      FlightOperations::Notices.new(operation).publish!
    rescue StandardError => error
      # One campaign must not silence the others.
      Rails.error.report(error, handled: true, context: { flight_operation_id: operation.id })
    end
  end
end
