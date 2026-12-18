require "test_helper"
require Rails.root.join("db/seeds/exowing_checklist")

class Api::App::V1::FieldCampaignsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @pilot = users(:julien)
    @operator = users(:operator)
    @operator.update!(role: "operator", first_name: "Field", last_name: "Operator")
    @pilot.update!(role: "admin", first_name: "Field", last_name: "Pilot")
    @pilot.user_certifications.create!(code: "test_pilot", granted_by: @pilot)
    @operator.user_certifications.create!(code: "operator", granted_by: @pilot)
    aircraft = campaign_aircraft
    aircraft.installations.create!(installable: Assembly.create!(name: "Wing", serviceability_state: "serviceable"), installed_at: Time.current)
    version = ChecklistVersion.create!(phases: ExowingChecklist.phases("v07"), version_label: "V0.7", published_at: Time.current)
    @campaign = FlightOperation.create!(name: "Campaign", location: "Test", aircraft:, starts_on: Date.current,
      ends_on: Date.tomorrow, mothership: "Carrier", created_by: @pilot, checklist_version: version)
    @campaign.crew_members.create!(role: "pilot", name: @pilot.full_name)
    @campaign.crew_members.create!(role: "flightOperator", name: @operator.full_name)
    @path = api_app_v1_field_campaign_path(@campaign)
    @flight = @pilot.flights.create!(flight_operation: @campaign, status: "preparation", flown_on: Date.current, flown_at: "09:00")
    @flight_id = @flight.id
  end

  test "only assigned qualified crew see the ordered campaign and real flight" do
    get @path
    assert_response :unauthorized
    get @path, headers: auth(users(:member))
    assert_response :forbidden
    get api_app_v1_field_campaigns_path, headers: auth(@operator)
    assert_equal [ @campaign.id ], response.parsed_body["campaigns"].pluck("id")
    get @path, headers: auth(@operator)
    assert_response :success
    body = response.parsed_body
    assert_equal %w[00 0 1 2 3 7], body["phases"].pluck("number")
    assert_equal @flight.id, body["flights"].sole["id"]
    assert_nil body["phases"].first["items"].first["signer"]
    assert_equal @campaign.checklist.phase("flight_1")["items"].pluck("id"), body["phases"][2]["items"].pluck("id")
  end

  test "a flight has its own pilot, delegation and schedule even when the roster changes" do
    second = users(:member)
    second.user_certifications.create!(code: "test_pilot", granted_by: @pilot)
    ids = [ @pilot.id, second.id ]
    submit(@operator, kind: "pilots", pilotIds: ids, previousIds: [ @pilot.id ])
    assert_response :success
    assert_equal ids, response.parsed_body["pilots"].pluck("id")
    assert_nil response.parsed_body["pilotId"]
    get @path, headers: auth(second)
    assert_response :success
    assert_equal [ "pilot" ], response.parsed_body["roles"]
    assert_nil response.parsed_body["pilotOptions"]
    submit(second, kind: "pilots", pilotId: nil, previousIds: ids, pilotIds: [ second.id ])
    assert_response :forbidden
    prepare = { kind: "prepare", pilotId: nil, date: Date.current, time: "11:45" }
    assert_no_difference "Flight.count" do
      submit(@operator, **prepare)
      assert_response :conflict
      submit(@operator, **prepare, flightPilotId: @operator.id)
      assert_response :conflict
      submit(@operator, **prepare, flightPilotId: second.id, time: "")
      assert_response :unprocessable_entity
    end
    submit(@operator, **prepare, flightPilotId: second.id, comment: "Wind check")
    assert_response :success
    flight = @campaign.flights.order(:id).last
    assert_equal second, flight.pilot
    assert_equal "Wind check", flight.comments.sole.body
    signer = "#{@operator.full_name} pour #{second.full_name}"
    assert_equal signer, response.parsed_body["flights"].find { |row| row["id"] == flight.id }["pilotSigner"]
    change = item("flight_1").merge(flightId: flight.id)
    submit(@pilot, kind: "checks", pilotId: nil, changes: [ change.merge(by: @pilot.full_name) ])
    assert_response :forbidden
    submit(@operator, kind: "checks", pilotId: nil, changes: [ change.merge(by: signer) ])
    assert_response :success
    submit(@operator, kind: "pilots", pilotId: nil, previousIds: ids, pilotIds: [ @pilot.id ])
    assert_response :success
    assert_equal second, flight.reload.pilot
  end

  test "a second operator gets the full roster and signs with their own identity" do
    second = users(:member)
    second.update!(role: "operator")
    second.user_certifications.create!(code: "operator", granted_by: @pilot)
    @campaign.crew_members.create!(role: "flightOperator", name: second.full_name)
    get @path, headers: auth(second)
    assert_response :success
    assert_equal [ @operator.full_name, second.full_name ], response.parsed_body["operators"]
    assert_includes response.parsed_body["people"], second.full_name
    submit(second, kind: "checks", changes: [ item("flight_1").merge(by: "#{second.full_name} pour Field Pilot") ])
    assert_response :success
    assert_equal second, @campaign.checks.in_force.sole.recorded_by
  end

  test "each phase names its sections and their Display activation" do
    get @path, headers: auth(@operator)
    phase = response.parsed_body["phases"].find { |entry| entry["key"] == "flight_2" }
    assert_equal({ "title" => "2.1 – à 3000 ft AGL", "trigger" => { "type" => "height_ft", "value" => 3000 } }, phase["sections"].first)
    assert_nil response.parsed_body["phases"].third["sections"].first["trigger"]
    phase["items"].each { |entry| assert_equal entry["group"], phase["sections"][entry["block"]]["title"] }
  end

  test "the app draws whoever the campaign cites, and only them" do
    @operator.avatar.attach(io: file_fixture("feedback.png").open, filename: "operator.png", content_type: "image/png")
    stranger = users(:member)
    stranger.avatar.attach(io: file_fixture("feedback.png").open, filename: "stranger.png", content_type: "image/png")
    submit(@operator, kind: "checks", changes: [ item("flight_1") ])
    get @path, headers: auth(@pilot)
    people = response.parsed_body["people"]
    photo = @operator.avatar.attachment.id
    assert_equal [ "Field Operator", "Field Pilot" ], people.keys.sort
    assert_equal({ "initials" => "FO", "tone" => @operator.avatar_tone, "photo" => photo }, people["Field Operator"])
    assert_nil people["Field Pilot"]["photo"]

    get avatar_api_app_v1_field_campaign_path(@campaign, photo)
    assert_response :unauthorized
    get avatar_api_app_v1_field_campaign_path(@campaign, photo), headers: auth(@pilot)
    assert_response :success
    assert_equal "image/png", response.media_type
    assert_match(/private/, response.headers["Cache-Control"])
    assert_equal file_fixture("feedback.png").binread, response.body
    get avatar_api_app_v1_field_campaign_path(@campaign, photo), headers: auth(stranger)
    assert_response :forbidden
    get avatar_api_app_v1_field_campaign_path(@campaign, stranger.avatar.attachment.id), headers: auth(@pilot)
    assert_response :forbidden
  end

  test "the team follows the campaign without signing" do
    follower = users(:member)
    @campaign.team << follower
    get api_app_v1_field_campaigns_path, headers: auth(follower)
    assert_equal [ @campaign.id ], response.parsed_body["campaigns"].pluck("id")
    get @path, headers: auth(follower)
    assert_response :success
    body = response.parsed_body
    assert_empty body["roles"]
    assert_equal [ "Elias Okafor" ], body["team"]
    assert_equal @flight.id, body["flights"].sole["id"]
    assert_empty body["phases"].flat_map { |phase| phase["items"] }.filter_map { |entry| entry["signer"] }
    submit(follower, kind: "checks", changes: [ item("flight_1") ])
    assert_response :forbidden
    submit(follower, kind: "prepare")
    assert_response :forbidden
    assert_empty @campaign.checks
    @campaign.team.delete(follower)
    get @path, headers: auth(follower)
    assert_response :forbidden
  end

  test "a published pilot debrief reaches only people who can open the flight log" do
    follower = users(:member)
    @campaign.team << follower
    debrief = @flight.flight_debriefs.create!(user: @pilot, uuid: SecureRandom.uuid, status: "uploaded", summary: "Observations")
    debrief.publish_entry!(@pilot)
    assert_empty FlightNotification.all

    debrief.update!(status: "failed")
    get @path, headers: auth(@pilot)
    assert_equal true, response.parsed_body.fetch("flights").sole.fetch("debriefAvailable")
    get @path, headers: auth(follower)
    assert_equal false, response.parsed_body.fetch("flights").sole.fetch("debriefAvailable")
    assert_empty FlightNotification.all

    debrief.update!(status: "published")
    assert_equal [ follower.id, @operator.id ].sort, FlightNotification.pluck(:user_id).sort
    notification = FlightNotification.find_by!(user: follower)
    assert_equal "Debrief available for #{@flight.code}.", notification.title
    assert_equal "/ops/flight/#{@flight.id}", notification.path

    get @path, headers: auth(follower)
    assert_equal true, response.parsed_body.fetch("flights").sole.fetch("debriefAvailable")
    get @path, headers: auth(@operator)
    assert_equal true, response.parsed_body.fetch("flights").sole.fetch("debriefAvailable")

    @campaign.team.delete(follower)
    assert_not FlightOperations::CampaignEvents.new(@campaign).current?(notification)
  end

  test "mobile maintenance signs the aircraft and rejects a stale configuration" do
    engineer = users(:member)
    engineer.update!(role: "operator", first_name: "Field", last_name: "Engineer")
    FlightOperationCrewMember::REQUIREMENTS.fetch("maintenance").each do |code|
      engineer.user_certifications.create!(code:, granted_by: @pilot)
    end
    @campaign.crew_members.create!(role: "maintenance", name: engineer.full_name)
    get @path, headers: auth(engineer)
    wing = response.parsed_body.fetch("wing")
    assert_equal @campaign.aircraft.display_name, wing.fetch("name")
    equipment = Assembly.create!(name: "Pilot equipment", serviceability_state: "serviceable")
    @campaign.aircraft.installations.create!(installable: equipment, installed_at: Time.current)
    submit(engineer, kind: "release", wingRevision: wing.fetch("revision"))
    assert_response :conflict
    assert_empty @campaign.wing_releases
    submit(engineer, kind: "release", wingRevision: @campaign.wing_revision)
    assert_response :success
    assert_equal @campaign.aircraft, @campaign.reload.current_release.aircraft
    assert_nil @campaign.current_release.assembly
  end

  test "the onboard systems engineer reads the campaign and signs nothing" do
    engineer = users(:member)
    engineer.update!(role: "operator", first_name: "Systems", last_name: "Engineer")
    grant = engineer.user_certifications.create!(code: "onboard_systems_engineer", granted_by: @pilot)
    @campaign.crew_members.create!(role: "onboardSystems", name: engineer.full_name)
    get api_app_v1_field_campaigns_path, headers: auth(engineer)
    assert_equal [ @campaign.id ], response.parsed_body["campaigns"].pluck("id")
    get @path, headers: auth(engineer)
    assert_response :success
    assert_equal [ "onboardSystems" ], response.parsed_body["roles"]
    assert_equal engineer.full_name, response.parsed_body["crew"]["onboardSystems"]
    assert_empty response.parsed_body["phases"].flat_map { |phase| phase["items"] }.filter_map { |entry| entry["signer"] }
    submit(engineer, kind: "checks", changes: [ item("flight_1") ])
    assert_response :forbidden
    grant.revoke!(@pilot)
    get @path, headers: auth(engineer)
    assert_response :forbidden
  end

  test "delegation is enforced server side and skips never advance the flight" do
    submit(@operator, kind: "approve")
    assert_response :forbidden
    submit(@pilot, kind: "approve")
    assert_response :success
    assert_equal @pilot.full_name, response.parsed_body["approval"]
    %w[phase_00 phase_0].each do |phase|
      submit(@operator, kind: "checks", changes: [ item(phase) ])
      assert_response :forbidden
    end
    skip = item("flight_2").merge(reason: "Review")
    submit(@operator, kind: "checks", changes: [ skip ])
    assert_response :success
    assert_equal "planned", @flight.reload.operational_status
    submit(@operator, kind: "checks", changes: [ skip ])
    assert_response :success
    assert_equal 1, @campaign.checks.count
    submit(@operator, kind: "checks", changes: [ item("flight_2").merge(previousTime: skip[:time]) ])
    assert_response :success
    assert_equal "in_flight", @flight.reload.operational_status
    assert_equal 2, @campaign.checks.count
    assert_equal @operator, @campaign.checks.in_force.sole.recorded_by
    assert_equal "Field Operator pour Field Pilot", @campaign.checks.in_force.sole.signer_name
    submit(@operator, kind: "checks", changes: [ item("flight_1"), item("flight_3"), item("flight_7") ])
    assert_response :success
    assert_equal "completed", @flight.reload.operational_status
    assert_equal [ "Completed", false, true, "pending" ], response.parsed_body.fetch("flights").sole.values_at("status", "debriefSaved", "debriefRequired", "debriefStatus")
    assert_equal @flight, @campaign.reload.outstanding_debrief
    submit(@pilot, kind: "debrief", flightId: @flight_id, summary: "Done")
    assert_nil @campaign.reload.outstanding_debrief
    assert_response :success
    assert_equal "completed", @flight.reload.operational_status
    assert_equal [ "Completed", true, true, "published" ], response.parsed_body.fetch("flights").sole.values_at("status", "debriefSaved", "debriefRequired", "debriefStatus")
  end

  test "a stale batch cannot overwrite checks or sign for another crew or version" do
    submit(@operator, kind: "checks", changes: [ item("flight_1") ], version: "V0.6")
    assert_response :conflict
    submit(@operator, kind: "checks", changes: [ item("flight_1"), item("flight_3").merge(by: "Someone") ])
    assert_response :conflict
    assert_empty @campaign.checks
    submit(@pilot, kind: "checks", changes: [ item("phase_0").merge(by: @pilot.full_name, day: "2000-01-01") ])
    assert_response :conflict
    submit(@pilot, kind: "checks", changes: [ item("phase_00").merge(by: @pilot.full_name) ])
    assert_response :success
    @campaign.update!(closed_at: Time.current)
    submit(@operator, kind: "checks", changes: [ item("flight_1") ])
    assert_response :forbidden
  end

  test "signers withdraw their own signature and a resent batch changes nothing" do
    signed = item("flight_2")
    submit(@operator, kind: "checks", changes: [ signed ])
    assert response.parsed_body["flights"].sole["marks"].values.sole["mine"]
    assert_equal "in_flight", @flight.reload.operational_status
    removal = signed.merge(time: 1.second.from_now.utc.iso8601(3), previousTime: signed[:time], remove: true)

    get @path, headers: auth(@pilot)
    assert_not response.parsed_body["flights"].sole["marks"].values.sole["mine"]
    submit(@pilot, kind: "checks", changes: [ removal.merge(by: @pilot.full_name) ])
    assert_response :forbidden
    submit(@operator, kind: "checks", changes: [ removal.merge(previousTime: 1.hour.ago.utc.iso8601(3)) ])
    assert_response :conflict
    assert_equal 1, @campaign.checks.in_force.count

    submit(@operator, kind: "checks", changes: [ removal ])
    assert_response :success
    assert_empty response.parsed_body["flights"].sole["marks"]
    assert_equal "planned", @flight.reload.operational_status
    assert_predicate @campaign.checks.sole, :removed_at?

    again = signed.merge(time: 2.seconds.from_now.utc.iso8601(3))
    2.times do
      submit(@operator, kind: "checks", changes: [ signed, removal, again ])
      assert_response :success
    end
    assert_equal 2, @campaign.checks.count
    assert_equal again[:time], @campaign.checks.in_force.sole.signed_at.utc.iso8601(3)
  end

  test "preparing creates a scheduled flight without duplicating a retried request" do
    revision = @campaign.revision
    submit(@operator, kind: "prepare", date: Date.current, time: "10:00", revision:)
    assert_response :success
    assert_equal 2, @campaign.flights.count
    flight = @campaign.flights.order(:id).last
    assert_equal [ @pilot, @operator, @campaign.flight_folder, "planned" ], [ flight.pilot, flight.user, flight.folder, flight.operational_status ]
    assert_not flight.folder.manageable_by?(@operator)
    assert_empty @campaign.team
    assert flight.visible_to?(@operator)
    assert flight.visible_to?(@pilot)
    submit(@operator, kind: "prepare", date: Date.current, time: "10:00", revision:)
    assert_response :conflict
  end

  test "rejects invalid flight references and revoked qualifications on replay" do
    change = item("flight_1")
    submit(@operator, kind: "checks", changes: [ change.merge(flightId: [ @flight_id ]) ])
    assert_response :conflict
    submit(@operator, kind: "checks", changes: [ change.merge(flightId: Flight.maximum(:id) + 1) ])
    assert_response :forbidden
    @operator.user_certifications.find_by!(code: "operator").destroy!
    submit(@operator, kind: "checks", changes: [ change ])
    assert_response :forbidden
    assert_empty @campaign.checks
  end

  test "an offline voice debrief returns the same receipt after a lost response" do
    submit(@operator, kind: "checks", changes: [ item("flight_1"), item("flight_3"), item("flight_7") ])
    assert_response :success
    uuid = SecureRandom.uuid
    params = { kind: "debrief", flightId: @flight_id, submissionId: uuid, version: "V0.7", pilotId: @pilot.id }
    submit(@operator, **params, summary: "Not the pilot")
    assert_response :forbidden
    submit(@pilot, **params, version: "V0.6", summary: "Old")
    assert_response :conflict

    wav = [ "RIFF", 3236, "WAVE", "fmt ", 16, 1, 1, 16_000, 32_000, 2, 16, "data", 3200 ].pack("a4Va4a4VvvVVvva4V") + "\0" * 3200
    file = ->(bytes) { Rack::Test::UploadedFile.new(StringIO.new(bytes), "audio/wav", original_filename: "memo.wav") }
    patch @path, params: params.merge(audio: file.call(wav.chop)), headers: auth(@pilot)
    assert_response :conflict
    assert_difference "FlightDebrief.count", 1 do
      2.times do
        patch @path, params: params.merge(audio: file.call(wav)), headers: auth(@pilot)
        assert_response :success
        assert_equal({ "receipt" => uuid, "flightId" => @flight_id }, response.parsed_body)
      end
    end
    assert_equal wav, @flight.flight_debriefs.sole.audio.download
    submit(@pilot, **params, submissionId: SecureRandom.uuid, summary: "Duplicate")
    assert_response :conflict
  end

  private

  def auth(user)
    { "Authorization" => "Bearer #{AppToken.issue!(user:).token}" }
  end

  def item(phase)
    { phase:, item: @campaign.checklist.phase(phase)["items"].first["id"], by: "Field Operator pour Field Pilot",
      flightId: (@flight_id if phase.start_with?("flight_")), time: Time.current.utc.iso8601(3), day: @campaign.today.iso8601 }
  end

  def submit(user, **data)
    patch @path, params: { version: "V0.7", pilotId: @pilot.id, revision: @campaign.reload.revision }.merge(data), headers: auth(user), as: :json
  end
end
