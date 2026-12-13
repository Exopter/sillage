require "test_helper"

class Imu::DisplayZerosTest < ActionDispatch::IntegrationTest
  TILT = [ 0.9961946980917455, 0.08715574274765817, 0.0, 0.0 ].freeze

  setup do
    travel_to Time.utc(2026, 12, 14, 8)
    @operator = users(:operator)
    @operator.update!(role: "operator", first_name: "Olga", last_name: "Perez", invitation_accepted_at: Time.current)
    @operator.user_certifications.create!(code: "operator", granted_by: users(:julien))
    configuration = create_fdr_functional_configuration(version: 2)
    @system = Assembly.create!(assembly_type: "ExoFDR", fdr_component_type: "SYSTEMS", fdr_functional_configuration: configuration)
    display, @central, @seat = %w[DISPLAY CENTRAL SEAT].map do |type|
      Assembly.create!(assembly_type: "ExoFDR", fdr_component_type: type, fdr_functional_configuration: configuration, parent: @system)
    end
    aircraft(:exowing).installations.create!(installable: Assembly.create!(name: "Wing", assembly_type: "Exowing"), installed_at: 2.hours.ago)
    aircraft(:exowing).installations.create!(installable: @system, installed_at: 1.hour.ago)
    @board = EmbeddedController.create!(device_id: "ECU-112233445566")
    display.fdr_board_installations.create!(embedded_controller: @board, installed_at: 1.hour.ago)
    @campaign = FlightOperation.create!(name: "Climb", location: "Drop zone", mothership: "Carrier", aircraft: aircraft(:exowing),
      time_zone: "Europe/Paris", starts_on: "2026-12-14", ends_on: "2026-12-18")
    @campaign.crew_members.create!(role: "flightOperator", name: @operator.full_name)
  end

  test "a crew member records the mounting and the zero of each module" do
    send_zeros(central: { mounting: "belly", zero: TILT }, seat: { mounting: "upsideDown", zero: [ 1, 0, 0, 0 ] })
    assert_response :created
    assert_equal({ "central" => "recorded", "seat" => "recorded" }, response.parsed_body["modules"])
    assert_equal Imu::Mount::BELLY, @central.reload.imu_mount_profile
    assert_equal TILT, @central.imu_zero_at
    change = @central.imu_zero_change_at
    assert_in_delta 10, change["roll"], 0.001
    assert_equal [ "ECU-112233445566", @operator.id ], change.values_at("device_id", "user_id")
    assert_equal Imu::Mount::UPSIDE_DOWN, @seat.reload.imu_mount_profile
  end

  test "sending twice records once, and a reset removes the zero" do
    2.times { send_zeros(central: { mounting: "belly", zero: TILT }) }
    assert_equal 1, @central.reload.imu_zero_history.size
    assert_equal 1, @central.imu_mount_history.size
    travel 1.minute
    send_zeros(central: { mounting: "belly", zero: nil })
    assert_nil @central.reload.imu_zero_at
    assert_equal TILT, @central.imu_zero_at(30.seconds.ago)
  end

  test "a phone that was offline keeps the order of the measurements" do
    send_zeros(at: 10.minutes.ago, central: { mounting: "upsideDown", zero: [ 1, 0, 0, 0 ] })
    send_zeros(at: 30.minutes.ago, central: { mounting: "belly", zero: TILT })
    assert_equal Imu::Mount::UPSIDE_DOWN, @central.reload.imu_mount_profile
    assert_equal [ 1, 0, 0, 0 ], @central.imu_zero_at
    assert_equal Imu::Mount::BELLY, @central.imu_mount_profile_at(20.minutes.ago)
    assert_equal TILT, @central.imu_zero_at(20.minutes.ago)
  end

  test "the mounting set at assembly is the one Sillage knows" do
    send_zeros(central: { mounting: "installed", zero: TILT })
    assert_equal "mounting_unknown", response.parsed_body.dig("modules", "central")
    assert_empty @central.reload.imu_zero_history
    @central.update!(imu_mount_profile: Imu::Mount::BELLY)
    travel 1.minute
    send_zeros(central: { mounting: "installed", zero: TILT })
    assert_equal TILT, @central.reload.imu_zero_at
    @seat.update!(parent: nil)
    send_zeros(seat: { mounting: "belly", zero: TILT })
    assert_equal "not_installed", response.parsed_body.dig("modules", "seat")
  end

  test "strangers and closed campaigns are refused, the owner is not" do
    stranger = User.create!(email_address: "stranger@example.test", password: "password-for-tests-1", role: "operator", invitation_accepted_at: Time.current)
    send_zeros(user: stranger, central: { mounting: "belly", zero: TILT })
    assert_response :forbidden
    @campaign.update!(closed_at: Time.current)
    send_zeros(central: { mounting: "belly", zero: TILT })
    assert_response :forbidden
    assert_empty @central.reload.imu_zero_history
    stranger.recorder_ownerships.create!(embedded_controller: @board, name: "FDR V2", linked_at: 1.hour.ago)
    send_zeros(user: stranger, central: { mounting: "belly", zero: TILT })
    assert_response :created
    post api_app_v1_imu_zeros_path, params: {}, as: :json
    assert_response :unauthorized
  end

  test "impossible values are refused" do
    upside = [ 0, 1, 0, 0 ]
    [ { central: { mounting: "belly", zero: upside } }, { central: { mounting: "belly", zero: [ 1, 1, 1, 1 ] } },
      { central: { mounting: "sideways", zero: TILT } }, { central: "belly" }, { wing: { mounting: "belly", zero: TILT } } ].each do |modules|
      send_zeros(**modules)
      assert_response :unprocessable_entity, modules.inspect
    end
    send_zeros(at: 31.days.ago, central: { mounting: "belly", zero: TILT })
    assert_response :unprocessable_entity
    assert_empty @central.reload.imu_zero_history
  end

  private

  def send_zeros(user: @operator, at: Time.current, **modules)
    post api_app_v1_imu_zeros_path, as: :json, headers: { "Authorization" => "Bearer #{AppToken.issue!(user:).token}" },
      params: { device_id: @board.device_id, measured_at: at.iso8601(3), modules: }
  end
end
