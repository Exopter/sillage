require "test_helper"

class PushNotificationsActivityKitTest < ActiveSupport::TestCase
  test "provider credentials alone cannot enable campaign delivery" do
    keys = %w[APNS_TEAM_ID APNS_KEY_ID APNS_PRIVATE_KEY_BASE64 FLIGHT_LIVE_ACTIVITIES_ENABLED]
    original = keys.to_h { |key| [ key, ENV[key] ] }
    keys.each { |key| ENV[key] = "example" }
    ENV["FLIGHT_LIVE_ACTIVITIES_ENABLED"] = "false"
    assert_not PushNotifications::ActivityKit.configured?
    assert_raises(RuntimeError) { PushNotifications::ActivityKit.send_event("test", sandbox: true, aps: {}) }
    ENV["FLIGHT_LIVE_ACTIVITIES_ENABLED"] = "true"
    assert PushNotifications::ActivityKit.configured?
  ensure
    original.each { |key, value| ENV[key] = value }
  end
end
