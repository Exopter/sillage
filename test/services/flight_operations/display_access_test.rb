require "test_helper"

class FlightOperations::DisplayAccessTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.utc(2026, 12, 14, 8)
    @admin = users(:julien)
    @operator = person(users(:operator), "Olga Perez", "operator")
    @systems = person(users(:member), "Noor Haddad", "onboard_systems_engineer")
    @aircraft = campaign_aircraft
    configuration = create_fdr_functional_configuration(version: 2)
    @system = Assembly.create!(fdr_component_type: "SYSTEMS", fdr_functional_configuration: configuration)
    @display = Assembly.create!(fdr_component_type: "DISPLAY", fdr_functional_configuration: configuration, parent: @system)
    @aircraft.installations.create!(installable: Assembly.create!(name: "Wing"), installed_at: 2.hours.ago)
    @aircraft.installations.create!(installable: @system, installed_at: 1.hour.ago)
    @board = EmbeddedController.create!(device_id: "ECU-112233445566")
    @display.fdr_board_installations.create!(embedded_controller: @board, installed_at: 1.hour.ago)
    @recorder_key = (0..31).to_a.pack("C*")
    @board.install_fdr_auth_key!(@recorder_key)
    @campaign = campaign("Climb")
    assign(@campaign, "flightOperator", @operator)
    assign(@campaign, "onboardSystems", @systems)
  end

  # The same vector is checked by the firmware and the app.
  test "the key of a pass is the one the Display derives" do
    pass = FlightOperations::DisplayAccess.encode(rights: 7, generation: 3, user_id: 42, campaign_id: 9)
    assert_equal "0107000003000000" + "2a00000009000000", pass.unpack1("H*")
    assert_equal "6b750966faba8b4b9bcc4a8241ac75d219c374901742a94639a09d2947e32cb6",
      FlightOperations::DisplayAccess.key(@recorder_key, pass).unpack1("H*")
  end

  test "each member fetches a personal pass that never carries the recorder key" do
    body = fetch(@operator)
    assert_response :success
    assert_match(/no-store/, response.headers["Cache-Control"])
    assert_equal "ECU-112233445566", body["device_id"]
    assert_equal "2026-12-19T23:00:00Z", body["expires"]
    assert_equal [ 1, 7, 0, 1, @operator.id, @campaign.id ], decode(body)
    assert_equal 3, decode(fetch(@systems))[1], "only the operator sends the checklist"
    assert_not_equal body["key"], fetch(@systems)["key"]

    get api_app_v1_field_campaign_path(@campaign), headers: auth(@operator)
    assert_equal body["id"], response.parsed_body["displayPass"]
    assert_not_includes response.body, body["key"]
    assert_not_includes response.body, Base64.strict_encode64(@recorder_key)
  end

  test "optional roles open the Display when an account has that name" do
    visitor = User.create!(email_address: "heli@example.test", password: "password-for-tests-1", role: "operator",
      first_name: "Remy", last_name: "Vale", invitation_accepted_at: Time.current)
    @campaign.crew_members.create!(role: "heliPilot", name: "Remy Vale")
    @campaign.crew_members.create!(role: "groundOperator", name: "Nobody Known")
    assert_equal 3, decode(fetch(visitor))[1]
    visitor.update!(role: "user")
    fetch(visitor)
    assert_response :forbidden
  end

  test "the pilot gets priority without checklist rights or invalidating other passes" do
    old_operator = fetch(@operator)
    old_crew = fetch(@systems)
    @systems.user_certifications.create!(code: "test_pilot", granted_by: @admin)
    pilot = assign(@campaign, "pilot", @systems)

    priority_pass = fetch(@systems)
    assert_equal [ 1, 11, 0, 1, @systems.id, @campaign.id ], decode(priority_pass)
    assert_not_equal old_crew["id"], priority_pass["id"]
    assert_equal old_operator["id"], fetch(@operator)["id"]

    pilot.destroy!
    assert_equal [ 1, 3, 0, 2, @systems.id, @campaign.id ], decode(fetch(@systems))
    assert_not_equal old_operator["id"], fetch(@operator)["id"]
  end

  test "the team and strangers get no pass" do
    follower = User.create!(email_address: "team@example.test", password: "password-for-tests-1", role: "operator", invitation_accepted_at: Time.current)
    fetch(follower)
    assert_response :forbidden
    @campaign.team << follower
    get api_app_v1_field_campaign_path(@campaign), headers: auth(follower)
    assert_response :success
    assert_nil response.parsed_body["displayPass"]
    fetch(follower)
    assert_response :not_found
    get display_pass_api_app_v1_field_campaign_path(@campaign)
    assert_response :unauthorized
  end

  test "losing access raises the generation, gaining it does not" do
    assert_equal 1, generation
    before = fetch(@operator)["id"]
    assign(@campaign, "heliPilot", @operator)
    assert_equal 1, generation
    assert_equal before, fetch(@operator)["id"]

    @systems.active_certifications.sole.revoke!(@admin)
    assert_equal 2, generation
    assert_not_equal before, fetch(@operator)["id"]
    assert_equal 2, generation

    # Another open campaign on the same aircraft counts too, until it closes.
    other = campaign("Second")
    assign(other, "flightOperator", @operator)
    assert_equal 2, generation
    other.update!(closed_at: Time.current)
    assert_equal 3, generation
  end

  test "a pass needs a linked Display and a current campaign" do
    @board.revoke_fdr_auth_key!
    fetch(@operator)
    assert_response :not_found
    @board.install_fdr_auth_key!(@recorder_key)
    travel_to Time.utc(2026, 12, 19, 22, 59)
    fetch(@operator)
    assert_response :success
    travel_to Time.utc(2026, 12, 19, 23)
    fetch(@operator)
    assert_response :not_found
    @campaign.update!(closed_at: Time.current)
    fetch(@operator)
    assert_response :forbidden
  end

  private

  def person(user, name, code)
    first, last = name.split
    user.update!(role: "operator", first_name: first, last_name: last, invitation_accepted_at: Time.current)
    user.user_certifications.create!(code:, granted_by: @admin)
    user
  end

  def campaign(name)
    FlightOperation.create!(name:, location: "Drop zone", mothership: "Carrier", aircraft: @aircraft, time_zone: "Europe/Paris",
      starts_on: "2026-12-14", ends_on: "2026-12-18")
  end

  def assign(campaign, role, user) = campaign.crew_members.create!(role:, name: user.full_name)

  def auth(user) = { "Authorization" => "Bearer #{AppToken.issue!(user:).token}" }

  def fetch(user)
    get display_pass_api_app_v1_field_campaign_path(@campaign), headers: auth(user)
    response.parsed_body
  end

  def decode(body) = Base64.strict_decode64(body["pass"]).unpack("CCS<L<L<L<")

  def generation = decode(fetch(@operator))[3]
end
