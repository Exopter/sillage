require "test_helper"
require Rails.root.join("db/seeds/exowing_checklist")

class CampaignTeamFlowTest < ActionDispatch::IntegrationTest
  setup do
    @operator = users(:operator)
    @operator.update!(role: "operator", first_name: "Olga", last_name: "Perez")
    @follower = users(:member)
    @follower.complete_membership_welcome!
    wing = campaign_aircraft
    wing.installations.create!(installable: Assembly.create!(name: "Wing"), installed_at: Time.current)
    version = ChecklistVersion.create!(phases: ExowingChecklist.phases("v07"), version_label: "V0.7", published_at: Time.current)
    values = { aircraft: wing, starts_on: Date.current, ends_on: Date.tomorrow, mothership: "Carrier", location: "Test",
      created_by: @operator, checklist_version: version }
    @campaign = FlightOperation.create!(name: "Followed", **values)
    @other = FlightOperation.create!(name: "Unrelated", **values)
    @flight = @operator.flights.create!(flight_operation: @campaign, status: "preparation", description: "Private note")
  end

  test "the qualified onboard engineer can open only their assigned campaign folder without managing it" do
    engineer = @follower
    engineer.update!(role: "operator")
    certification = engineer.user_certifications.create!(code: "onboard_systems_engineer", granted_by: users(:julien))
    folder = @campaign.flight_folder
    assert_equal folder, @flight.folder
    unfiled = @operator.flights.create!(flight_operation: @campaign, status: "preparation")
    unfiled.update!(folder: nil)
    sign_in_as engineer

    get flights_path(folder: folder.id)
    assert_response :not_found
    assignment = @campaign.crew_members.create!(role: "onboardSystems", name: engineer.full_name)
    assert folder.visible_to?(engineer)
    assert_not folder.manageable_by?(engineer)
    assert_not FlightFolder.contributable_to(engineer).exists?(folder.id)
    assert_empty folder.memberships
    get flight_operation_path(@campaign)
    assert_select "#flights a[aria-label='Open folder'][href=?]", flights_path(folder: folder.id)
    assert_select "#flights a[href=?]", flight_path(@flight)
    get flights_path(folder: folder.id)
    assert_response :success
    assert_select "input[name='entries[]'][value=?]", "flight:#{@flight.id}"
    assert_select "a[href=?]", edit_flight_folder_path(folder), count: 0
    get flight_path(@flight)
    assert_response :success
    get flight_path(unfiled)
    assert_response :not_found
    get flights_path(folder: @other.flight_folder.id)
    assert_response :not_found
    patch flight_folder_path(folder), params: { flight_folder: { visibility: "public" } }
    assert_response :not_found

    assignment.destroy!
    get flights_path(folder: folder.id)
    assert_response :not_found
    @campaign.crew_members.create!(role: "onboardSystems", name: engineer.full_name)
    certification.revoke!(users(:julien))
    get flight_operation_path(@campaign)
    assert_select "#flights a[aria-label='Open folder']", count: 0
    get flight_path(@flight)
    assert_response :not_found
  end

  test "an operator searches by name, saves the team and removes it" do
    sign_in_as @operator
    get team_search_flight_operation_path(@campaign), params: { q: "elias oka" }
    assert_equal [ @follower.id ], response.parsed_body["members"].pluck("id")
    assert_equal "Elias Okafor", response.parsed_body["members"].sole["name"]
    get team_search_flight_operation_path(@campaign), params: { q: "elias", exclude_ids: [ @follower.id ] }
    assert_empty response.parsed_body["members"]

    assert_difference "@campaign.reload.revision", 1 do
      patch team_flight_operation_path(@campaign), params: { member_ids: [ "", @follower.id ] }
    end
    assert_equal [ @follower ], @campaign.reload.team.to_a
    get flight_operation_path(@campaign)
    assert_select ".campaign-team .sillage-avatars [role=img][title='Elias Okafor']", count: 1, text: "EO"
    assert_select "#team-editor [data-member-id='#{@follower.id}']"

    patch team_flight_operation_path(@campaign), params: { member_ids: [ "", 0 ] }
    assert_response :not_found
    assert_equal 1, @campaign.reload.team.count
    patch team_flight_operation_path(@campaign), params: { member_ids: [ "" ] }
    assert_empty @campaign.reload.team
    @campaign.update!(closed_at: Time.current)
    patch team_flight_operation_path(@campaign), params: { member_ids: [ @follower.id ] }
    assert_empty @campaign.reload.team
  end

  test "an adjacent team addition and role assignment produce one named notice" do
    @follower.update!(role: "operator")
    @follower.user_certifications.create!(code: "operator", granted_by: users(:julien))
    sign_in_as @operator

    patch team_flight_operation_path(@campaign), params: { member_ids: [ @follower.id ] }
    notice = FlightNotification.sole
    assert_equal "Olga Perez added you to Followed.", notice.title

    patch crew_flight_operation_path(@campaign), params: { crew: { flightOperator: [ @follower.full_name ] } }
    notices = FlightNotification.where(user: @follower)
    events = FlightOperations::CampaignEvents.new(@campaign)
    assignment = notices.find { |entry| entry.event["added"].present? }
    assert_equal "Olga Perez assigned you the Operator role on Followed.", assignment.title
    assert events.current?(assignment)
    assert_not events.current?(notice)

    assert_no_difference "FlightNotification.count" do
      patch crew_flight_operation_path(@campaign), params: { crew: { flightOperator: [ @follower.full_name ] } }
    end
    patch crew_flight_operation_path(@campaign), params: { crew: { flightOperator: [ "" ] } }
    removed = notices.reload.find { |entry| entry.event["removed"] == [ "flightOperator" ] }
    assert_equal "Olga Perez removed your Operator role on Followed.", removed.title
    assert events.current?(removed)
    assert_not events.current?(assignment)
    assert events.current?(notice)
  end

  test "people cited in a campaign show their photo, or their initials" do
    @follower.avatar.attach(io: file_fixture("feedback.png").open, filename: "elias.png", content_type: "image/png")
    photo = attachment_path(@follower.avatar.attachment)
    @campaign.team << @follower
    @campaign.crew_members.create!(role: "heliPilot", name: "Hugo Martin")
    @campaign.checks.create!(list: "phase_00", day: @campaign.day_for("phase_00"), item_key: @campaign.checklist.phase("phase_00")["items"].first["id"],
      signer_name: "Elias Okafor pour Olga Perez", signed_at: Time.current, recorded_by: @follower)
    sign_in_as @operator

    get flight_operations_path
    assert_select ".flight-operation-card", text: /Followed/ do
      assert_select ".sillage-avatars .sillage-avatar", count: 2
      assert_select ".sillage-avatars .is-unlinked[title='Hugo Martin']", text: "HM"
      assert_select ".sillage-avatars img[src='#{photo}']", count: 1
    end
    get flight_operation_path(@campaign)
    assert_select ".campaign-roster .sillage-person", text: /Hugo Martin/
    assert_select ".flight-operation-signature .sillage-person img[src='#{photo}']", count: 1
    get team_search_flight_operation_path(@campaign), params: { q: "elias" }
    assert_equal({ "initials" => "EO", "tone" => @follower.avatar_tone, "photo" => photo }, response.parsed_body["members"].sole["avatar"])
  end

  test "the team reads its own campaigns only" do
    sign_in_as @follower
    get flight_operations_path
    assert_response :forbidden
    @campaign.team << @follower

    get flight_operations_path
    assert_response :success
    assert_select ".flight-operation-card", count: 1, text: /Followed/
    assert_select ".flight-operation-card-foot", text: /1 flight/
    assert_select "a[href=?]", new_flight_operation_path, count: 0
    get flight_operation_path(@campaign)
    assert_response :success
    assert_select "#flights strong", text: @flight.code
    assert_select "#flights a[href=?]", flight_path(@flight), count: 0
    assert_select "#flights", text: /Private note/, count: 0
    assert_select ".flight-operation form", count: 0
    assert_select ".flight-operation a[href^='/hangar']", count: 0
    [ checklist_flight_operation_path(@campaign, flight_id: @flight.id), procedures_flight_operation_path(@campaign),
      state_flight_operation_path(@campaign, format: :json) ].each do |path|
      get path
      assert_response :success
    end
    get flight_path(@flight)
    assert_response :not_found
    [ flight_operation_path(@other), state_flight_operation_path(@other, format: :json), procedures_flight_operation_path(@other) ].each do |path|
      get path
      assert_response :not_found
    end
  end

  test "the team changes nothing" do
    @campaign.team << @follower
    sign_in_as @follower
    item = @campaign.checklist.phase("phase_00")["items"].first["id"]
    get new_flight_operation_path
    assert_response :forbidden
    get edit_flight_operation_path(@campaign)
    assert_response :forbidden
    get team_search_flight_operation_path(@campaign), params: { q: "olga" }
    assert_response :forbidden
    patch team_flight_operation_path(@campaign), params: { member_ids: [] }
    assert_response :forbidden
    patch crew_flight_operation_path(@campaign), params: { crew: { heliPilot: "Me" } }
    assert_response :forbidden
    patch close_flight_operation_path(@campaign)
    assert_response :forbidden
    post flight_operation_checks_path(@campaign), params: { list: "phase_00", item_key: item, version_id: @campaign.checklist_version_id }
    assert_response :forbidden
    assert_equal [ @follower ], @campaign.reload.team.to_a
    assert_not @campaign.closed?
    assert_empty @campaign.checks
  end
end
