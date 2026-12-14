require "test_helper"

class Api::App::V1::FlightOperationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:operator)
    @user.update!(role: "operator", first_name: "Olga", last_name: "Perez")
    engineer = users(:member)
    engineer.update!(role: "operator")
    %w[operator test_pilot].each { |code| @user.user_certifications.create!(code:, granted_by: users(:julien)) }
    %w[exowing_engineer exowing_verificator].each do |code|
      engineer.user_certifications.create!(code:, granted_by: users(:julien))
    end
    @token = AppToken.issue!(user: @user).token
    @aircraft = Aircraft.create!(registration: "F-TEST", name: "Test helicopter")
    @aircraft.installations.create!(installable: Assembly.create!(name: "Wing", assembly_type: "Exowing", serviceability_state: "serviceable"), installed_at: Time.current)
    @operation = FlightOperation.create!(name: "First flights", starts_on: "2026-12-14", ends_on: "2026-12-18", location: "Drop zone", mothership: "Carrier", aircraft: @aircraft)
    @start = Time.zone.local(2026, 12, 14, 9).to_i * 1000
  end

  test "requires a token and operations access" do
    get api_app_v1_flight_operations_path
    assert_response :unauthorized

    @user.update!(role: "user")
    get api_app_v1_flight_operations_path, headers: headers
    assert_response :forbidden
  end

  test "lists open operations only" do
    FlightOperation.create!(name: "Done", starts_on: "2026-11-01", ends_on: "2026-11-02", location: "There", aircraft: @aircraft, mothership: "Carrier", closed_at: Time.current)
    get api_app_v1_flight_operations_path, headers: headers
    assert_equal [ "First flights" ], response.parsed_body["operations"].pluck("name")
  end

  test "answers nothing new for a known revision" do
    get api_app_v1_flight_operation_path(@operation), params: { after: 0 }, headers: headers
    assert_response :no_content
  end

  test "an operator cannot upload a new checklist approval for another pilot" do
    pilot = users(:member)
    pilot.user_certifications.create!(code: "test_pilot", granted_by: users(:julien))
    log = empty_log.merge("crew" => { "pilot" => pilot.full_name, "flightOperator" => @user.full_name },
      "approvals" => full_log.fetch("approvals"))
    write(log, base: 0)
    assert_response :unprocessable_entity
    log["approvals"].first["by"] = pilot.full_name
    write(log, base: 0)
    assert_response :unprocessable_entity
    assert_empty @operation.procedure_approvals
    @token = AppToken.issue!(user: pilot).token
    write(log, base: 0)
    assert_response :success
    assert_equal pilot, @operation.reload.approval_of("Check-list").recorded_by
  end

  test "a new flight syncs without emergency procedures or their approval" do
    log = full_log
    flight = log["flights"].first
    flight.delete("emergencyVersion")
    flight["actions"].reject! { |action| action.dig("kind", "type") == "emergency" }
    write(log, base: 0)
    assert_response :success
    assert_equal log, response.parsed_body["log"]
    assert_equal [ "Check-list" ], @operation.documents.keys
  end

  test "a log comes back exactly as it was written" do
    log = full_log
    write(log, base: 0)
    assert_response :success
    assert_equal log, response.parsed_body["log"]
    assert_equal 1, response.parsed_body["revision"]

    assert_no_difference -> { TestFlightAction.count + FlightOperationCheck.count + WingRelease.count } do
      write(log, base: 1)
    end
    assert_equal 1, response.parsed_body["revision"], "an unchanged log is not a new revision"
  end

  test "a single-slot log shows its operator and cannot overwrite the other assignments" do
    other = users(:member)
    other.user_certifications.create!(code: "operator", granted_by: users(:julien))
    names = [ other.full_name, @user.full_name ]
    @operation.replace_operators!(names)
    get api_app_v1_flight_operation_path(@operation), headers: headers
    log = response.parsed_body.fetch("log")
    assert_equal @user.full_name, log["crew"]["flightOperator"]
    write(log, base: 0)
    assert_response :success
    assert_equal 0, response.parsed_body["revision"]
    log["crew"].delete("flightOperator")
    write(log, base: 0)
    assert_response :conflict
    assert_equal names, @operation.reload.crew_by_role.fetch("flightOperator").map(&:name)
  end

  test "a log neither carries nor erases the onboard systems engineer" do
    @user.user_certifications.create!(code: "onboard_systems_engineer", granted_by: users(:julien))
    @operation.crew_members.create!(role: "onboardSystems", name: @user.full_name)
    write(full_log, base: 0)
    assert_response :success
    assert_not response.parsed_body["log"]["crew"].key?("onboardSystems")
    assert_equal @user, @operation.reload.qualified_member("onboardSystems").user
  end

  test "a write on an old revision changes nothing and returns the current log" do
    write(full_log, base: 0)
    write(empty_log, base: 0)
    assert_response :conflict
    assert_equal full_log, response.parsed_body["log"]
    assert_equal 1, @operation.reload.test_flights.count
  end

  test "a flight becomes a Sillage flight that waits for its recording" do
    write(full_log, base: 0)
    flight = @operation.test_flights.sole.flight
    assert_equal "preparation", flight.status
    assert_equal [ @aircraft, @user, "Drop zone", "team", Date.new(2026, 12, 14) ], [ flight.aircraft, flight.pilot, flight.location, flight.visibility, flight.flown_on ]

    log = full_log
    log["flights"][0]["actions"] += ended_actions
    write(log, base: 1)
    assert_response :success
    assert_equal "waiting_for_recording", flight.reload.status
    assert_equal Time.zone.at(@start / 1000 + 900), flight.ended_at
    assert_equal "completed", @operation.reload.test_flights.sole.tap { |item| item.actions.create!(uid: "stop", kind: "stopped", reason: "Wind", signer_name: "Olga", occurred_at: Time.zone.at(@start / 1000 + 1)) }.then { |item| item.reload.sync_flight!(@user); item.flight.status }
  end

  test "data already received on the flight is left alone" do
    write(full_log, base: 0)
    flight = @operation.test_flights.sole.flight
    flight.update!(status: "analysed")
    log = full_log
    log["flights"][0]["actions"] += ended_actions
    write(log, base: 1)
    assert_equal "analysed", flight.reload.status
  end

  test "deleting the Sillage flight keeps the operational record" do
    write(full_log, base: 0)
    record = @operation.test_flights.sole
    record.flight.destroy!
    assert_nil record.reload.flight_id
  end

  test "a signature taken back stays on record" do
    write(full_log, base: 0)
    write(full_log.merge("phase00" => {}), base: 1)
    assert_empty response.parsed_body.dig("log", "phase00")
    assert_equal 1, @operation.checks.where(list: "phase_00").where.not(removed_at: nil).count
  end

  test "two flights started offline with the same number both stay" do
    write(full_log, base: 0)
    other = full_log
    other["flights"] << other["flights"][0].deep_dup.merge("id" => "flight-2", "startedAt" => @start + 60_000)
    write(other, base: 1)
    assert_equal [ 1, 2 ], response.parsed_body.dig("log", "flights").pluck("number")
  end

  test "rehearsals are never stored" do
    log = full_log
    log["flights"][0]["isRehearsal"] = true
    write(log, base: 0)
    assert_empty @operation.reload.test_flights
  end

  test "a log with one wrong part writes nothing" do
    broken = [
      ->(log) { log["flights"][0]["actions"][0]["kind"]["block"] = "9.nowhere" },
      ->(log) { log["flights"][0]["actions"][0]["at"] = "noon" },
      ->(log) { log["phase0"] = { "someday" => {} } },
      ->(log) { log["plannedItems"] = [ 99_999 ] },
      ->(log) { log["format"] = 2 },
      ->(log) { log.delete("releases") },
      ->(log) { log["approvals"] = "none" }
    ]
    broken.each do |damage|
      log = full_log.tap(&damage)
      write(log, base: 0)
      assert_response :unprocessable_entity
      assert_equal 0, @operation.reload.revision
      assert_empty @operation.crew_members.reload
    end
  end

  test "a late draft never reopens a saved debrief" do
    log = full_log
    log["flights"][0]["debrief"] = debrief.merge("savedAt" => @start + 1_000_000)
    write(log, base: 0)
    late = log.deep_dup
    late["flights"][0]["debrief"] = debrief.merge("feeling" => "Changed")
    write(late, base: 1)
    assert_equal "Good", response.parsed_body.dig("log", "flights", 0, "debrief", "feeling")
    assert response.parsed_body.dig("log", "flights", 0, "debrief", "savedAt")
  end

  test "sync validates the assigned signer even when another account uploads the log" do
    forged = full_log
    forged["releases"].first["by"] = @user.full_name
    write(forged, base: 0)
    assert_response :unprocessable_entity
    assert_empty @operation.reload.crew_members
    write(full_log, base: 0)
    assert_response :success
    users(:member).active_certifications.find_by!(code: "exowing_verificator").revoke!(users(:julien))
    write(full_log, base: 1)
    assert_response :success
    fresh = full_log
    fresh["releases"].first["id"] = "release-2"
    write(fresh, base: 1)
    assert_response :unprocessable_entity
    assert_equal 1, @operation.reload.wing_releases.count
  end

  test "a closed operation refuses new records" do
    @operation.update!(closed_at: Time.current)
    write(full_log, base: 0)
    assert_response :unprocessable_entity
    assert_equal "operation_closed", response.parsed_body["error"]
  end

  private

  def headers
    { "Authorization" => "Bearer #{@token}" }
  end

  def write(log, base:)
    patch api_app_v1_flight_operation_path(@operation), params: { base_revision: base, log: }, headers: headers, as: :json
  end

  def empty_log
    { "format" => 1, "crew" => {}, "pilotSeatSetting" => "", "approvals" => [], "phase00" => {}, "phase0" => {}, "equipment" => {},
      "releases" => [], "plannedItems" => [], "flights" => [] }
  end

  def debrief
    { "dropAltitude" => "", "exitQuality" => "Clean", "feeling" => "Good", "findings" => "", "results" => { "1" => "ok" }, "by" => "Olga Perez" }
  end

  def full_log
    document = FlightProcedures::DOCUMENTS["Check-list"]
    {
      "format" => 1, "crew" => { "flightOperator" => "Olga Perez", "maintenance" => "Elias Okafor", "pilot" => "Olga Perez" }, "pilotSeatSetting" => "3",
      "approvals" => [ { "document" => "Check-list", "version" => document[:version], "editedAt" => document[:edited_on], "by" => "Olga Perez", "at" => @start - 5_123 } ],
      "phase00" => { "00.notam" => { "by" => "Olga Perez", "at" => @start - 4_001, "note" => "NOTAM 12" } },
      "phase0" => { "2026-12-14" => { "0.crew" => { "by" => "Olga Perez", "at" => @start - 3_000, "skippedReason" => "Alone" } } },
      "equipment" => { "2026-12-14" => {} }.compact_blank,
      "releases" => [ { "id" => "release-1", "by" => "Elias Okafor", "at" => @start - 2_000, "seatSetting" => "3", "remarks" => "" } ],
      "plannedItems" => [ 2, 3 ],
      "flights" => [ {
        "id" => "flight-1", "number" => 1, "isRehearsal" => false, "startedAt" => @start, "crew" => { "pilot" => "Olga Perez" },
        "checklistVersion" => "V0.5", "emergencyVersion" => "V0.9", "testItems" => [ 1 ], "seatSetting" => "3",
        "actions" => [
          { "id" => "a1", "at" => @start + 1_234, "by" => "Elias Okafor", "kind" => { "type" => "checked", "block" => "1.initial-conditions" } },
          { "id" => "a2", "at" => @start + 2_000, "by" => "Olga Perez", "kind" => { "type" => "emergency", "code" => "1A" }, "undoneAt" => @start + 3_000 }
        ],
        "debrief" => debrief
      } ]
    }
  end

  # The jump is cancelled, then every block of phase 7 is signed.
  def ended_actions
    [ { "id" => "b0", "at" => @start + 600_000, "by" => "Olga Perez", "kind" => { "type" => "jumpCancelled" } } ] +
      FlightProcedures::PHASES[7]["blocks"].map.with_index do |block, index|
        { "id" => "b#{index + 1}", "at" => @start + 900_000, "by" => "Olga Perez", "kind" => { "type" => "validated", "block" => block["id"] } }
      end
  end
end
