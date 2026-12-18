require "test_helper"

class FlightOperationsFlowTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2026, 12, 14, 8)
    @user = users(:operator)
    @user.update!(role: "operator", first_name: "Olga", last_name: "Perez")
    UserCertification::CATALOG.each_key { |code| @user.user_certifications.create!(code:, granted_by: users(:julien)) }
    @wing = campaign_aircraft
    @wing.installations.create!(installable: Assembly.create!(name: "Wing", serviceability_state: "serviceable"), installed_at: Time.current)
    sign_in_as @user
  end

  test "admin can adopt the latest release without rewriting completed flights or reusing signatures" do
    load Rails.root.join("db/seeds/exowing_v06_fr.rb")
    campaign = create_operation
    old = campaign.checklist
    campaign.crew_members.create!(role: "pilot", name: @user.full_name)
    post approve_flight_operation_path(campaign), params: { document: "Check-list", version_id: old.id }
    assert campaign.reload.approval_of("Check-list")
    past = @user.flights.create!(flight_operation: campaign, status: "completed", flown_on: Date.current, flown_at: "09:30")
    prepared = @user.flights.create!(flight_operation: campaign, status: "preparation", flown_on: Date.current, flown_at: "10:30")
    checks = [ nil, prepared, past ].map do |flight|
      list = flight ? "flight_1" : "phase_00"
      campaign.checks.create!(flight:, list:, item_key: old.phase(list)["items"].first["id"], day: (Date.current if flight),
        recorded_by: @user, signer_name: @user.full_name, signed_at: Time.current)
    end
    load Rails.root.join("db/seeds/exowing_v07_fr.rb")
    latest = ChecklistVersion.drafts.sole
    path = update_checklist_flight_operation_path(campaign)
    values = { version_id: latest.id, revision: campaign.revision }
    patch path, params: values
    assert_response :forbidden
    users(:julien).update!(first_name: "Julien", last_name: "Blancher")
    sign_in_as_admin users(:julien)
    get flight_operation_path(campaign)
    assert_response :success
    assert_select "#update-checklist", count: 0
    patch path, params: values
    assert_equal old, campaign.reload.checklist
    latest.publish!("0.7", users(:julien))
    get flight_operation_path(campaign)
    assert_response :success
    assert_select "#update-checklist form[action=?]", path
    patch path, params: values.merge(revision: -1)
    assert_equal old, campaign.reload.checklist
    patch path, params: values
    assert_redirected_to flight_operation_path(campaign)
    assert_equal latest, campaign.reload.checklist
    notification = FlightNotification.where(user: @user, flight_operation: campaign).sole
    assert_equal "#{users(:julien).full_name} updated the checklist for #{campaign.name} from #{old.label} to #{latest.label}.", notification.title
    assert_includes notification.body, "Review and approve #{latest.label}."
    assert_includes notification.body, "Pre-ops"
    assert_equal "/ops/action/approve", notification.path
    assert_nil campaign.approval_of("Check-list")
    assert_equal 1, campaign.procedure_approvals.count
    assert_equal latest, prepared.reload.checklist_version
    assert_equal old, past.reload.checklist_version
    assert_equal [ true, true, false ], checks.map { |check| check.reload.removed_at? }
    assert_equal [ old ], checks.map(&:checklist_version).uniq
    sign_in_as @user
    get checklist_flight_operation_path(campaign, flight_id: past.id)
    assert_select ".exds-page-header p", text: /V0.6/
    assert_select ".flight-operation-section form", count: 0
    delete flight_operation_check_path(campaign, checks.last)
    assert_response :forbidden
    post approve_flight_operation_path(campaign), params: { document: "Check-list", version_id: old.id }
    assert_nil campaign.reload.approval_of("Check-list")
    assert_no_difference "campaign.checks.count" do
      post flight_operation_checks_path(campaign), params: { list: "phase_00", item_key: checks.first.item_key, version_id: old.id }
    end
    assert_match /checklist changed/, flash[:alert]
    post approve_flight_operation_path(campaign), params: { document: "Check-list", version_id: latest.id }
    assert_equal @user, campaign.reload.approval_of("Check-list").recorded_by
    assert_equal latest, @user.flights.create!(flight_operation: campaign, status: "preparation", flown_on: Date.current, flown_at: "10:30").checklist_version
  end

  test "checklist update refuses closed campaigns and live or undebriefed flights" do
    closed, live, active = Array.new(3) { create_operation }
    closed.update!(closed_at: Time.current)
    assign_campaign_pilot(live, @user)
    @user.flights.create!(flight_operation: live, flown_on: Date.current, flown_at: "08:00", status: "live", started_at: Time.current)
    create_flight(active)
    latest = ChecklistVersion.create!(phases: ChecklistVersion.baseline.phases, published_at: Time.current, version_label: "V1.0")
    sign_in_as_admin users(:julien)
    [ closed, live, active ].each do |campaign|
      patch update_checklist_flight_operation_path(campaign), params: { version_id: latest.id, revision: campaign.revision }
      assert flash[:alert]
      assert_nil campaign.reload.checklist_version
    end
  end

  test "French V0.6 replaces local checklists without inheriting signatures" do
    campaign = create_operation
    old = campaign.checks.create!(list: "phase_00", item_key: "00.notam", signer_name: "Operator", signed_at: Time.current)
    2.times { load Rails.root.join("db/seeds/exowing_v06_fr.rb") }

    version = campaign.reload.checklist
    assert_equal "V0.6", version.label
    assert_equal version, create_operation.checklist
    assert_equal %w[00 0 1 2 3 7], version.phases.pluck("number")
    assert_equal [ 20, 15, 49, 17, 5, 9 ], version.phases.map { |phase| phase["items"].size }
    items = version.phases.flat_map { |phase| phase["items"] }
    assert_equal 115, items.pluck("id").uniq.size
    assert_equal [ "pilot" ], items.pluck("owner").uniq
    assert_predicate old.reload, :removed_at?
    assert_empty campaign.checks_for("phase_00")

    get checklist_configuration_path(phase: "flight_4", version: "latest")
    assert_select "#phases a", count: 6
    assert_select "#phase-checklist h2", "00 · Équipement pilote"
    campaign.crew_members.create!(role: "pilot", name: @user.full_name)
    get flight_operation_path(campaign)
    assert_select "#phase_00 .flight-operation-line small", text: /Pilote \(#{@user.full_name}\)/, count: 20
    assert_select "#phase_0 summary", text: /Mise en place du matin/
    get procedures_flight_operation_path(campaign)
    assert_select "h3", "Conditions initiales"
    assert_select ".flight-operation-block dl dt", count: 115
    assert_select ".flight-operation-emergency", count: 0
    flight = @user.flights.create!(flight_operation: campaign, status: "preparation", flown_on: Date.current, flown_at: "10:30")
    get checklist_flight_operation_path(campaign, flight_id: flight.id)
    assert_select "details.flight-operation-section", count: 4
    assert_select "#flight_2 .section-eyebrow", count: 2
    assert_select "#flight_7 summary", text: /Roulage/
  end

  test "French V0.7 stages the Notion sequence without replacing campaigns or editor changes" do
    load Rails.root.join("db/seeds/exowing_v06_fr.rb")
    campaign = create_operation
    source = Rails.root.join("db/seeds/exowing_v07_fr.rb")
    2.times { load source }

    draft = ChecklistVersion.drafts.sole
    assert_equal "V0.6", draft.base_label
    assert_equal ChecklistVersion.current, campaign.reload.checklist
    assert_equal %w[00 0 1 2 3 7], draft.phases.pluck("number")
    assert_equal [ 20, 20, 44, 17, 5, 9 ], draft.phases.map { |phase| phase["items"].size }
    assert_equal 115, draft.phases.flat_map { |phase| phase["items"].pluck("id") }.uniq.size
    assert_equal [ "Carnet de route", "Systèmes embarqués" ], draft.phase("phase_0")["items"].pluck("title")[16, 2]
    triggers = %w[flight_2 flight_3].flat_map { |key| draft.phase(key)["sections"].pluck("trigger") }
    assert_equal [ [ "height_ft", 3000 ], [ "flight_level", 110 ], [ "flight_level", 140 ] ], triggers.map(&:values)
    park = draft.phase("flight_1")["items"]
    assert_equal "Structure de l'aile", park.first["title"]
    assert_equal [ "Exowing + siège", "Équipement du pilote", "Embarquement, prêt au décollage" ], park.pluck("group").uniq

    sign_in_as users(:julien)
    get checklist_configuration_path(phase: "flight_1", version: "draft")
    assert_select "#phase-checklist li[data-item]", count: 44
    assert_select "#phase-checklist h3 a", count: 3
    assert_no_match(/Conditions initiales/, response.body)

    moved = park.first["id"]
    draft.move!("flight_1", moved, 2)
    assert_raises(RuntimeError) { load source }
    assert_equal moved, ChecklistVersion.drafts.sole.phase("flight_1")["items"][1]["id"]
  end

  test "Ops and Flights require a scheduled flight with one selected campaign pilot" do
    campaign = create_operation
    path = prepare_flight_operation_path(campaign)
    schedule = { flown_on: Date.current, flown_at: "13:45" }
    assert_no_difference("Flight.count") { post path, params: { flight: schedule } }
    second = users(:julien)
    assign_campaign_pilot(campaign, second)
    patch crew_flight_operation_path(campaign, return_to_plan: 1), params: { crew: { pilot: [ @user.full_name, second.full_name, "" ] } },
      headers: { "Accept" => "text/vnd.turbo-stream.html" }
    assert_response :success
    assert_select "turbo-stream[target=pilot-choices] input[type=radio]", count: 2
    get flight_operation_path(campaign)
    assert_select "#prepare-flight input[type=radio][required]:not([checked])", count: 2
    assert_select "#prepare-flight input[type=time][required]"
    assert_no_difference "Flight.count" do
      post path, params: { flight: schedule }
      post path, params: { flight: schedule.merge(pilot_id: users(:member).id) }
      post path, params: { flight: schedule.merge(pilot_id: second.id, flown_on: "") }
      post flights_path, params: { flight: schedule.merge(flight_operation_id: campaign.id, pilot_id: second.id, flown_at: "") }
    end
    post path, params: { flight: schedule.merge(pilot_id: second.id) }
    assert_equal second, campaign.flights.sole.pilot
    post flights_path, params: { intent: "prepare", flight: schedule.merge(flight_operation_id: campaign.id, pilot_id: @user.id) }
    assert_equal [ second.id, @user.id ], campaign.flights.order(:id).pluck(:pilot_id)
  end

  test "prepare a flight inside the campaign and keep invalid input in the dialog" do
    campaign = FlightOperation.create!(name: "Flight preparation", starts_on: Date.current, ends_on: Date.tomorrow,
      location: "Zone", aircraft: @wing, mothership: "Carrier", created_by: @user)
    path = prepare_flight_operation_path(campaign)
    get flight_operation_path(campaign)
    assert_select "#flights .workspace-panel-header h2 + .workspace-actions button[aria-controls=prepare-flight]", text: /Prepare new flight/
    assert_select "#prepare-flight form[action=?] input[type=date][min=?][max=?]", path, Date.current.iso8601, Date.tomorrow.iso8601
    assert_no_difference "Flight.count" do
      post path, params: { flight: { flown_on: Date.yesterday } }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      assert_response :unprocessable_entity
      assert_select "turbo-stream[target=prepare-flight-errors]"
    end
    assign_campaign_pilot(campaign, @user)
    post path, params: { flight: { flown_on: Date.current, flown_at: "11:23", description: "Survey", status: "live", location: "Other" } }
    assert_redirected_to flight_operation_path(campaign, anchor: "flights")
    flight = campaign.flights.sole
    assert_equal [ "preparation", "Zone", @wing, campaign.flight_folder ], [ flight.status, flight.location, flight.aircraft, flight.folder ]
    follow_redirect!
    assert_select "#flights .workspace-status", text: "Planned"
    assert_select "#flights small", text: /11:23/
    checklist_path = checklist_flight_operation_path(campaign, flight_id: flight.id)
    assert_select "#flights a[href=?][aria-controls=flight-checklist-dialog][data-turbo-frame=flight-checklist] svg", checklist_path
    assert_select "dialog#flight-checklist-dialog turbo-frame#flight-checklist"
    get checklist_path, headers: { "Turbo-Frame" => "flight-checklist" }
    assert_select "turbo-frame#flight-checklist details", count: campaign.checklist.flight_phases.size
    assert_select "turbo-frame#flight-checklist details[open]", count: 0
    campaign.update!(closed_at: Time.current)
    get flight_operation_path(campaign)
    assert_select "#prepare-flight", count: 0
    assert_no_difference "Flight.count" do
      post path, params: { flight: { flown_on: Date.current } }
    end
  end

  test "another operator files planned flights in the campaign without gaining folder rights" do
    owner = users(:julien)
    campaign = FlightOperation.create!(name: "Private campaign", starts_on: Date.current, ends_on: Date.tomorrow,
      location: "Zone", aircraft: @wing, mothership: "Carrier", created_by: owner)
    folder = campaign.flight_folder
    assign_campaign_pilot(campaign, owner)
    post prepare_flight_operation_path(campaign), params: { flight: { flown_on: Date.current, flown_at: "10:00", description: "From Ops" } }
    assert_redirected_to flight_operation_path(campaign, anchor: "flights")
    post flights_path, params: { intent: "prepare", flight: { flight_operation_id: campaign.id, folder_id: "", flown_on: Date.current, flown_at: "11:00" } }
    assert_response :redirect
    assert_equal 2, campaign.flights.count
    assert_not folder.manageable_by?(@user)
    assert_not folder.visible_to?(@user)
    assert_empty folder.memberships
    other = owner.flight_folders.create!(name: "Unrelated")
    assert_not @user.flights.new(flight_operation: campaign, status: "preparation", folder: other).valid?

    campaign.team << owner
    sign_in_as owner
    get flights_path(folder: folder.id)
    assert_response :success
    campaign.flights.each do |flight|
      assert_equal [ folder, @user ], [ flight.folder, flight.user ]
      assert_select ".exds-browser-entry[data-entry=?] .status-dot", "flight:#{flight.id}", text: "Planned"
    end
  end

  test "campaigns create distinct team folders and default new flights to them" do
    get flight_operations_path
    assert_select ".exds-tab[aria-current=page]", "Campaigns"
    attributes = { name: "First flights", starts_on: Date.current, ends_on: Date.tomorrow, location: "Zone", aircraft: @wing, mothership: "Carrier" }
    campaign = FlightOperation.create!(**attributes, created_by: @user)
    folder = campaign.flight_folder
    campaign.team << @user
    assert_equal [ nil, "First flights", "private" ], [ folder.user, folder.name, folder.visibility ]
    assert_equal "First flights", FlightOperation.create!(**attributes, created_by: @user).flight_folder.name
    get flight_operation_path(campaign)
    assert_select "#flights .workspace-panel-header a.exds-iconbtn--outline[href=?][aria-label='Open folder'] svg", flights_path(folder: folder.id)
    get new_flight_path(intent: "prepare", flight_operation_id: campaign.id)
    assert_select "#flight_folder_id option[value=?]", folder.id.to_s, count: 0
    assign_campaign_pilot(campaign, @user)
    post flights_path, params: { intent: "prepare", flight: { flight_operation_id: campaign.id, flown_on: Date.current, flown_at: "11:00" } }
    assert_equal folder, campaign.flights.sole.folder

    patch flight_operation_path(campaign), params: { flight_operation: { name: "Winter campaign" } }
    assert_redirected_to flight_operation_path(campaign)
    assert_equal "Winter campaign", folder.reload.name
    assert_equal folder, campaign.reload.flights.sole.folder

    campaign.update!(name: "WINTER CAMPAIGN")
    assert_equal "WINTER CAMPAIGN", folder.reload.name
    campaign.update!(name: "First flights (2)")
    assert_equal "First flights (2)", folder.reload.name
    campaign.update!(name: "A" * 150)
    assert_equal "A" * 100, folder.reload.name
  end

  test "crew offers unique accounts only while the operation is open" do
    operation = create_operation
    get flight_operation_path(operation)
    assert_select ".campaign-overview > #crew + #wing_release + #procedures", count: 1
    assert_select ".campaign-facts dt", text: "Checklist"
    assert_select ".campaign-rail li", count: 5
    assert_select ".campaign-rail li.is-current[aria-current=step] a[href='#crew'] strong", "Crew"
    assert_select ".campaign-rail + .flight-operation-next h2", "Name the crew"
    assert_select "#wing_release h2", "Exowing"
    assert_select "#crew [aria-controls=crew-editor]", count: 1
    assert_select "#crew-editor form", count: 1
    assert_select "#crew-signature-warning", count: 0
    assert_select "#crew button[aria-describedby][type=button].workspace-help-trigger", count: 4
    assert_select "#crew [role=tooltip][popover=manual]", count: 4
    assert_select "#crew_maintenance_help span", count: 2
    assert_select "#crew_pilot_help span", "Test Pilot"
    assert_select "#crew_flightOperator_help span", "Operator"
    assert_select "#crew datalist, #crew input[list]", count: 0
    assert_select "#crew input[role=combobox][autocomplete=off]", count: 4
    assert_select "#crew_pilot_options [role=option][value='Olga Perez']", count: 1
    assert_select "#pilot_seat_setting, #crew_chiefPilot, #crew_rigger, #crew_heliPilot[role], #crew_groundOperator[role]", count: 0

    users(:julien).update!(first_name: "OLGA", last_name: "Perez", invitation_accepted_at: Time.current)
    get flight_operation_path(operation)
    assert_select "#crew [role=option][value='Olga Perez']", count: 0

    operation.update!(closed_at: Time.current)
    get flight_operation_path(operation)
    assert_select "#crew [role=combobox], #crew [role=listbox]", count: 0
    assert_select "#crew-editor, #wing-editor, #crew [aria-controls=crew-editor]", count: 0
    assert_select "#crew .campaign-roster dt", count: 3
  end

  test "operators share a role while each assignment and signature remains personal" do
    campaign = create_operation
    other = users(:julien)
    other.update!(first_name: "Sam", last_name: "Smith")
    certification = other.user_certifications.create!(code: "operator", granted_by: other)
    path = crew_flight_operation_path(campaign)
    names = [ other.full_name, @user.full_name ]
    patch path, params: { crew: { pilot: @user.full_name, maintenance: @user.full_name, flightOperator: names + [ "", "olga perez" ] } }
    assert campaign.reload.crew_complete?
    assert_equal names, campaign.crew_by_role.fetch("flightOperator").map(&:name)
    assert_not campaign.crew_members.build(role: "pilot", name: @user.full_name).valid?
    campaign.reload
    [ other, @user ].each do |account|
      assert campaign.owns_item?({ "owner" => "chiefPilot" }, account)
      assert_equal 7, FlightOperations::DisplayAccess.rights(campaign)[account.id]
    end
    get flight_operation_path(campaign)
    assert_select "#crew-editor [aria-label='Assigned operators'] li", count: 2
    assert_select ".campaign-roster dt", text: "Operators"

    patch path, params: { crew: { flightOperator: [ "Unknown Person" ] } }
    assert flash[:alert]
    assert_equal names, campaign.reload.crew_by_role.fetch("flightOperator").map(&:name)
    certification.revoke!(other)
    assert campaign.reload.crew_complete?
    assert_not campaign.signer?("flightOperator", other)
    assert campaign.signer?("flightOperator", @user)
    patch path, params: { crew: { flightOperator: [ @user.full_name, "" ] } }
    assert_equal @user, campaign.reload.crew_by_role.fetch("flightOperator").sole.user
    patch path, params: { crew: { flightOperator: [ "" ] } }
    assert_not campaign.reload.crew_complete?
    assert_not campaign.signer?("flightOperator", @user)
  end

  test "bulk pilot changes require a qualified pilot shared by all selected campaigns" do
    first = create_operation
    second = create_operation
    second.team << @user
    member = users(:member)
    [ first, second ].each { |campaign| assign_campaign_pilot(campaign, member) }
    assign_campaign_pilot(first, @user)
    flights = [ first, first, second ].map.with_index do |campaign, index|
      @user.flights.create!(flight_operation: campaign, pilot: member, status: "completed", flown_on: Date.current, flown_at: "1#{index}:00")
    end
    entries = flights.map { |flight| "flight:#{flight.id}" }
    selector = "select[name='changes[pilot_id]'] option"
    get bulk_edit_flights_path(scope: "page", entries: entries.take(2))
    assert_select selector, count: 3
    assert_select "#{selector}[value=?]", @user.id
    assert_select "#{selector}[value=?]", member.id

    get bulk_edit_flights_path(scope: "page", entries:)
    assert_select selector, count: 2
    assert_select "#{selector}[value=?]", member.id
    post bulk_update_flights_path, params: { scope: "page", entries:, changes: { pilot_id: @user.id } }
    assert_equal "Choose an available pilot.", flash[:alert]
    assert_equal [ member ], flights.map { |flight| flight.reload.pilot }.uniq

    post bulk_update_flights_path, params: { scope: "page", entries: entries.take(2), changes: { pilot_id: @user.id } }
    assert_equal "2 flights updated.", flash[:notice]
    member.active_certifications.find_by!(code: "test_pilot").revoke!(users(:julien))
    get bulk_edit_flights_path(scope: "page", entries:)
    assert_select selector, count: 1, text: "Keep as is"
    post bulk_update_flights_path, params: { scope: "page", entries:, changes: { pilot_id: member.id } }
    assert_equal "Choose an available pilot.", flash[:alert]
    assert_equal [ @user, @user, member ], flights.map { |flight| flight.reload.pilot }
  end

  test "a certified user can join as pilot without gaining operations access" do
    campaign = create_operation
    member = users(:member)
    path = crew_flight_operation_path(campaign)
    assignment = { crew: { pilot: [ member.full_name ] } }
    patch path, params: assignment
    assert_empty campaign.reload.crew_members

    grant = member.user_certifications.create!(code: "test_pilot", granted_by: users(:julien))
    member.user_certifications.create!(code: "operator", granted_by: users(:julien))
    get flight_operation_path(campaign)
    assert_select "#crew_pilot_options button[value=?]", member.full_name
    assert_select "#crew_flightOperator_options button[value=?]", member.full_name, count: 0

    patch path, params: assignment
    assert_equal [ member ], campaign.reload.pilots
    assert_not member.reload.operations_access?
    sign_in_as member
    patch path, params: { crew: { pilot: [ @user.full_name ] } }
    assert_response :forbidden
    assert_equal [ member ], campaign.reload.pilots

    grant.revoke!(users(:julien))
    assert_empty campaign.reload.pilots
    assert_not_includes FlightOperationCrewMember.eligible_pilot_options.pluck(:id), member.id
  end

  test "certifications filter suggestions and are rechecked on assignment and signature" do
    operation = create_operation
    roles = FlightOperationCrewMember::SIGNERS.keys.index_with { @user.full_name }
    patch crew_flight_operation_path(operation), params: { crew: roles }
    assert operation.reload.crew_complete?
    follow_redirect!
    assert_select ".flash.notice[role=status] .flash-message", "Crew saved."
    @user.active_certifications.find_by!(code: "exowing_verificator").revoke!(users(:julien))
    assert_not operation.reload.crew_complete?
    patch crew_flight_operation_path(operation), params: { crew: roles.merge(groundOperator: "Visitor") }
    assert_match(/Reassign/, flash[:alert])
    assert_nil flash[:notice]
    assert_nil operation.reload.crew_names["groundOperator"]
    get flight_operation_path(operation)
    assert_select "#crew_maintenance_options [role=option]", count: 0
    assert_select "#crew_maintenance[aria-invalid=true]"
    assert_select "#crew_flightOperator_options [role=option]", count: 1
    assert_select "#crew_pilot_options [role=option]", count: 1
    assert_select "#wing_release form", count: 0
    post release_flight_operation_path(operation)
    assert_response :forbidden
    assert_empty operation.wing_releases

    other = create_operation
    patch crew_flight_operation_path(other), params: { crew: roles }
    assert_empty other.reload.crew_members
    assert_match(/Engineer/, flash[:alert])
    @user.active_certifications.find_by!(code: "operator").revoke!(users(:julien))
    @user.active_certifications.find_by!(code: "test_pilot").revoke!(users(:julien))
    post approve_flight_operation_path(operation), params: { document: "Check-list" }
    assert_response :forbidden
    post flight_operation_checks_path(operation), params: { list: "phase_00", item_key: "00.notam" }
    assert_response :forbidden
    assert_empty operation.procedure_approvals
    assert_empty operation.checks
    get flight_operation_path(operation)
    assert_select "#crew_pilot_options [role=option], #crew_flightOperator_options [role=option], #crew_maintenance_options [role=option]", count: 0
    assert_select "#crew_onboardSystems_options [role=option]", count: 1
  end

  test "an operation is prepared from the web until the flight is ready" do
    post flight_operations_path, params: { flight_operation: { name: "First flights", starts_on: "2026-12-14", ends_on: "2026-12-18", location: "Drop zone", aircraft_id: @wing.id, mothership: "Carrier", time_zone: "Europe/Paris" } }
    operation = FlightOperation.sole
    assert_equal [ @user ], operation.team.to_a
    assert_redirected_to flight_operation_path(operation)
    assert_equal %w[crew procedures phase_00 phase_0 wing_release], operation.gates

    patch crew_flight_operation_path(operation), params: { crew: { pilot: @user.full_name, flightOperator: @user.full_name, maintenance: @user.full_name, heliPilot: "" }, pilot_seat_setting: "3" }
    assert_equal @user, operation.crew_members.find_by(role: "flightOperator").user
    assert_equal @user, operation.crew_members.find_by(role: "pilot").user
    assert_equal 3, operation.crew_members.count
    assert_predicate operation.reload, :crew_complete?
    assert_empty operation.pilot_seat_setting
    get flight_operation_path(operation)
    assert_select "#crew .crew-title button[aria-describedby=crew-signature-warning] svg", count: 1
    assert_select "#crew-signature-warning[role=tooltip][popover=manual]", /One person signs both checks/
    assert_select ".flight-operation-notice", text: /One person signs both checks/, count: 0
    wing = operation.wing
    path = hangar_aircraft_path(wing, campaign_id: operation.id, anchor: "wing-service")
    assert_select "#wing_release a[href=?]", path
    get path
    assert_select "#wing-service form[data-turbo-confirm]", count: 1
    FlightProcedures::DOCUMENTS.each_key { |document| post approve_flight_operation_path(operation), params: { document: } }
    %w[phase_00 phase_0].each do |list|
      get flight_operation_path(operation)
      assert_select "#phase_00[open], #phase_0[open]", count: 0
      operation.checklist.phase(list)["items"].each_with_index do |item, index|
        post flight_operation_checks_path(operation), params: { list:, day: ("2026-12-14" if list == "phase_0"), item_key: item["id"], note: "Seen" }
        next unless index.zero?

        get flight_operation_path(operation)
        assert_select "##{list}[open]"
      end
    end
    post release_flight_operation_path(operation), params: { aircraft_id: wing.id, wing_revision: operation.wing_revision, seat_setting: "4", remarks: "" }

    operation = FlightOperation.find(operation.id)
    assert_empty operation.gates
    prepared = @user.flights.create!(flight_operation: operation, status: "preparation", flown_on: Date.current, flown_at: "10:30")
    operation.checklist.phase("flight_1")["items"].each do |item|
      operation.checks.create!(flight: prepared, list: "flight_1", item_key: item["id"], day: Date.current,
        recorded_by: @user, signer_name: @user.full_name, signed_at: Time.current)
    end
    assert_equal "ready", prepared.reload.operational_status
    travel 1.day do
      assert_equal "preparation", prepared.reload.operational_status
    end
    assert_not operation.seat_mismatch?
    get flight_operation_path(operation)
    assert_response :success
    assert_select "#campaign_progress_flight_#{prepared.id}", /Sign the first check in Ascent/
    assert_select ".flight-operation-next h2", "Campaign prerequisites complete"
    assert_select ".campaign-rail li.is-done", count: 5
    assert_select ".campaign-readiness-head strong", "5 of 5 prerequisites met"
    assert_select ".campaign-overview #wing_release small", /Released by\s+OP\s*Olga Perez/
    assert_select "#wing-editor", count: 0
    assert_select ".flight-operation-notice", text: /Seat settings differ/, count: 0
  end

  test "campaign and logbook share checklist milestones and cancellation" do
    campaign = create_operation
    campaign.team << @user
    campaign.crew_members.create!(role: "pilot", name: @user.full_name)
    flight = @user.flights.create!(flight_operation: campaign, status: "preparation", flown_on: Date.current, flown_at: "10:30")
    assert_equal "planned", flight.operational_status
    get preview_flights_path(id: flight.id)
    assert_select "a", text: "Mark as completed", count: 0
    %w[complete log].each do |intent|
      get edit_flight_path(flight, intent:)
      assert_response :forbidden
      patch flight_path(flight), params: { intent:, flight: { flown_on: Date.current } }
      assert_response :forbidden
      assert_predicate flight.reload, :preparation?
    end
    sign = lambda do |list, item|
      campaign.checks.create!(flight:, list:, item_key: item["id"], day: Date.current, recorded_by: @user,
        signer_name: @user.full_name, signed_at: Time.current)
    end
    phase = campaign.checklist.phase("flight_1")["items"]
    sign.call("flight_1", phase.first)
    assert_equal "preparation", flight.reload.operational_status
    get flight_operation_path(campaign)
    assert_select "#flights .workspace-status[aria-describedby=?]", "campaign_progress_flight_#{flight.id}", text: "Preparation"
    assert_select "#campaign_progress_flight_#{flight.id}[role=tooltip]", /Park · #{phase.size - 1} checks left/
    assert_select "#campaign_progress_flight_#{flight.id}", /Daily · \d+ checks left today/
    assert_select "#campaign_progress_flight_#{flight.id}", /Pilot approval for/
    assert_select "#campaign_progress_flight_#{flight.id}", /Engineer must release the wing/
    phase.drop(1).each { |item| sign.call("flight_1", item) }
    assert_equal "preparation", flight.reload.operational_status
    get checklist_flight_operation_path(campaign, flight_id: flight.id), headers: { "Turbo-Frame" => "flight-checklist" }
    assert_select "#flight_2[open]"
    assert_select "#checklist_progress_flight_#{flight.id}", /Assign qualified crew \(Operator, Engineer\)/
    assert_select "#checklist_progress_flight_#{flight.id}", text: /Park ·/, count: 0
    sign.call("flight_2", campaign.checklist.phase("flight_2")["items"].first)
    assert_equal "in_flight", flight.reload.operational_status
    assert campaign.reload.checklist_update_blocked?
    get flight_operation_path(campaign)
    assert_select "#flights .workspace-status", text: "In flight"
    assert_select "#campaign_progress_flight_#{flight.id}", /Sign the first check in Taxi/
    get flights_path
    assert_select ".exds-browser-entry[data-entry=?] .status-dot", "flight:#{flight.id}", text: "In flight"
    assert_select "#row_progress_flight_#{flight.id}", /Sign the first check in Taxi/
    patch flight_path(flight), params: { flight: { status: "cancelled" } }
    assert_response :forbidden
    sign.call("flight_7", campaign.checklist.phase("flight_7")["items"].first)
    assert_equal "completed", flight.reload.operational_status
    assert_equal "pending", flight.debrief_status
    get flight_operation_path(campaign)
    assert_select "#flights .workspace-status.is-caution", text: "Debrief pending"
    get preview_flights_path(id: flight.id)
    assert_select ".workspace-status.is-caution", text: "Debrief pending"
    patch close_flight_operation_path(campaign)
    assert_not campaign.reload.closed?
    assert_includes flash[:alert], flight.code
    debrief = flight.flight_debriefs.create!(user: @user, uuid: SecureRandom.uuid, status: "recording")
    assert_equal "completed", flight.reload.operational_status
    assert_equal "draft", flight.debrief_status
    assert_equal flight, campaign.reload.outstanding_debrief
    debrief.update!(status: "uploaded")
    assert_equal "completed", flight.reload.operational_status
    assert_equal "submitted", flight.debrief_status
    assert_nil campaign.reload.outstanding_debrief
    debrief.update!(status: "failed")
    assert_equal "failed", flight.reload.debrief_status
    assert_not flight.debrief_pending?
    debrief.update!(status: "published")
    assert_equal "published", flight.reload.debrief_status
    assert_not campaign.reload.checklist_update_blocked?

    other = @user.flights.create!(flight_operation: campaign, status: "preparation", flown_on: Date.current, flown_at: "10:30")
    patch flight_path(other), params: { flight: { status: "cancelled" }, return_to_campaign: "1" }
    assert_redirected_to flight_operation_path(campaign, anchor: "flights")
    assert_equal "cancelled", other.reload.operational_status
    assert_not other.recording_enabled?
    assert_not other.update(status: "live")
    get checklist_flight_operation_path(campaign, flight_id: other.id)
    assert_select "#flight-checklist form", count: 0
    post flight_operation_checks_path(campaign), params: { flight_id: other.id, list: "flight_1", item_key: phase.first["id"] }
    assert_response :forbidden
  end

  test "optional names follow an account when one has that name and the engineer owns parachute checks" do
    operation = create_operation
    other = users(:julien)
    other.update!(first_name: "Sam", last_name: "Smith")
    other.user_certifications.create!(code: "operator", granted_by: other)
    patch crew_flight_operation_path(operation), params: { crew: { pilot: @user.full_name, flightOperator: other.full_name, maintenance: @user.full_name,
      heliPilot: @user.full_name, groundOperator: "Visitor", chiefPilot: "Ignored", rigger: "Ignored" } }
    assert_equal 5, operation.crew_members.count
    assert_equal @user, operation.crew_members.find_by!(role: "heliPilot").user
    assert_nil operation.crew_members.find_by!(role: "groundOperator").user
    assert_equal "Visitor", operation.crew_names["groundOperator"]
    assert operation.owns_item?({ "owner" => "rigger" }, @user)
    assert_not operation.owns_item?({ "owner" => "chiefPilot" }, @user)
    parachutes = operation.checklist.phase("flight_1")["items"].find { |item| item["id"].start_with?("1.initial-conditions.parachutes-") }
    assert operation.owns_item?(parachutes, @user)
    patch crew_flight_operation_path(operation), params: { crew: { heliPilot: "", groundOperator: "" } }
    assert_equal 3, operation.crew_members.count
    assert operation.reload.crew_complete?
  end

  test "the onboard systems engineer is certified, optional and signs nothing" do
    operation = create_operation
    signers = FlightOperationCrewMember::SIGNERS.keys.index_with { @user.full_name }
    patch crew_flight_operation_path(operation), params: { crew: signers }
    assert operation.reload.crew_complete?

    patch crew_flight_operation_path(operation), params: { crew: { onboardSystems: "Visitor" } }
    assert_match(/Onboard systems engineer/, flash[:alert])
    assert_nil operation.reload.crew_names["onboardSystems"]

    patch crew_flight_operation_path(operation), params: { crew: { onboardSystems: @user.full_name } }
    assert_equal @user, operation.reload.qualified_member("onboardSystems").user
    get flight_operation_path(operation)
    assert_select "#crew .campaign-roster dt", text: "Onboard systems engineer"
    assert_select "#crew-title", "Crew · 3 of 3 qualified"
    assert_select "#crew_onboardSystems_help span", "Onboard Systems Engineer"
    get flight_operations_path
    assert_response :success

    @user.active_certifications.find_by!(code: "onboard_systems_engineer").revoke!(users(:julien))
    assert_nil operation.reload.qualified_member("onboardSystems")
    assert operation.crew_complete?
    get flight_operation_path(operation)
    assert_select "#crew .campaign-roster .crew-reassign", count: 1
    patch crew_flight_operation_path(operation), params: { crew: { onboardSystems: "" } }
    assert_nil operation.reload.crew_names["onboardSystems"]
  end

  test "only the assigned certified pilot approves the checklist" do
    operation = create_operation
    operator = operation.crew_members.create!(role: "flightOperator", name: @user.full_name)
    path = approve_flight_operation_path(operation)
    get flight_operation_path(operation)
    assert_select "#procedures button, #checklist-reader [aria-controls=confirm-approval], #confirm-approval", count: 0
    assert_select "#procedures a[aria-controls=checklist-reader]", count: 1
    assert_select "#checklist-reader turbo-frame[src=?]", procedures_flight_operation_path(operation)
    get procedures_flight_operation_path(operation)
    assert_select "turbo-frame#checklist-content .workspace-panel", count: operation.checklist.phases.size
    post path, params: { document: "Check-list" }
    assert_response :forbidden
    assert_empty operation.procedure_approvals

    operator.destroy!
    pilot = operation.crew_members.create!(role: "pilot", name: @user.full_name)
    get flight_operation_path(operation)
    assert_select "#procedures button[type=button][aria-controls=confirm-approval]", text: "Approve"
    assert_select "#checklist-reader .workspace-dialog-head button[aria-controls=confirm-approval]", text: "Approve"
    assert_select "#confirm-approval form[action=?] button", path, text: "Confirm approval"
    assert_select "#confirm-approval button[autofocus]", text: "Cancel"
    post path, params: { document: "Check-list" }
    assert_equal @user, operation.reload.approval_of("Check-list").recorded_by

    get flight_operation_path(operation)
    assert_select "[aria-controls=confirm-approval], #confirm-approval", count: 0

    other = users(:member)
    other.update!(role: "operator")
    other.user_certifications.create!(code: "test_pilot", granted_by: users(:julien))
    pilot.update!(name: other.full_name)
    assert_nil operation.reload.approval_of("Check-list")
    sign_in_as other
    post path, params: { document: "Check-list" }
    assert_equal other, operation.reload.approval_of("Check-list").recorded_by
    assert_equal 2, operation.procedure_approvals.size
  end

  test "a signature can be taken back and signed again" do
    operation = create_operation
    operation.crew_members.create!(role: "flightOperator", name: @user.full_name)
    2.times { post flight_operation_checks_path(operation), params: { list: "phase_00", item_key: "00.notam" } }
    check = operation.checks.sole
    delete flight_operation_check_path(operation, check)
    assert check.reload.removed_at
    post flight_operation_checks_path(operation), params: { list: "phase_00", item_key: "00.notam" }
    assert_equal 1, operation.checks.in_force.count
  end

  test "a release is used up by one flight or after 24 hours across midnight" do
    operation = create_operation
    operation.wing_releases.create!(uid: "r", signer_name: "Dan", released_at: Time.current)
    assert FlightOperation.find(operation.id).current_release
    assert operation.current_release(23.hours.from_now)
    travel 24.hours
    assert_nil FlightOperation.find(operation.id).current_release
    travel(-1.day)
    create_flight(operation, started_at: 1.hour.from_now)
    assert_nil FlightOperation.find(operation.id).current_release
  end

  test "the next step names who it waits for" do
    operation = create_operation
    other = users(:julien)
    other.update!(first_name: "Dan", last_name: "Roy")
    UserCertification::CATALOG.each_key { |code| other.user_certifications.find_or_create_by!(code:) { |grant| grant.granted_by = other } }
    FlightOperationCrewMember::SIGNERS.each_key { |role| operation.crew_members.create!(role:, name: role == "pilot" ? other.full_name : @user.full_name) }

    get flight_operation_path(operation)
    assert_equal "procedures", operation.reload.gates.first
    assert_select ".flight-operation-next button[disabled]", /Waiting for\s+DR\s*Dan Roy/
    assert_select ".campaign-rail li.is-done a[href='#crew']"
    assert_select ".campaign-rail li.is-current a[href='#procedures'] small", "Dan Roy"
    assert_select ".flight-operation-next a", count: 0

    operation.crew_members.find_by!(role: "pilot").update!(name: @user.full_name)
    get flight_operation_path(operation)
    assert_select ".flight-operation-next button[disabled]", count: 0
    assert_select ".flight-operation-next a", "Review the checklist"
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

  test "procedures, campaign checklists, state and closing" do
    operation = create_operation
    get procedures_flight_operation_path(operation)
    assert_select ".flight-operation-emergency", count: 0
    [ flight_operations_path, new_flight_operation_path, edit_flight_operation_path(operation) ].each { |path| get path; assert_response :success }
    get flight_operation_path(operation)
    assert_select "#phase_00, #phase_0", count: 2
    assert_select "#program, .flight-operation-program", count: 0
    patch close_flight_operation_path(operation)
    assert_predicate operation.reload, :closed?
    get state_flight_operation_path(operation, format: :json)
    assert_equal({ "revision" => 1, "day" => "2026-12-14", "wing" => operation.wing_revision, "weather" => "" }, response.parsed_body)
    patch reopen_flight_operation_path(operation)
    assert_not operation.reload.closed?
  end

  test "the operation controls Exowing flights" do
    operation = create_operation
    assert_not operation.update(aircraft: aircraft(:pilatus))
    assert_not operation.reload.update(mothership: "")
    assert_not @user.flights.new(aircraft: @wing, status: "preparation", flown_on: Date.current, flown_at: "10:30").valid?
    get new_flight_path(intent: "prepare", flight_operation_id: operation.id)
    assert_select "select[name='flight[flight_operation_id]'] option[selected][value=?]", operation.id
    assert_select "#flight_flight_operation_id option[selected][data-first='2026-12-14'][data-last='2026-12-18'][data-default-date='2026-12-14']"
    assert_select "#flight_location[disabled][value='Drop zone']"
    assert_select "#flight_flown_on[min='2026-12-14'][max='2026-12-18']"
    assert_not @user.flights.new(flight_operation: operation, status: "preparation", flown_at: "12:30").valid?
    assert_not @user.flights.new(flight_operation: operation, status: "preparation", flown_on: "invalid").valid?
    assign_campaign_pilot(operation, @user)
    post flights_path, params: { intent: "prepare", flight: { flight_operation_id: operation.id, flown_at: "12:00", aircraft_id: aircraft(:pilatus).id, location: "Elsewhere", flown_on: "2026-12-15" } }
    flight = operation.reload.flights.sole
    get flight_operations_path
    assert_select ".flight-operation-card-foot", /1 flight/
    assert_select ".campaign-group", /\A(Open now|Upcoming) · 1\z/
    assert_select ".flight-operation-card .campaign-segments span", count: 5
    assert_equal @wing, flight.aircraft
    assert_equal "Drop zone", flight.location
    assert flight.update(flown_on: operation.starts_on, flown_at: "00:00")
    assert flight.update(flown_on: operation.ends_on, flown_at: "23:59")
    assert_not flight.update(flown_on: operation.ends_on, flown_at: "24:00")
    assert_not flight.update(flown_on: operation.starts_on.yesterday, flown_at: "23:59")
    assert_not flight.update(flown_on: "2026-12-19", flown_at: "00:00")
    assert_not flight.reload.update(flight_operation: nil, aircraft: nil)
    assert_not operation.update(ends_on: "2026-12-14")
    operation.reload.update!(closed_at: Time.current)
    assert_not @user.flights.new(flight_operation: operation, status: "preparation", flown_on: Date.current, flown_at: "10:30").valid?
  end

  test "the crew editor explains why a certified account without a name is missing" do
    campaign = create_operation
    get flight_operation_path(campaign)
    assert_select "#crew-editor p.crew-reassign", count: 0
    @user.update_columns(first_name: nil, last_name: nil)
    get flight_operation_path(campaign)
    assert_select "#crew-editor p.crew-reassign", /Your account is certified but has no name/
    assert_select "#crew-editor p.crew-reassign a[href=?]", profile_path
    sign_in_as_admin users(:julien)
    get flight_operation_path(campaign)
    assert_select "#crew-editor p.crew-reassign", /#{@user.email_address} is certified but has no name/
  end

  test "a campaign with flights can move and change time zone but keeps its wing" do
    campaign = create_operation
    assign_campaign_pilot(campaign, @user)
    flown = @user.flights.create!(flight_operation: campaign, status: "completed", flown_on: Date.current, flown_at: "08:00", started_at: Time.current)
    planned = @user.flights.create!(flight_operation: campaign, status: "preparation", flown_on: "2026-12-15", flown_at: "10:30")
    started_at = flown.started_at
    get edit_flight_operation_path(campaign)
    assert_select "#flight_operation_location:not([readonly]):not([disabled])"
    assert_select "#flight_operation_time_zone:not([disabled])"
    assert_select "#flight_operation_aircraft_id[disabled]"

    assert_difference -> { campaign.reload.revision } do
      patch flight_operation_path(campaign), params: { flight_operation: { location: "Elsewhere", time_zone: "Europe/London" } }
    end
    assert_redirected_to flight_operation_path(campaign)
    assert_equal [ "Elsewhere", "Europe/London" ], [ campaign.location, campaign.time_zone ]
    assert_equal "Elsewhere", planned.reload.location
    assert_equal "10:30", planned.flown_at.strftime("%H:%M")
    flown.reload.update!(description: "Edited after the move")
    assert_equal [ "Drop zone", started_at ], [ flown.reload.location, flown.started_at ]
    assert_equal "Elsewhere", @user.flights.create!(flight_operation: campaign, status: "preparation", flown_on: Date.current, flown_at: "10:30").location

    patch flight_operation_path(campaign), params: { flight_operation: { aircraft_id: aircraft(:pilatus).id } }
    assert_response :unprocessable_entity
    assert_equal @wing, campaign.reload.aircraft
  end

  test "phase navigation precedes the selected checklist and keeps the compact picker in sync" do
    get checklist_configuration_path(phase: "flight_1")
    assert_response :success
    assert_select "#phases + #phase-checklist h2", text: "1 · Park"
    assert_select "#phases a[aria-current=page]", count: 1, text: /Park/
    assert_select "select#checklist-phase option[selected][value=flight_1]", text: "1 · Park"
    assert_select "#phase-checklist strong", text: "Assigned wing"
    get checklist_configuration_path(phase: "debrief")
    assert_select "#phases a[aria-current=page]", text: /Debrief/
    assert_select "#phase-checklist h2", text: /Debrief/
    assert_select "#phase-checklist p", text: "No items in this phase yet."
  end

  test "only admins edit manual items while the structure stays fixed" do
    old = create_operation
    old.crew_members.create!(role: "flightOperator", name: @user.full_name)
    path = checklist_configuration_path
    get path
    assert_response :success
    assert_select "a", text: "Add item", count: 0
    values = { revision: "baseline", phase: "phase_00", item: "new", title: "Verify paperwork", owner: "maintenance", position: 1 }
    patch path, params: values
    assert_response :forbidden
    patch path, params: values
    assert_response :forbidden
    sign_in_as_admin users(:julien)
    get path
    assert_select "a", text: "Add item"
    patch path, params: values.merge(mode: "supervised", source: "mothership")
    assert_response :forbidden
    patch path, params: values.merge(phase: "flight_1", item: "park.wing", remove: "1")
    assert_response :not_found
    patch path, params: values.except(:item).merge(name: "Other")
    assert_response :bad_request
    assert_empty ChecklistVersion.all
    patch path, params: values
    assert_response :redirect
    draft = ChecklistVersion.drafts.sole
    item = draft.phase("phase_00")["items"].first
    assert_equal "Verify paperwork", item["title"]
    assert_equal "manual", item["mode"]
    assert_not_equal item, old.reload.checklist.phase("phase_00")["items"].first
    assert_nil create_operation.checklist_version
    get path
    assert_select "#checklist-version option[selected][value=latest]"
    assert_select "a", text: "Open draft"
    get path, params: { version: "draft", phase: "phase_00" }
    assert_select "#checklist-version option[selected][value=draft]"
    assert_select "input[value=Publish]"
    patch path, params: values
    assert_equal 1, ChecklistVersion.count
    stale = draft.revision
    values.merge!(item: item["id"], revision: stale, title: "Revised", note_prompt: "Reference")
    patch path, params: values
    assert_redirected_to checklist_configuration_path(phase: "phase_00", version: "draft")
    assert_equal "Revised", draft.reload.phase("phase_00")["items"].first["title"]
    publish = { phase: "phase_00", number: "1.2", revision: stale }
    post publish_checklist_configuration_path, params: publish
    assert_empty ChecklistVersion.published
    publish[:revision] = draft.revision
    %w[0.5 invalid].each do |number|
      post publish_checklist_configuration_path, params: publish.merge(number:)
      assert_empty ChecklistVersion.published
    end
    post publish_checklist_configuration_path, params: publish
    assert_empty ChecklistVersion.drafts
    operation = create_operation
    assert_equal "V1.2", operation.checklist.label
    assert_equal "V0.5", old.reload.checklist.label
    get path, params: { version: "baseline", phase: "phase_00" }
    assert_select "#checklist-version option[value=baseline][selected]"
    assert_select ".checklist-sort-handle", count: 0
    assert_select "a", text: "Add item", count: 0
    patch path, params: values.merge(revision: draft.reload.revision, remove: "1")
    assert_not_includes ChecklistVersion.drafts.sole.phase("phase_00")["items"].pluck("id"), item["id"]
    publish[:revision] = ChecklistVersion.drafts.sole.revision
    post publish_checklist_configuration_path, params: publish
    assert_equal 1, ChecklistVersion.published.count
    post publish_checklist_configuration_path, params: publish.merge(number: "2.0.1")
    assert_equal "V2.0.1", create_operation.checklist.label
    assert_equal "Revised", operation.reload.checklist.phase("phase_00")["items"].first["title"]
    assert_equal "V1.2", operation.checklist.label
    assert_raises(ActiveRecord::ReadOnlyRecord) { operation.checklist.update!(phases: []) }
  end

  test "preparation times follow the campaign start and local day" do
    operation = create_operation
    travel_to operation.zone.local(2026, 12, 14, 23, 59)
    get flight_operation_path(operation)
    assert_select "#phase_00 summary small", "J-1 · 09h00 · 13/12/2026 · Europe/Paris"
    assert_select "#phase_0 summary small", "J · 07h00 · 14/12/2026 · Europe/Paris"
    travel 2.minutes
    get flight_operation_path(operation)
    assert_select "#phase_00 summary small", /13\/12\/2026/
    assert_select "#phase_0 summary small", /15\/12\/2026/
  end

  test "Pre-ops stays signed while Daily expires at local midnight" do
    operation = create_operation
    operation.crew_members.create!(role: "flightOperator", name: @user.full_name)
    assert_equal [ "Pre-ops", "Daily" ], operation.checklist.phases.first(2).pluck("name")
    path = flight_operation_checks_path(operation)
    post path, params: { list: "phase_00", item_key: "00.notam" }
    day = operation.today
    values = { list: "phase_0", item_key: "0.weather", day: day.iso8601 }
    post path, params: values
    travel_to operation.zone.local(day.year, day.month, day.day, 23, 59)
    assert_equal 1, operation.reload.checks_for("phase_0").size
    travel 2.minutes
    assert_empty operation.checks_for("phase_0")
    assert_equal 1, operation.checks_for("phase_00").size
    post path, params: values
    assert_equal 2, operation.checks.reload.size
    post path, params: values.merge(day: operation.today.iso8601)
    assert_equal 3, operation.checks.reload.size
  end

  test "the Park to Debrief cycle and supervised confirmations belong to one flight" do
    operation = create_operation
    assert_equal [ "Park", "Debrief" ], operation.checklist.flight_phases.values_at(0, -1).pluck("name")
    temporary = assign_campaign_pilot(operation, @user)
    flights = Array.new(2) { @user.flights.create!(flight_operation: operation, status: "preparation", flown_on: Date.current, flown_at: "10:30") }
    temporary.destroy!
    values = { flight_id: flights.first.id, list: "flight_1", item_key: "park.mothership", note: "Carrier" }
    path = flight_operation_checks_path(operation)
    post path, params: values
    assert_response :forbidden
    get checklist_flight_operation_path(operation, flight_id: flights.first.id)
    assert_select ".flight-operation-tick.is-locked[title^='Reserved for']"
    assert_select ".flight-operation-tick-button", count: 0
    operation.crew_members.create!(role: "pilot", name: @user.full_name)
    get checklist_flight_operation_path(operation, flight_id: flights.first.id)
    assert_response :success
    assert_select ".flight-operation-tick-button .is-locked", count: 0
    assert_select "input[readonly][value='Carrier']"
    post path, params: values.merge(note: "Fake")
    assert_empty operation.checks
    post path, params: values
    assert_equal "Carrier", operation.reload.checks_for("flight_1", flight: flights.first).values.sole.note
    assert_empty operation.checks_for("flight_1", flight: flights.last)
    headers = { "Turbo-Frame" => "flight-checklist" }
    get checklist_flight_operation_path(operation, flight_id: flights.first.id), headers: headers
    assert_select "#flight-checklist details[open]", count: 1
    assert_select "#flight_1[open] [data-pending-check]"
    get checklist_flight_operation_path(operation, flight_id: flights.last.id), headers: headers
    assert_select "#flight-checklist details[open]", count: 0
  end

  private

  def create_operation
    FlightOperation.create!(name: "First flights", starts_on: "2026-12-14", ends_on: "2026-12-18", location: "Drop zone", aircraft: @wing, mothership: "Carrier")
  end

  def create_flight(operation, **attributes)
    operation.test_flights.create!(uid: "f", number: 1, started_at: Time.current, checklist_version: "V0.5", crew: { "pilot" => "Ann" }, **attributes)
  end
end
