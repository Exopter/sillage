module FlightOperations
  # Persist committed campaign changes for the push worker. Scheduled reminders are evaluated separately.
  class CampaignEvents
    ROLE_NAMES = FlightOperationCrewMember::ROLES.merge("maintenance" => "Maintenance").freeze
    PROGRAM_FIELDS = %w[starts_on ends_on location time_zone latitude longitude].freeze
    MERGE_WINDOW = 1.minute
    LIFETIME = 2.days

    def initialize(operation, actor: nil)
      @operation, @actor = operation, actor
    end

    def crew
      members.group_by(&:user).transform_values { |entries| entries.map(&:role).sort }
    end

    def team_added(previous)
      (@operation.team.reload.to_a - previous).each do |user|
        record(user, :team, "#{actor_name} added you to #{@operation.name}.", "Open the campaign to see the schedule and crew.")
      end
    end

    def crew_changed(previous)
      current = crew
      (previous.keys | current.keys).each do |user|
        before, after = previous.fetch(user, []), current.fetch(user, [])
        added, removed = after - before, before - after
        next if added.empty? && removed.empty?

        title, body = crew_copy(user, added, removed, current)
        record(user, :crew, title, body, added:, removed:)
        notify_campaign_owner(user, added, current) if added.any?
      end
    end

    def program_changed(changes)
      return unless changes.keys.intersect?(PROGRAM_FIELDS)

      changes = changes.slice(*PROGRAM_FIELDS)
      dates = "#{date(@operation.starts_on)} to #{date(@operation.ends_on)}"
      details = []
      details << "New dates: #{dates}." if changes.keys.intersect?(%w[starts_on ends_on])
      details << "Site: #{@operation.place_name.presence || @operation.location}." if changes.keys.intersect?(%w[location latitude longitude])
      details << "Local time zone: #{@operation.time_zone}." if changes.key?("time_zone")
      title = if changes.keys.intersect?(%w[starts_on ends_on])
        "#{actor_name} rescheduled #{@operation.name} to #{dates}."
      elsif changes.keys.intersect?(%w[location latitude longitude])
        "#{actor_name} moved #{@operation.name} to #{@operation.place_name.presence || @operation.location}."
      else
        "#{actor_name} updated the schedule for #{@operation.name}."
      end
      audience.each do |user|
        record(user, :program, title, details.join(" "),
          program: @operation.attributes.slice(*PROGRAM_FIELDS).as_json)
      end
    end

    def flight_changed(flight)
      changes = flight.saved_changes
      return if @operation.closed? || flight.test_flight || flight.started_at
      return unless changes.keys.intersect?(%w[flown_on flown_at flight_operation_id status])

      previous_date = changes.fetch("flown_on", [ flight.flown_on ]).first
      previous_time = changes.fetch("flown_at", [ flight.flown_at ]).first
      previous = schedule(previous_date, previous_time)
      planned = schedule(flight.flown_on, flight.flown_at)
      title = flight_title(flight, previous, planned)
      return unless title

      crew.keys.each do |user|
        record(user, :flight, title, @operation.name, path: "/ops/flight/#{flight.id}",
          flight_id: flight.id, day: flight.flown_on&.iso8601, time: clock(flight.flown_at), cancelled: flight.cancelled?)
      end
    end

    def checklist_changed(previous, reset_checks)
      version = @operation.checklist
      members.select(&:qualified?).group_by(&:user).each do |user, assignments|
        lists = reset_checks.filter_map do |check|
          next unless check.recorded_by_id == user.id
          next if check.list == "phase_0" && check.day != @operation.today

          FlightOperations::Notices::LISTS.fetch(check.list) { "flight checklist" }
        end.uniq
        review = lists.any? ? "Sign again where needed: #{lists.to_sentence}." : "Open the campaign to review the new checklist."
        phase = FlightOperations::Notices::LISTS.key(lists.first) if lists.one?
        review_path = "/ops/phase/#{phase}" if phase
        pilot = assignments.any? { |assignment| assignment.role == "pilot" }
        approval = [ "Review and approve #{version.label}.", (review if lists.any?) ].compact.join(" ")
        record(user, :checklist, "#{actor_name} updated the checklist for #{@operation.name} from #{previous} to #{version.label}.",
          pilot ? approval : review,
          path: pilot ? "/ops/action/approve" : review_path, version: version.id, review:, review_path:)
      end
    end

    def refresh_delivery(notification)
      event = notification.event
      return unless event["kind"] == "checklist" && notification.path == "/ops/action/approve"
      return if @operation.signer?("pilot", notification.user) && !@operation.approval_of("Check-list")

      notification.update!(body: event.fetch("review"), path: event.fetch("review_path"))
    end

    def debrief_published(debrief)
      flight = debrief.flight
      return if flight.test_flight || debrief.summary.blank? || debrief.flight_comment_id.nil?

      audience.each do |user|
        next if user == debrief.user || !flight.visible_to?(user)

        record(user, :debrief, "Debrief available for #{flight.code}.", @operation.name,
          path: "/ops/flight/#{flight.id}", debrief_id: debrief.id)
      end
    end

    def current?(notification)
      user, event = notification.user, notification.event
      return false if @operation.closed? || !user.active_for_authentication?

      roster = crew
      roles = roster.fetch(user, [])
      team = @operation.followed_by?(user)
      case event.fetch("kind")
      when "team"
        team && !covered_by_assignment?(notification, roles)
      when "crew"
        crew_change_current?(event, roles)
      when "crew_assignment"
        assignee_roles = roster.find { |person, _| person.id == event.fetch("assignee_id") }&.last || []
        (team || roles.any?) && (event.fetch("added") - assignee_roles).empty?
      when "flight"
        roles.any? && flight_current?(event)
      when "program"
        (team || roles.any?) && @operation.attributes.slice(*PROGRAM_FIELDS).as_json == event.fetch("program")
      when "checklist"
        roles.any? && @operation.checklist_version_id == event.fetch("version")
      when "debrief"
        (team || roles.any?) && debrief_current?(event, user)
      end
    end

    private

    def members
      @operation.crew_members.reset.includes(user: :active_certifications).select(&:active_holder?)
    end

    def audience
      (crew.keys + @operation.team.reload.to_a).uniq
    end

    def actor_name
      @actor&.full_name.presence || "A campaign operator"
    end

    def crew_copy(user, added, removed, current)
      added_labels = added.map { |role| ROLE_NAMES.fetch(role) }.to_sentence
      removed_labels = removed.map { |role| ROLE_NAMES.fetch(role) }.to_sentence
      if added.any?
        noun = "role".pluralize(added.size)
        title = "#{actor_name} assigned you the #{added_labels} #{noun} on #{@operation.name}."
        body = removed.any? ? "You are no longer assigned to #{removed_labels}." : "Open the campaign to see your role and the schedule."
      else
        replacements = current.keys.select { |person| person != user && (current.fetch(person) & removed).any? }
        noun = "role".pluralize(removed.size)
        if removed.one? && removed.first != "flightOperator" && replacements.one?
          title = "#{actor_name} reassigned the #{removed_labels} role on #{@operation.name} to #{replacements.first.full_name}."
        else
          title = "#{actor_name} removed your #{removed_labels} #{noun} on #{@operation.name}."
        end
        body = "Your campaign assignment has changed."
      end
      [ title, body ]
    end

    def notify_campaign_owner(user, added, current)
      owner = @operation.created_by
      return if owner.nil? || owner == user || owner == @actor
      return unless current.key?(owner) || @operation.followed_by?(owner)

      labels = added.map { |role| ROLE_NAMES.fetch(role) }.to_sentence
      record(owner, :crew_assignment, "#{actor_name} assigned #{user.full_name} the #{labels} #{'role'.pluralize(added.size)} on #{@operation.name}.",
        "Open the campaign to see the updated crew.", assignee_id: user.id, added:)
    end

    def flight_title(flight, previous, planned)
      if flight.saved_change_to_status?(to: "cancelled")
        "#{actor_name} cancelled #{flight.code}."
      elsif !flight.preparation? || (previous.nil? && planned.nil?)
        nil
      elsif planned.nil?
        "#{actor_name} unscheduled #{flight.code}."
      elsif previous.nil? || flight.saved_change_to_flight_operation_id?(from: nil)
        "#{actor_name} scheduled #{flight.code} for #{planned}."
      elsif previous != planned
        "#{actor_name} moved #{flight.code} from #{previous} to #{planned}."
      end
    end

    def flight_current?(event)
      flight = @operation.flights.find_by(id: event.fetch("flight_id"))
      return false unless flight && flight.cancelled? == event.fetch("cancelled")
      return true if flight.cancelled?

      flight.preparation? && flight.started_at.nil? &&
        flight.flown_on&.iso8601 == event.fetch("day") && clock(flight.flown_at) == event.fetch("time") &&
        (flight.flown_on.nil? || flight.flown_on >= @operation.today)
    end

    def debrief_current?(event, user)
      debrief = FlightDebrief.available.joins(:flight).where(flights: { flight_operation_id: @operation.id }).find_by(id: event.fetch("debrief_id"))
      debrief && debrief.flight.visible_to?(user)
    end

    def date(day) = day.strftime("%-d %b")
    def clock(time) = time&.strftime("%H:%M")

    def schedule(day, time)
      return unless day

      [ date(day), clock(time) ].compact.join(" at ")
    end

    def covered_by_assignment?(notification, roles)
      created = notification.created_at
      FlightNotification.where(user_id: notification.user_id, flight_operation: @operation, expires_at: Time.current..)
        .where(created_at: (created - MERGE_WINDOW)..(created + MERGE_WINDOW))
        .where("event ->> 'kind' = ?", "crew").any? do |assignment|
          assignment.event.fetch("added").any? && crew_change_current?(assignment.event, roles)
        end
    end

    def crew_change_current?(event, roles)
      (event.fetch("added") - roles).empty? && (event.fetch("removed") & roles).empty?
    end

    def record(user, kind, title, body, path: nil, **event)
      return if user == @actor || !user.active_for_authentication?

      FlightNotification.create!(user:, flight_operation: @operation, key: "change/#{kind}/#{SecureRandom.uuid}",
        title:, body:, path:, event: event.merge(kind:), dispatch_at: MERGE_WINDOW.from_now, expires_at: LIFETIME.from_now)
    end
  end
end
