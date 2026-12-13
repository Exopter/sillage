module FlightOperationsHelper
  GATES = {
    "crew" => [ "Name the crew", "Who does what, and who signs.", "Enter the crew", "crew" ],
    "procedures" => [ "Approve the checklist", "The assigned pilot approves this checklist version.", "Review the checklist", "procedures" ],
    "phase_00" => [ "Complete Pre-ops", "Check NOTAMs 48 hours before the operation and confirm authorizations.", "Continue phase 00", "phase_00" ],
    "phase_0" => [ "Complete Daily", "Sign once at the start of each local day.", "Continue phase 0", "phase_0" ],
    "wing_release" => [ "Release the wing", "The engineer releases the wing for service before every flight.", "Release the wing", "wing_release" ]
  }.freeze
  MOMENTS = { 4 => "Pilot out", 5 => "RSE out", 6 => "Under canopy", 7 => "Landed" }.freeze

  # The name that goes beside what this person signs.
  def signature_name(user = Current.user)
    user.full_name || user.email_address
  end

  def operation_dates(operation)
    first, last = operation.starts_on, operation.ends_on
    return l(first, format: "%-d %b %Y") if first == last

    [ l(first, format: first.year == last.year ? (first.month == last.month ? "%-d" : "%-d %b") : "%-d %b %Y"), l(last, format: "%-d %b %Y") ].join(" – ")
  end

  def operation_clock(operation, time, seconds: false)
    time.in_time_zone(operation.zone).strftime(seconds ? "%H:%M:%S" : "%H:%M")
  end

  def operation_signature(operation, name, time)
    local = time.in_time_zone(operation.zone)
    [ name, (l(local, format: "%-d %b") unless local.to_date == operation.today), local.strftime("%H:%M") ].compact.join(" · ")
  end

  def checklist_positions(layout, current)
    groups = [ [ "Before sections", [] ] ]
    rows = layout.rows.excluding(current)
    rows.each_with_index do |row, index|
      if row.is_a?(ChecklistLayout::Heading)
        groups.last.last << [ "End · #{groups.last.first}", index + 1 ]
        groups << [ row.title, [] ]
      else
        groups.last.last << [ "Before #{row["title"]}", index + 1 ]
      end
    end
    groups.last.last << [ "End · #{groups.last.first}", rows.size + 1 ]
    groups
  end

  def checklist_metadata(version, item)
    role = FlightOperationCrewMember.owner(item["owner"])
    if version.french?
      owner = { "pilot" => "Pilote", "maintenance" => "Ingénieur", "flightOperator" => "Opérateur" }.fetch(role)
      [ owner, item["mode"] == "manual" ? "Manuel" : "Supervisé" ]
    else
      [ FlightOperationCrewMember::ROLES.fetch(role), item["mode"].capitalize ]
    end
  end

  def checklist_detail(item)
    safe_join(item["detail"].to_s.lines(chomp: true), tag.br)
  end

  def operation_list_note(operation, list, day)
    if operation.checklist.french?
      return "Préparation personnelle avant la campagne" if list == "phase_00"
      return "Valable le #{day.strftime("%d/%m/%Y")} · #{operation.time_zone}"
    end

    case list
    when "phase_00" then "Once per operation · NOTAMs 48 h before start (#{l(operation.starts_on - 2, format: "%-d %b")})"
    when "phase_0" then "Valid for #{l(day, format: "%a %-d %b")} · #{operation.time_zone}"
    else "For #{l(day, format: "%a %-d %b")}"
    end
  end

  def test_flight_status(flight)
    state = flight.state
    return [ "Debriefed", "is-available" ] if flight.debriefed?
    return [ "Debrief needed", "is-quarantined" ] if state.ended?

    [ "Phase #{state.phase} · #{FlightProcedures::PHASES.dig(state.phase, "name")}", "is-live" ]
  end

  # Open, current, done, skipped or never flown.
  def test_flight_phase_state(state, number)
    return "is-current" if number == state.phase
    return "is-skipped" if FlightProcedures::PHASES.fetch(number)["blocks"].any? { |block| state.blocks[block["id"]]&.kind == "skipped" }

    # A flight stopped on the ground did not complete the phase it was in.
    return "is-skipped" if state.stopped_reason && number == state.phase_starts.keys.excluding(TestFlight::ENDED).max

    "is-done" if number < state.phase && state.phase_starts.key?(number)
  end

  def test_flight_action_label(action, state)
    case action.kind
    when "checked" then "#{FlightProcedures.block_title(action.block)}, first check"
    when "validated" then FlightProcedures.block_title(action.block)
    when "skipped" then "#{FlightProcedures.block_title(action.block)} skipped"
    when "reached" then action.phase == 7 && state.jump_cancelled ? "Landed with the helicopter" : MOMENTS[action.phase]
    when "emergency" then "Recorded event #{action.emergency_code}"
    when "jumpCancelled" then "Jump cancelled"
    when "stopped" then "Flight stopped on the ground"
    end
  end

  def test_flight_duration(seconds)
    return unless seconds

    minutes, rest = seconds.round.divmod(60)
    hours, minutes = minutes.divmod(60)
    hours.positive? ? format("%d h %02d min", hours, minutes) : format("%d min %02d s", minutes, rest)
  end
end
