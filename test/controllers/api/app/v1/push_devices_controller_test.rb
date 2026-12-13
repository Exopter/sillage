require "test_helper"

class Api::App::V1::PushDevicesControllerTest < ActionDispatch::IntegrationTest
  test "a phone follows its last sign-in and leaves with it" do
    put api_app_v1_push_device_path, params: { token: "ExponentPushToken[abc]", platform: "ios" }, as: :json
    assert_response :unauthorized

    first, second = AppToken.issue!(user: users(:julien)), AppToken.issue!(user: users(:member))
    [ first, first, second ].each do |session|
      put api_app_v1_push_device_path, params: { token: "ExponentPushToken[abc]", platform: "ios" }, headers: auth(session), as: :json
      assert_response :no_content
    end
    assert_equal users(:member), PushDevice.sole.user

    put api_app_v1_push_device_path, params: { token: "elsewhere", platform: "ios" }, headers: auth(second), as: :json
    assert_response :unprocessable_entity
    delete api_app_v1_current_token_path, headers: auth(second)
    assert_equal 0, PushDevice.count
  end

  private

  def auth(session) = { "Authorization" => "Bearer #{session.token}" }
end
