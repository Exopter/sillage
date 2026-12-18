module FlightProgressHelper
  CAMPAIGN_TONES = { "ready" => "is-available", "in_flight" => "is-live", "completed" => "is-available" }.freeze
  LOGBOOK_TONES = { "ready" => "ready", "in_flight" => "live", "completed" => "ready" }.freeze

  def debrief_badge(state)
    return unless state

    tone = case state
    when "pending", "draft" then "is-caution"
    when "failed" then "is-fault"
    when "published" then "is-available"
    else "is-unknown"
    end
    tag.span("Debrief #{state}", class: "workspace-status #{tone}")
  end

  def flight_progress_badge(record, context)
    status = record.is_a?(TestFlight) ? FlightProgress.for_test_flight(record) : record.operational_status
    title, *steps = flight_progress_steps(record, status)
    id = dom_id(record, "#{context}_progress")
    label = status.humanize
    classes = case context
    when :campaign, :checklist
      class_names("workspace-status", CAMPAIGN_TONES[status])
    when :row, :preview
      label = tag.span + label
      "status-dot is-#{LOGBOOK_TONES.fetch(status, "unknown")}"
    when :list
      "status imported"
    end

    badge = tag.span(data: { controller: "tooltip", action: "mouseleave->tooltip#leave focusin->tooltip#show focusout->tooltip#blur keydown.esc@window->tooltip#hide resize@window->tooltip#position scroll@window->tooltip#position" }) do
      trigger = tag.span(label, class: classes, tabindex: 0, role: ("status" if context == :checklist),
        aria: { describedby: id }, data: { tooltip_target: "trigger",
          action: "mouseenter->tooltip#show click->tooltip#show:stop:prevent keydown.enter->tooltip#show:stop:prevent keydown.space->tooltip#show:stop:prevent" })
      tip = tag.span(tag.b(title) + tag.span(steps.join("\n")), id: id, class: "workspace-help-tooltip",
        role: "tooltip", popover: "manual", data: { tooltip_target: "tip" })
      trigger + tip
    end
    return badge unless status == "completed" && context.in?(%i[campaign checklist details])

    state = record.is_a?(TestFlight) ? (record.debriefed? ? "published" : "pending") : record.debrief_status(status)
    safe_join([ badge, debrief_badge(state) ], " ")
  end

  private

  def flight_progress_steps(record, status)
    case status
    when "cancelled" then return [ "Flight cancelled", "No further steps." ]
    when "completed"
      pending = record.is_a?(TestFlight) ? !record.debriefed? : record.debrief_pending?(status)
      return [ "Flight completed", pending ? "Pilot debrief required before campaign closure." : "No further flight steps." ]
    end

    test = record.is_a?(TestFlight) ? record : record.test_flight
    operation = record.flight_operation
    unless operation
      return [ "Next · Completed", "End the live session." ] if status == "in_flight"
      return [ "Next · In flight", "Waiting for the station to start recording." ] if status == "preparation"

      return [ "Planned flight", "Start a live session or mark the flight as completed after flying." ]
    end

    case status
    when "planned" then [ "Next · Preparation", "Sign the first check in #{flight_phase_name(record, 1)}." ]
    when "preparation" then [ "Next · Ready", *flight_ready_steps(record, operation, test) ]
    when "ready" then [ "Next · In flight", "Sign the first check in #{flight_phase_name(record, 2)}." ]
    when "in_flight" then [ "Next · Completed", "#{test ? "Reach" : "Sign the first check in"} #{flight_phase_name(record, 7)}." ]
    end
  end

  # A test flight follows the phone procedure, any other flight its checklist version.
  def flight_phase_name(record, number)
    phase = record.flight_operation.checklist_for(record).phases.find { |entry| entry["key"] == "flight_#{number}" } unless record.is_a?(TestFlight) || record.test_flight
    (phase || FlightProcedures::PHASES.fetch(number))["name"]
  end

  def flight_ready_steps(record, operation, test)
    return [ "Campaign closed." ] if operation.closed?

    steps = []
    if test
      steps << "Finish #{flight_phase_name(record, 1)}." if test.state.phase == 1
    else
      items = operation.checklist_for(record).phase("flight_1")["items"]
      remaining = items.pluck("id") - operation.checks_for("flight_1", flight: record).keys
      steps << "#{flight_phase_name(record, 1)} · #{pluralize(remaining.size, 'check')} left" if remaining.any?
      steps << "#{flight_phase_name(record, 1)} has no checks." if items.empty?
    end
    if !test && (active = operation.active_flight)
      steps << (active.state.ended? ? "Debrief the previous flight." : "Finish the active flight.")
    end
    steps + campaign_ready_steps(operation)
  end

  def campaign_ready_steps(operation)
    @campaign_ready_steps ||= {}
    @campaign_ready_steps[operation.id] ||= operation.prerequisites.map do |gate|
      case gate
      when "crew"
        roles = FlightOperationCrewMember::SIGNERS.reject { |role, _| operation.qualified_member(role) }
        "Assign qualified crew (#{roles.values.join(', ')})."
      when "procedures" then "Pilot approval for #{operation.checklist.label}."
      when "phase_00", "phase_0"
        remaining = operation.checklist.phase(gate)["items"].pluck("id") - operation.checks_for(gate).keys
        "#{operation.checklist.phase(gate)["name"]} · #{pluralize(remaining.size, 'check')} left#{" today" if gate == "phase_0"}"
      when "wing_release" then "Engineer must release the wing."
      end
    end
  end
end
