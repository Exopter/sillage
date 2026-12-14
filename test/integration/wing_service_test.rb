require "test_helper"

class WingServiceTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2026, 12, 14, 17)
    @engineer = users(:operator)
    @engineer.update!(role: "operator", first_name: "Olga", last_name: "Perez")
    FlightOperationCrewMember::REQUIREMENTS.fetch("maintenance").each do |code|
      @engineer.user_certifications.create!(code:, granted_by: users(:julien))
    end
    sign_in_as @engineer
    @aircraft = aircraft(:exowing)
    @wing = Assembly.create!(name: "Wing", assembly_type: "Exowing")
    @installation = @aircraft.installations.create!(installable: @wing, installed_at: 1.hour.ago)
    @operation = FlightOperation.create!(name: "Winter", starts_on: Date.current, ends_on: Date.tomorrow,
      location: "Zone", aircraft: @aircraft, mothership: "Carrier")
    @operation.crew_members.create!(role: "maintenance", name: @engineer.full_name)
    @flight = @engineer.flights.create!(flight_operation: @operation, status: "preparation", flown_on: Date.current)
  end

  test "a signed release lasts 24 hours, crosses midnight and cannot be reused after a flight" do
    sign_release
    assert_equal "serviceable", @wing.reload.serviceability_state
    assert @operation.current_release(24.hours.from_now - 1.second)
    assert_nil @operation.current_release(24.hours.from_now)
    travel 10.minutes
    @flight.update!(status: "waiting_for_recording", ended_at: Time.current)
    assert_equal "in_maintenance", @wing.reload.serviceability_state
    assert_nil @operation.current_release
    assert_not @wing.update(serviceability_state: "serviceable")
    get hangar_aircraft_path(@aircraft)
    assert_select ".status-dot", /In maintenance/
    travel 1.minute
    sign_release
    assert_equal "serviceable", @wing.reload.serviceability_state
    assert_equal @engineer, @operation.current_release.recorded_by
    get hangar_assembly_path(@wing)
    assert_select "#wing-service", /#{@flight.code}/
    assert_select "#wing-service", /Released by\s+OP\s*Olga Perez/
    assert_select "#wing-service button", count: 0
    @flight.update!(status: "completed", ended_at: Time.current)
    assert_equal 1, @wing.wing_returns.count
    assert_equal "serviceable", @wing.reload.serviceability_state
  end

  test "a wing is released only once everything on its aircraft is serviceable" do
    system = Assembly.create!(assembly_type: "ExoFDR", fdr_component_type: "SYSTEMS", fdr_functional_configuration: create_fdr_functional_configuration(version: 2))
    seat = Assembly.create!(assembly_type: "ExoFDR", fdr_component_type: "SEAT", fdr_functional_configuration: system.fdr_functional_configuration, parent: system)
    @aircraft.installations.create!(installable: system, installed_at: 2.hours.ago)
    section = Assembly.create!(name: "Seat assembly", assembly_type: "Exowing")
    @aircraft.installations.create!(installable: section, installed_at: 3.hours.ago)
    assert_equal [ system, seat, section ].to_set, @wing.release_blockers.to_set

    get hangar_assembly_path(@wing)
    assert_select "#wing-service button", count: 0
    assert_select "#wing-service a.workspace-list-row", count: 3
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { assembly_id: @wing.id, wing_revision: @wing.cache_key_with_version }
    end
    assert_match seat.serial_number, flash[:alert]
    get flight_operation_path(@operation)
    assert_select "#wing_release small", text: /Not serviceable yet: .+ and 2 more/
    payload = FlightOperations::FieldCampaign.new(@operation, @engineer).snapshot[:wing]
    assert_equal [ 3, false ], [ payload[:blockers].size, payload[:available] ]
    offline = @operation.wing_releases.create!(uid: SecureRandom.uuid, signer_name: "Phone", released_at: Time.current)
    assert_equal "in_preparation", @wing.reload.serviceability_state
    offline.destroy!

    system.update!(serviceability_state: "serviceable")
    seat.update!(serviceability_state: "serviceable")
    assert_not @wing.update(serviceability_state: "serviceable")
    @wing.reload
    patch hangar_assembly_path(section), params: { assembly: { serviceability_state: "serviceable" } }
    assert_equal "serviceable", section.reload.displayed_serviceability
    sign_release
    assert_equal "serviceable", @wing.reload.displayed_serviceability
  end

  test "the first signed ascent check consumes the release and blocks release until landing" do
    sign_release
    travel 5.minutes
    sign_check("flight_1")
    sign_check("flight_2", skipped_reason: "Deferred")
    assert @operation.reload.current_release
    assert_empty @wing.wing_returns

    sign_check("flight_2", index: 1)
    assert_equal "in_flight", @flight.reload.operational_status
    assert_equal "in_maintenance", @wing.reload.serviceability_state
    assert_nil @operation.reload.current_release
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { assembly_id: @wing.id, wing_revision: @wing.cache_key_with_version }
    end
    get hangar_assembly_path(@wing, campaign_id: @operation.id)
    assert_select "#wing-service dd", text: "Wing used · #{@flight.code}"

    travel 1.minute
    sign_check("flight_7")
    assert_equal "landed", @flight.reload.operational_status
    travel 1.minute
    sign_release
    travel 1.minute
    sign_check("flight_7", index: 1)
    @flight.update!(ended_at: Time.current)
    assert_equal "serviceable", @wing.reload.serviceability_state
    assert @operation.reload.current_release
    assert_equal 1, @wing.wing_returns.count
  end

  test "the first Taxi signature returns the wing even without Ascent or a complete checklist" do
    sign_release
    travel 5.minutes
    sign_check("flight_7")
    assert_equal "in_maintenance", @wing.reload.serviceability_state
    assert_nil @operation.reload.current_release
  end

  test "replacement wings do not inherit releases or returns from another installation" do
    sign_release
    @flight.update!(started_at: Time.current)
    travel 1.minute
    @installation.remove!
    replacement = Assembly.create!(name: "Replacement", assembly_type: "Exowing")
    @aircraft.installations.create!(installable: replacement, installed_at: Time.current)
    assert_nil @operation.current_release
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { assembly_id: @wing.id, wing_revision: @wing.reload.cache_key_with_version }
    end
    @flight.update!(ended_at: Time.current)
    assert_equal "in_maintenance", @wing.reload.serviceability_state
    assert_equal "in_preparation", replacement.reload.serviceability_state
  end

  test "a live flight blocks a release and a stale form cannot release a returned wing" do
    sign_release
    revision = @wing.reload.cache_key_with_version
    travel 5.minutes
    @flight.update!(status: "live", started_at: Time.current)
    assert @operation.wing_in_use?
    travel 1.minute
    @flight.update!(ended_at: Time.current, status: "waiting_for_recording")
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { assembly_id: @wing.id, wing_revision: revision }
    end
    assert_equal "in_maintenance", @wing.reload.serviceability_state
    get hangar_assembly_path(@wing, campaign_id: @operation.id)
    assert_select "#wing-service form[data-turbo-confirm]", count: 1
  end

  test "a wing shows serviceable only while its signed release holds" do
    unsigned = { assembly_type: "Exowing", name: "Unsigned", serviceability_state: "serviceable" }
    assert_no_difference "Assembly.count" do
      post hangar_assemblies_path, params: { assembly: unsigned }
    end
    assert_response :unprocessable_entity
    assert_select "#assembly_serviceability_state option[value='serviceable']", count: 0
    assert Assembly.create!(name: "Canopy", assembly_type: "Parachute", serviceability_state: "serviceable")

    # A wing marked serviceable before releases were signed.
    @wing.update_columns(serviceability_state: "serviceable")
    assert_equal "Release required", @wing.serviceability_label
    sign_release
    assert_equal "Serviceable", @wing.reload.serviceability_label
    travel 24.hours
    get hangar_assembly_path(@wing)
    assert_select "dd", "Release required"
    assert_select "#wing-service .status-dot", /Release required/
    get hangar_assemblies_path(state: "serviceable")
    assert_select "strong", text: @wing.name, count: 0
    get hangar_assemblies_path(state: "release_required")
    assert_response :success
    assert_match @wing.name, response.body
    assert @wing.update(notes: "Still editable")
  end

  test "quarantine survives a flight end and blocks signature" do
    @wing.update!(serviceability_state: "quarantined")
    @flight.update!(ended_at: Time.current)
    assert_equal "quarantined", @wing.reload.serviceability_state
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { assembly_id: @wing.id, wing_revision: @wing.cache_key_with_version }
    end
  end

  private

  def sign_check(list, index: 0, skipped_reason: nil)
    item = @operation.checklist.phase(list)["items"].fetch(index)
    @operation.checks.create!(flight: @flight, list:, day: Date.current, item_key: item["id"],
      signer_name: "Pilot", signed_at: Time.current, skipped_reason:)
  end

  def sign_release
    assert_difference "WingRelease.count", 1 do
      post release_flight_operation_path(@operation), params: { assembly_id: @wing.id, wing_revision: @wing.reload.cache_key_with_version }
    end
    assert_redirected_to flight_operation_path(@operation)
  end
end
