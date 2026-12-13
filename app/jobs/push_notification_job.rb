class PushNotificationJob < ApplicationJob
  discard_on ActiveJob::DeserializationError
  retry_on PushNotifications::Expo::Unavailable, wait: 20.seconds, attempts: 5

  def perform(notification)
    return if notification.sent_at || notification.expires_at.past?
    # The situation moved since: say nothing, and leave the notice free to come back.
    return notification.destroy! unless FlightOperations::Notices.new(notification.flight_operation).due?(notification)

    devices = PushDevice.joins(:app_token).where(app_tokens: { user_id: notification.user_id }).to_a
    receipts = PushNotifications::Expo.new.deliver(notification, devices)
    return if receipts.empty?

    notification.update!(sent_at: Time.current)
    PushReceiptsJob.set(wait: 15.minutes).perform_later(receipts)
  end
end
