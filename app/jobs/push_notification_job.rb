class PushNotificationJob < ApplicationJob
  discard_on ActiveJob::DeserializationError, ActiveRecord::RecordNotFound
  retry_on PushNotifications::Expo::Unavailable, wait: 20.seconds, attempts: 5

  def perform(notification)
    receipts = notification.with_lock do
      next if notification.sent_at || notification.expires_at <= Time.current

      notices = FlightOperations::Notices.new(notification.flight_operation)
      if notification.event
        if notices.quiet?
          notification.update!(dispatch_at: 1.minute.from_now)
          next
        end
        events = FlightOperations::CampaignEvents.new(notification.flight_operation)
        unless events.current?(notification)
          notification.update!(dispatch_at: nil, expires_at: Time.current)
          next
        end
        events.refresh_delivery(notification)
      elsif (current = notices.current_notice(notification))
        notification.assign_attributes(title: current.title, body: current.body, path: current.path)
      else
        # Leave a reminder free to come back when the situation warrants it again.
        notification.destroy!
        next
      end

      deliver(notification)
    end
    PushReceiptsJob.set(wait: 15.minutes).perform_later(receipts) if receipts.present?
  end

  private

  def deliver(notification)
    devices = PushDevice.joins(:app_token).where(app_tokens: { user_id: notification.user_id }).to_a
    return if devices.empty?

    receipts = PushNotifications::Expo.new.deliver(notification, devices)
    if receipts.any?
      notification.update!(sent_at: Time.current)
    elsif notification.event
      notification.update!(dispatch_at: nil, expires_at: Time.current)
    end
    receipts
  end
end
