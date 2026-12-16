require "test_helper"

class Api::App::V1::FlightActivitiesControllerTest < ActionDispatch::IntegrationTest
  test "only the owning session can register an update token and the last sign-in owns the phone" do
    first, second = [ users(:julien), users(:member) ].map { |user| AppToken.issue!(user:) }
    token = SecureRandom.hex(32)
    put api_app_v1_flight_activity_path, params: { token: }, as: :json
    assert_response :unauthorized
    register(first, token: "bad")
    assert_response :unprocessable_entity
    register(first, token:, sandbox: true)
    assert_response :no_content
    assert_predicate first.reload, :activity_sandbox?
    entry = FlightActivity.create!(app_token: first, flight: Flight.first)
    register(second, token:, activity_id: entry.id)
    assert_response :not_found
    register(first, token:, activity_id: entry.id)
    assert_response :no_content
    assert_equal token, entry.reload.update_token
    register(second, token:)
    assert_response :no_content
    assert_nil first.reload.activity_token
    assert_equal token, second.reload.activity_token
    assert_empty FlightActivity.all
  end

  private

  def register(session, **params)
    put api_app_v1_flight_activity_path, params:, headers: { "Authorization" => "Bearer #{session.token}" }, as: :json
  end
end
