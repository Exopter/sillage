require "test_helper"

class SignalPhoneHubTest < ActionDispatch::IntegrationTest
  PHONE = { "User-Agent" => "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1" }.freeze

  setup { sign_in_as users(:julien) }

  test "a phone opens telemetry without a remote control" do
    get signal_path, headers: PHONE
    assert_response :success
    assert_select ".signal-root"
    assert_select "a[href=?]", remote_path, count: 0
  end

  test "a computer keeps the station page" do
    get signal_path
    assert_select ".signal-phone", count: 0
    assert_select ".signal-root", count: 1
  end

  test "a running gateway opens in observer mode on a phone" do
    flight = users(:julien).flights.create!(status: "live", fdr: signal_recorder.assembly)
    create_signal_session(flight:, gateway_seen_at: Time.current)
    get signal_path, headers: PHONE
    assert_select ".signal-watch h1", text: /#{flight.code}/
    assert_select ".signal-watch button", count: 0
  end

  test "a read-only member keeps the session list on a phone" do
    delete session_path
    sign_in_as users(:member)
    get signal_path, headers: PHONE
    assert_select ".signal-phone", count: 0
  end
end
