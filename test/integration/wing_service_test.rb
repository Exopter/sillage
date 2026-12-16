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
    @aircraft = campaign_aircraft
    @wing = Assembly.create!(name: "Wing", serviceability_state: "serviceable")
    @installation = @aircraft.installations.create!(installable: @wing, installed_at: 1.hour.ago)
    @operation = FlightOperation.create!(name: "Winter", starts_on: Date.current, ends_on: Date.tomorrow,
      location: "Zone", aircraft: @aircraft, mothership: "Carrier")
    @operation.crew_members.create!(role: "maintenance", name: @engineer.full_name)
    assign_campaign_pilot(@operation)
    @flight = @engineer.flights.create!(flown_at: "09:30", flight_operation: @operation, status: "preparation", flown_on: Date.current)
  end

  test "Hangar registers a fleet type before any assembly is installed" do
    post hangar_aircraft_index_path, params: { aircraft: { registration: "MANTA-2", name: "Prototype", aircraft_type: "Exowing" } }
    aircraft = Aircraft.find_by!(registration: "MANTA-2")
    assert_redirected_to hangar_aircraft_path(aircraft)
    assert_predicate aircraft, :exowing?
    get edit_hangar_aircraft_path(aircraft)
    assert_select "#aircraft_aircraft_type option[selected]", "Exowing"
    assert_not aircraft.releasable?
  end

  test "fleet identity survives removal of every assembly without allowing an empty release" do
    @installation.remove!
    assert_equal @aircraft, @operation.reload.wing
    assert_includes Aircraft.with_exowing, @aircraft
    assert_not @aircraft.releasable?
    assert_not @aircraft.update(aircraft_type: "Other")
    get hangar_aircraft_path(@aircraft.reload)
    assert_select "#wing-service", count: 1
    assert_select "#wing-service button", count: 0
  end

  test "a signed release lasts 24 hours, crosses midnight and cannot be reused after a flight" do
    sign_release
    assert_equal "serviceable", @aircraft.displayed_serviceability
    assert @operation.current_release(24.hours.from_now - 1.second)
    assert_nil @operation.current_release(24.hours.from_now)
    travel 10.minutes
    @flight.update!(status: "waiting_for_recording", ended_at: Time.current)
    assert_equal "in_maintenance", @aircraft.displayed_serviceability
    assert_nil @operation.current_release
    assert_equal "serviceable", @wing.reload.serviceability_state
    get hangar_aircraft_path(@aircraft)
    assert_select ".status-dot", /In maintenance/
    travel 1.minute
    sign_release
    assert_equal "serviceable", @aircraft.displayed_serviceability
    assert_equal @engineer, @operation.current_release.recorded_by
    get hangar_aircraft_path(@aircraft)
    assert_select "#wing-service", /#{@flight.code}/
    assert_select "#wing-service", /Released by\s+OP\s*Olga Perez/
    assert_select "#wing-service button", count: 0
    @flight.update!(status: "completed", ended_at: Time.current)
    assert_equal 1, @aircraft.wing_returns.count
    assert_equal "serviceable", @aircraft.displayed_serviceability
  end

  test "a wing is released only once everything on its aircraft is serviceable" do
    system = Assembly.create!(fdr_component_type: "SYSTEMS", fdr_functional_configuration: create_fdr_functional_configuration(version: 2))
    seat = Assembly.create!(fdr_component_type: "SEAT", fdr_functional_configuration: system.fdr_functional_configuration, parent: system)
    @aircraft.installations.create!(installable: system, installed_at: 2.hours.ago)
    section = Assembly.create!(name: "Seat assembly")
    @aircraft.installations.create!(installable: section, installed_at: 3.hours.ago)
    assert_equal [ system, seat, section ].to_set, @aircraft.release_blockers.to_set

    get hangar_aircraft_path(@aircraft)
    assert_select "#wing-service button", count: 0
    assert_select "#wing-service a.workspace-list-row", count: 3
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { aircraft_id: @aircraft.id, wing_revision: @operation.wing_revision }
    end
    assert_match seat.serial_number, flash[:alert]
    get flight_operation_path(@operation)
    assert_select "#wing_release small", text: /Not serviceable yet: .+ and 2 more/
    payload = FlightOperations::FieldCampaign.new(@operation, @engineer).snapshot[:wing]
    assert_equal [ 3, false ], [ payload[:blockers].size, payload[:available] ]
    offline = @operation.wing_releases.create!(uid: SecureRandom.uuid, signer_name: "Phone", released_at: Time.current)
    assert_equal "in_maintenance", @aircraft.displayed_serviceability
    offline.destroy!

    system.update!(serviceability_state: "serviceable")
    seat.update!(serviceability_state: "serviceable")
    assert_equal "serviceable", @wing.reload.serviceability_state
    patch hangar_assembly_path(section), params: { assembly: { serviceability_state: "serviceable" } }
    assert_equal "serviceable", section.reload.displayed_serviceability
    sign_release
    assert_equal "serviceable", @aircraft.displayed_serviceability
  end

  test "the first signed ascent check consumes the release and blocks release until landing" do
    sign_release
    travel 5.minutes
    sign_check("flight_1")
    sign_check("flight_2", skipped_reason: "Deferred")
    assert @operation.reload.current_release
    assert_empty @aircraft.wing_returns

    sign_check("flight_2", index: 1)
    assert_equal "in_flight", @flight.reload.operational_status
    assert_equal "in_maintenance", @aircraft.displayed_serviceability
    assert_nil @operation.reload.current_release
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { aircraft_id: @aircraft.id, wing_revision: @operation.wing_revision }
    end
    get hangar_aircraft_path(@aircraft, campaign_id: @operation.id)
    assert_select "#wing-service dd", text: "Wing used · #{@flight.code}"

    travel 1.minute
    sign_check("flight_7")
    assert_equal "completed", @flight.reload.operational_status
    travel 1.minute
    sign_release
    travel 1.minute
    sign_check("flight_7", index: 1)
    @flight.update!(ended_at: Time.current)
    assert_equal "serviceable", @aircraft.displayed_serviceability
    assert @operation.reload.current_release
    assert_equal 1, @aircraft.wing_returns.count
  end

  test "the first Taxi signature returns the wing even without Ascent or a complete checklist" do
    sign_release
    travel 5.minutes
    sign_check("flight_7")
    assert_equal "in_maintenance", @aircraft.displayed_serviceability
    assert_nil @operation.reload.current_release
  end

  test "replacement invalidates the release and the return stays with the aircraft" do
    sign_release
    @flight.update!(started_at: Time.current)
    travel 1.minute
    @installation.remove!
    replacement = Assembly.create!(name: "Replacement")
    @aircraft.installations.create!(installable: replacement, installed_at: Time.current)
    assert_nil @operation.current_release
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { aircraft_id: @aircraft.id, wing_revision: @operation.wing_revision }
    end
    @flight.update!(ended_at: Time.current)
    assert_equal "in_maintenance", @aircraft.displayed_serviceability
    assert_equal "in_preparation", replacement.reload.serviceability_state
  end

  test "a live flight blocks a release and a stale form cannot release a returned wing" do
    sign_release
    revision = @operation.wing_revision
    travel 5.minutes
    @flight.update!(status: "live", started_at: Time.current)
    assert @operation.wing_in_use?
    travel 1.minute
    @flight.update!(ended_at: Time.current, status: "waiting_for_recording")
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { aircraft_id: @aircraft.id, wing_revision: revision }
    end
    assert_equal "in_maintenance", @aircraft.displayed_serviceability
    get hangar_aircraft_path(@aircraft, campaign_id: @operation.id)
    assert_select "#wing-service form[data-turbo-confirm]", count: 1
  end

  test "only the fleet carries the signed release, even with multiple Exowing assemblies" do
    canopy = Assembly.create!(name: "Pilot equipment", serviceability_state: "serviceable")
    @aircraft.installations.create!(installable: canopy, installed_at: Time.current)
    sign_release
    assert_equal @aircraft, @operation.current_release.aircraft
    assert_nil @operation.current_release.assembly
    get hangar_assembly_path(canopy)
    assert_select "#wing-service", count: 0
    travel 24.hours
    get hangar_aircraft_path(@aircraft)
    assert_select "#wing-service .status-dot", /Release required/
    assert_equal "serviceable", canopy.reload.serviceability_state
  end

  test "adding serviceable equipment invalidates the signature and stale release forms" do
    sign_release
    revision = @operation.wing_revision
    travel 1.minute
    canopy = Assembly.create!(name: "Pilot equipment", serviceability_state: "serviceable")
    @aircraft.installations.create!(installable: canopy, installed_at: Time.current)
    assert_nil @operation.current_release
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { aircraft_id: @aircraft.id, wing_revision: revision }
    end
    sign_release
    canopy.update!(serviceability_state: "quarantined")
    assert_nil @operation.current_release
    assert_equal [ canopy ], @aircraft.release_blockers
  end

  test "quarantine survives a flight end and blocks signature" do
    @wing.update!(serviceability_state: "quarantined")
    @flight.update!(ended_at: Time.current)
    assert_equal "quarantined", @wing.reload.serviceability_state
    assert_no_difference "WingRelease.count" do
      post release_flight_operation_path(@operation), params: { aircraft_id: @aircraft.id, wing_revision: @operation.wing_revision }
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
      post release_flight_operation_path(@operation), params: { aircraft_id: @aircraft.id, wing_revision: @operation.wing_revision }
    end
    assert_redirected_to flight_operation_path(@operation)
  end
end
