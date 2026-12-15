# Runs every minute: what each crew should hear is read from the current state of its campaign.
class CampaignNoticesJob < ApplicationJob
  def perform
    dispatch_changes
    FlightOperation.open.where(starts_on: ..2.days.from_now, ends_on: 2.days.ago..).find_each do |operation|
      FlightOperations::Notices.new(operation).publish!
    rescue StandardError => error
      # One campaign must not silence the others.
      Rails.error.report(error, handled: true, context: { flight_operation_id: operation.id })
    end
  end

  private

  def dispatch_changes
    FlightNotification.where.not(dispatch_at: nil).where(sent_at: nil, expires_at: ..Time.current).update_all(dispatch_at: nil)
    reachable = AppToken.joins(:push_device).select(:user_id)
    pending = FlightNotification.where(user_id: reachable, sent_at: nil, dispatch_at: ..Time.current, expires_at: Time.current..)
    pending.find_each do |notice|
      next unless pending.where(id: notice.id).update_all(dispatch_at: 5.minutes.from_now) == 1

      PushNotificationJob.perform_later(notice)
    end
  end
end
