require "test_helper"

class FlightOperationsFlowTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2026, 12, 14, 8)
    @user = users(:operator)
    @user.update!(role: "operator", first_name: "Olga", last_name: "Perez")
    @wing = aircraft(:exowing)
    @wing.installations.create!(installable: Assembly.create!(name: "Wing", assembly_type: "Exowing"), installed_at: Time.current)
    sign_in_as @user
  end

  test "an operation is prepared from the web until the flight is ready" do
    post flight_operations_path, params: { flight_operation: { name: "First flights", starts_on: "2026-12-14", ends_on: "2026-12-18", location: "Drop zone", aircraft_id: @wing.id, mothership: "Carrier", time_zone: "Europe/Paris" } }
    operation = FlightOperation.sole
    assert_redirected_to flight_operation_path(operation)
    assert_equal %w[crew procedures phase_00 phase_0 wing_release], operation.gates

    patch crew_flight_operation_path(operation), params: { crew: { chiefPilot: "Olga Perez", pilot: "Ann", flightOperator: "Bob", rigger: "Cleo", maintenance: "Dan", heliPilot: "" }, pilot_seat_setting: "3" }
    assert_equal @user, operation.crew_members.find_by(role: "chiefPilot").user
    assert_nil operation.crew_members.find_by(role: "pilot").user
    assert_equal 5, operation.crew_members.count
    FlightProcedures::DOCUMENTS.each_key { |document| post approve_flight_operation_path(operation), params: { document: } }
    %w[phase_00 phase_0].each do |list|
      FlightProcedures::LISTS[list].each { |item| post flight_operation_checks_path(operation), params: { list:, day: ("2026-12-14" if list == "phase_0"), item_key: item["id"], note: "Seen" } }
    end
    post release_flight_operation_path(operation), params: { seat_setting: "4", remarks: "" }

    operation = FlightOperation.find(operation.id)
    assert_empty operation.gates
    assert operation.seat_mismatch?
    get flight_operation_path(operation)
    assert_response :success
    assert_select ".flight-operation-next h2", "Ready for F1"
    assert_select ".flight-operation-notice", /Seat settings differ/
  end

  test "only the chief pilot approves the procedures" do
    operation = create_operation
    operation.crew_members.create!(role: "chiefPilot", name: "Somebody Else")
    post approve_flight_operation_path(operation), params: { document: "Check-list" }
    assert_empty operation.procedure_approvals
  end

  test "a signature can be taken back and signed again" do
    operation = create_operation
    operation.crew_members.create!(role: "chiefPilot", name: @user.full_name)
    2.times { post flight_operation_checks_path(operation), params: { list: "phase_00", item_key: "00.notam" } }
    check = operation.checks.sole
    delete flight_operation_check_path(operation, check)
    assert check.reload.removed_at
    post flight_operation_checks_path(operation), params: { list: "phase_00", item_key: "00.notam" }
    assert_equal 1, operation.checks.in_force.count
  end

  test "a release is used up by one flight and by the end of the day" do
    operation = create_operation
    operation.wing_releases.create!(uid: "r", signer_name: "Dan", released_at: Time.current)
    assert FlightOperation.find(operation.id).current_release
    travel 1.day
    assert_nil FlightOperation.find(operation.id).current_release
    travel(-1.day)
    create_flight(operation, started_at: 1.hour.from_now)
    assert_nil FlightOperation.find(operation.id).current_release
  end

  test "the flight is followed, then debriefed once complete" do
    operation = create_operation
    flight = create_flight(operation, items: [ 1 ])
    path = flight_operation_test_flight_path(operation, flight)
    get path
    assert_response :success
    assert_select ".flight-operation-next h2", "Initial conditions"
    assert_select "#debrief form", count: 0
    patch path, params: { test_flight: { feeling: "Too early" } }
    assert_nil flight.reload.feeling

    flight.actions.create!(uid: "1", kind: "reached", phase: 4, signer_name: "Bob", occurred_at: 1.minute.from_now)
    flight.actions.create!(uid: "2", kind: "reached", phase: 7, signer_name: "Bob", occurred_at: 2.minutes.from_now)
    FlightProcedures::PHASES[7]["blocks"].each { |block| flight.actions.create!(uid: block["id"], kind: "validated", block: block["id"], signer_name: "Bob", occurred_at: 3.minutes.from_now) }
    assert flight.reload.state.ended?

    patch path, params: { test_flight: { feeling: "Good", exit_quality: "Clean" }, finish: 1 }
    assert_not flight.reload.debriefed?, "a test item has no result yet"
    assert_equal "Good", flight.feeling
    patch path, params: { test_flight: { feeling: "Good", exit_quality: "Clean" }, results: { "1" => "ok", "2" => "ok" }, finish: 1 }
    assert flight.reload.debriefed?
    assert_equal [ [ 1, "ok" ] ], flight.results.pluck(:item, :result)
    get path
    assert_select "#debrief form", count: 0
  end

  test "an action signed twice by two phones counts once" do
    flight = create_flight(create_operation)
    FlightProcedures::PHASES[1]["blocks"].each_with_index do |block, index|
      2.times { |copy| flight.actions.create!(uid: "#{index}-#{copy}", kind: "validated", block: block["id"], signer_name: "P#{copy}", occurred_at: (index * 2 + copy + 1).minutes.from_now) }
    end
    state = flight.reload.state
    assert_equal 2, state.phase
    assert_equal %w[P0], state.blocks.values.map(&:signer_name).uniq
  end

  test "pilots without operations access do not see operations" do
    @user.update!(role: "user")
    get flight_operations_path
    assert_response :forbidden
    get checklist_configuration_path
    assert_response :forbidden
    get flights_path
    assert_select ".sillage-room-nav a", text: "Ops", count: 0
  end

  test "procedures, editing, planning, state and closing" do
    operation = create_operation
    get procedures_flight_operation_path(operation)
    assert_select ".flight-operation-emergency", count: FlightProcedures::EMERGENCIES.size
    [ flight_operations_path, new_flight_operation_path, edit_flight_operation_path(operation) ].each { |path| get path; assert_response :success }
    patch plan_flight_operation_path(operation), params: { items: [ "", "2", "1", "999" ] }
    assert_equal [ 1, 2 ], operation.reload.planned_items
    get state_flight_operation_path(operation, format: :json)
    assert_equal({ "revision" => 1, "day" => "2026-12-14" }, response.parsed_body)
    patch close_flight_operation_path(operation)
    patch plan_flight_operation_path(operation), params: { items: [ "3" ] }
    assert_equal [ 1, 2 ], operation.reload.planned_items
    patch reopen_flight_operation_path(operation)
    assert_not operation.reload.closed?
  end

  test "the operation controls Exowing flights" do
    operation = create_operation
    assert_not operation.update(aircraft: aircraft(:pilatus))
    assert_not operation.reload.update(mothership: "")
    assert_not @user.flights.new(aircraft: @wing, status: "preparation").valid?
    get new_flight_path(intent: "prepare", flight_operation_id: operation.id)
    assert_select "select[name='flight[flight_operation_id]'] option[selected][value=?]", operation.id
    post flights_path, params: { intent: "prepare", flight: { flight_operation_id: operation.id, aircraft_id: aircraft(:pilatus).id, location: "Elsewhere", flown_on: "2026-12-15" } }
    flight = operation.reload.flights.sole
    get flight_operations_path
    assert_select ".flight-operation-card-foot", /1 flight/
    assert_equal @wing, flight.aircraft
    assert_equal "Drop zone", flight.location
    assert_not flight.update(flown_on: "2026-12-19")
    assert_not flight.reload.update(flight_operation: nil, aircraft: nil)
    assert_not operation.update(ends_on: "2026-12-14")
    assert_not operation.reload.update(location: "Elsewhere")
    operation.reload.update!(closed_at: Time.current)
    assert_not @user.flights.new(flight_operation: operation, status: "preparation").valid?
  end

  test "only the owner can confirm a supervised value in a new revision" do
    old = create_operation
    get checklist_configuration_path
    assert_response :success
    patch checklist_configuration_path, params: { revision: "", phase: "phase_00", item: "new", title: "Verify carrier",
      mode: "supervised", source: "mothership", owner: "chiefPilot", position: 1 }
    assert_response :redirect
    operation = create_operation
    item = operation.checklist.phase("phase_00")["items"].first
    get procedures_flight_operation_path(operation)
    assert_includes response.body, "Verify carrier"
    assert_equal "Verify carrier", item["title"]
    assert_not_equal item, old.reload.checklist.phase("phase_00")["items"].first
    values = { list: "phase_00", item_key: item["id"], note: "Carrier" }
    post flight_operation_checks_path(operation), params: values
    assert_response :forbidden
    operation.crew_members.create!(role: "chiefPilot", name: @user.full_name)
    get flight_operation_path(operation)
    assert_select "input[readonly][value='Carrier']"
    post flight_operation_checks_path(operation), params: values.merge(note: "Fake")
    assert_empty operation.checks
    post flight_operation_checks_path(operation), params: values
    assert_equal "Carrier", operation.checks.reload.sole.note
    assert_equal @user, operation.checks.sole.recorded_by
    patch checklist_configuration_path, params: { revision: "", phase: "new", number: "8", name: "Return" }
    assert_equal 1, ChecklistVersion.count
  end

  test "custom phases and signatures are scoped to one flight" do
    patch checklist_configuration_path, params: { revision: "", phase: "new", number: "8", name: "Return" }
    phase = ChecklistVersion.last.phases.last
    patch checklist_configuration_path, params: { revision: ChecklistVersion.last.id, phase: phase["key"], item: "new",
      title: "Return log", mode: "manual", owner: "pilot", position: 1 }
    operation = create_operation
    operation.crew_members.create!(role: "pilot", name: @user.full_name)
    flights = Array.new(2) { @user.flights.create!(flight_operation: operation, status: "preparation") }
    get checklist_flight_operation_path(operation, flight_id: flights.first.id)
    assert_response :success
    assert_includes response.body, "Phase 8 · Return"
    item = operation.checklist.phase(phase["key"])["items"].first
    post flight_operation_checks_path(operation), params: { flight_id: flights.first.id, list: phase["key"], item_key: item["id"] }
    assert_equal 1, operation.reload.checks_for(phase["key"], flight: flights.first).size
    assert_empty operation.checks_for(phase["key"], flight: flights.last)
  end

  private

  def create_operation
    FlightOperation.create!(name: "First flights", starts_on: "2026-12-14", ends_on: "2026-12-18", location: "Drop zone", aircraft: @wing, mothership: "Carrier")
  end

  def create_flight(operation, **attributes)
    operation.test_flights.create!(uid: "f", number: 1, started_at: Time.current, checklist_version: "V0.5", emergency_version: "V0.9", crew: { "pilot" => "Ann" }, **attributes)
  end
end
