# Forgets the phones that Apple or Google no longer reach, such as after the app is removed.
class PushReceiptsJob < ApplicationJob
  retry_on PushNotifications::Expo::Unavailable, wait: 5.minutes, attempts: 3

  # Push tokens by receipt.
  def perform(receipts)
    PushNotifications::Expo.new.forget_unreachable(receipts)
  end
end
