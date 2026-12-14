module FlightOperationsHelper
  GATES = {
    "crew" => [ "Name the crew", "Who does what, and who signs.", "Enter the crew", "crew" ],
    "procedures" => [ "Approve the checklist", "The assigned pilot approves this checklist version.", "Review the checklist", "procedures" ],
    "phase_00" => [ "Complete Pre-ops", "Complete once before the campaign.", nil, "phase_00" ],
    "phase_0" => [ "Complete Daily", "Sign once at the start of each local day.", nil, "phase_0" ],
    "wing_release" => [ "Release the wing", "The engineer releases the wing for service before every flight.", "Release the wing", "wing_release" ]
  }.freeze
  MOMENTS = { 4 => "Pilot out", 5 => "RSE out", 6 => "Under canopy", 7 => "Landed" }.freeze

  # Where the campaign stands in its dates, and whether that reads as running.
  def operation_status(operation)
    return [ "Closed", nil ] if operation.closed?

    today, first, last = operation.today, operation.starts_on, operation.ends_on
    return [ "Open · Ended #{l(last, format: "%-d %b")}", nil ] if today > last
    return [ "Open · Day #{(today - first).to_i + 1} of #{(last - first).to_i + 1}", "is-available" ] if today >= first

    days = (first - today).to_i
    [ "Starts #{days == 1 ? "tomorrow" : "in #{days} days"}", nil ]
  end

  # The five prerequisites of a flight, in the order to deal with them.
  def operation_readiness(operation, pending = operation.prerequisites)
    crew = FlightOperationCrewMember::SIGNERS.keys.count { |role| operation.qualified_member(role) }
    approval = operation.approval_of("Check-list")
    release = operation.current_release
    signed = ->(list) { "#{operation.checks_for(list).size} / #{operation.checklist.phase(list)["items"].size} signed" }
    steps = [
      [ "crew", "Crew", "#{crew} of #{FlightOperationCrewMember::SIGNERS.size} roles qualified", nil ],
      [ "procedures", "Checklist #{operation.documents.fetch("Check-list")[:version]}",
        approval ? "Approved" : "Not approved",
        approval ? operation_signature(operation, approval.signer_name, approval.approved_at) : operation.qualified_member("pilot")&.name ],
      [ "phase_00", "Pre-ops", signed.("phase_00"), "Once before the campaign" ],
      [ "phase_0", "Daily", signed.("phase_0"), "Every day · #{l(operation.today, format: "%a %-d %b")}" ],
      [ "wing_release", "Wing release", release ? "Released" : operation.wing ? "Not released" : "No Exowing installed",
        release ? operation_signature(operation, release.signer_name, release.released_at) : "Before every flight" ]
    ]
    steps.map { |key, label, detail, note| { key:, label:, detail:, note:, done: pending.exclude?(key), current: pending.first == key } }
  end

  # The one line a campaign card says about what comes next.
  def operation_next_step(gates)
    case gates.first
    when nil then "Ready to fly"
    when "flight_in_progress" then "Flight in progress"
    when "debrief" then "Debrief pending"
    else "Next: #{GATES.fetch(gates.first).first.downcase_first}"
    end
  end

  # The crew who must act before this gate opens, unless the current user can.
  def gate_waiting_for(operation, gate)
    roles = case gate
    when "procedures" then [ "pilot" ]
    when "wing_release" then operation.wing&.releasable? ? [ "maintenance" ] : []
    when *ChecklistVersion::PREPARATION.keys
      signed = operation.checks_for(gate)
      operation.checklist.phase(gate)["items"].reject { |item| signed.key?(item["id"]) }
        .map { |item| FlightOperationCrewMember.owner(item["owner"]) }.uniq
    else []
    end
    return [] if roles.any? { |role| operation.signer?(role, Current.user) }

    operation.crew_members.select { |member| roles.include?(member.role) && member.qualified? }
      .uniq(&:user_id).map { |member| campaign_person(operation, member.name, id: member.user_id) }
  end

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
    [ name, operation_time(operation, time) ].join(" · ")
  end

  def operation_time(operation, time)
    local = time.in_time_zone(operation.zone)
    [ (l(local, format: "%-d %b") unless local.to_date == operation.today), local.strftime("%H:%M") ].compact.join(" · ")
  end

  # Who signed, then when: "Approved by" goes before the photo.
  def signed_by(operation, record, time, prefix = nil)
    person_tag(campaign_person(operation, record.signer_name, id: record.recorded_by_id), operation_signature(operation, record.signer_name, time), prefix:)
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

  # Checks are signed by hand unless marked otherwise: only supervised ones say so.
  def checklist_metadata(version, item)
    role = FlightOperationCrewMember.owner(item["owner"])
    if version.french?
      owner = { "pilot" => "Pilote", "maintenance" => "Ingénieur", "flightOperator" => "Opérateur" }.fetch(role)
      [ owner, ("Supervisé" if item["mode"] == "supervised") ].compact
    else
      [ FlightOperationCrewMember::ROLES.fetch(role), ("Supervised" if item["mode"] == "supervised") ].compact
    end
  end

  def checklist_detail(item)
    safe_join(item["detail"].to_s.lines(chomp: true), tag.br)
  end

  PREPARATION_TIMES = { "phase_00" => "J-1 · 09h00", "phase_0" => "J · 07h00" }.freeze

  def operation_list_note(operation, list, day = operation.day_for(list))
    date = list == "phase_00" ? operation.starts_on.prev_day : day
    date = nil if list == "phase_0" && !date.between?(operation.starts_on, operation.ends_on)
    [ PREPARATION_TIMES.fetch(list), date&.strftime("%d/%m/%Y"), operation.time_zone ].compact.join(" · ")
  end

  def resume_flight_phase(operation, flight, phases)
    started = false
    next_phase = nil
    phases.each do |phase|
      keys = phase["items"].pluck("id")
      checked = keys & operation.checks_for(phase["key"], flight: flight).keys
      if checked.any?
        return phase if checked.size < keys.size

        started = true
      elsif started && keys.any?
        next_phase ||= phase
      end
    end
    next_phase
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
