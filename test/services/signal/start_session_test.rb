require "test_helper"

class Signal::StartSessionTest < ActiveSupport::TestCase
  setup do
    @user = users(:julien)
    @flight = @user.flights.create!(status: "live", fdr: signal_recorder.assembly)
    @token = SecureRandom.uuid
  end

  def attach(user = @user, token: @token)
    Signal::StartSession.new(device_id: signal_recorder.device_id, user:, flight_id: @flight.id, token:).call
  end

  test "a visible flight retains ownership when another operator provides telemetry" do
    share_flight(@flight, with: users(:operator))
    session = attach(users(:operator))
    assert_equal users(:operator), session.user
    assert_equal @user, @flight.reload.user
    unshare_flight(@flight)
    assert_raises(Signal::StartSession::InvalidFlight) { attach(users(:operator)) }
  end

  test "only one gateway, with a new stream after expiry" do
    stream = attach
    assert_equal stream, attach
    assert_raises(Signal::StartSession::InvalidFlight) { attach(token: SecureRandom.uuid) }
    travel 16.seconds
    assert_not_equal stream, attach(token: SecureRandom.uuid)
    assert_equal "completed", stream.reload.status
    assert_predicate @flight.reload, :live?
  end

  test "a prepared flight and an ambiguous recorder cannot receive data" do
    @flight.update!(status: "preparation")
    assert_raises(Signal::StartSession::InvalidFlight) { attach }
    @flight.update!(status: "live")
    @user.flights.create!(status: "live", fdr: signal_recorder.assembly)
    assert_raises(Signal::StartSession::InvalidFlight) { attach }
  end
end
