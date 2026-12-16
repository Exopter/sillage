module FlightOperations
  # What each person of a campaign should hear now, read from its state. Nothing is sent from
  # boarding to the end of Taxi, and no notice says that a flight may go: the crew decides.
  class Notices
    Notice = Data.define(:key, :user, :title, :body, :path, :lasts)

    # The names the app gives to both lists, whatever the language of the checklist.
    LISTS = { "phase_00" => "Pre-ops", "phase_0" => "Daily" }.freeze
    EVE_HOUR = 18
    # How long before the planned time someone is reminded of what is theirs.
    LEAD = 3.hours
    HORIZON = 24.hours
    EXPIRY_WARNING = 2.hours
    RETURN_PAUSE = 5.minutes
    DEBRIEF_FOLLOW_UP = 90.minutes
    DEBRIEF_GAP = 30.minutes
    DEBRIEF_RECAP_HOUR = 9
    DEBRIEF_KEYS = %w[return/ debrief-follow-up/ debrief-recap/].freeze
    # The next flight is often planned after the debrief: the day is over once none was.
    DAY_PAUSE = 2.hours
    DAY_WINDOW = 6.hours
    # A Taxi list nobody finished must not silence the campaign for good.
    SILENCE_LIMIT = 6.hours

    def initialize(operation, now: Time.current)
      @operation, @now = operation, now
    end

    def publish!
      notices = due
      reachable = User.where(id: notices.map { |notice| notice.user.id }).joins(app_tokens: :push_device).distinct.ids
      notices.each do |notice|
        next unless reachable.include?(notice.user.id) && notice.user.active_for_authentication?

        record = FlightNotification.create_or_find_by!(user: notice.user, flight_operation: @operation, key: notice.key) do |entry|
          entry.assign_attributes(title: notice.title, body: notice.body, path: notice.path, expires_at: @now + notice.lasts)
        end
        PushNotificationJob.perform_later(record) if record.previously_new_record?
      end
    end

    def current_notice(notification)
      due.find { |notice| notice.key == notification.key && notice.user.id == notification.user_id }
    end

    def due
      return [] if @operation.closed? || quiet?

      [ *eve, *approval, *daily, *wing, *wing_blocked, *expiring_release, *all_met, *debrief_reminder, *day_complete ].compact
    end

    # From the first boarding signature to the last Taxi one, the phones of the crew are in the air.
    def quiet?
      active = @operation.active_flight
      return true if active && !active.state.ended? && active.started_at > @now - SILENCE_LIMIT

      flights.any? do |flight|
        next if flight.cancelled? || flight.saved_debrief

        signed = checks_of(flight)
        signed.any? && signed.map(&:signed_at).max > @now - SILENCE_LIMIT && boarded?(flight) && !all_marked?(flight, "flight_7")
      end
    end

    private

    # The evening before: the first flight, its weather, and what is left for each one.
    def eve
      return if @now.in_time_zone(zone).hour < EVE_HOUR

      planned = upcoming.select { |flight| flight.flown_on == today + 1 }
      return if planned.empty?

      first = planned.first
      title = [ [ "Tomorrow", clock(first) ].compact.join(", "), @operation.location ].join(" · ")
      signers.map do |role, user|
        left = items_left("phase_00", role)
        body = [ ("#{planned.size} flights planned." if planned.many?), weather(first), left_for_you("phase_00", left) ].compact
        body << "Your crew is expecting you." if body.empty?
        notice("eve/#{today + 1}", user, title, body.join(" "), ("/ops/phase/phase_00" if left.positive?), lasts: 6.hours)
      end
    end

    def approval
      return unless soon? && gates.include?("procedures") && (pilot = signers.find { |role, user| role == "pilot" && user.id == next_flight&.pilot_id }&.last)

      recent_change = FlightNotification.where(flight_operation: @operation, user: pilot)
        .where(expires_at: @now..).exists?([ "event @> ?", { kind: "checklist", version: @operation.checklist_version_id }.to_json ])
      return if recent_change

      notice("approval/#{@operation.checklist.label}/#{@operation.checklist.revision}", pilot, "Checklist #{@operation.checklist.label} is yours to approve",
        "Review it before #{name_of(next_flight)}.", "/ops/action/approve")
    end

    # Signed for the calendar day of the campaign: reminded on that day only.
    def daily
      return unless lead? && next_flight.flown_on == today && gates.include?("phase_0")

      signers.filter_map do |role, user|
        left = items_left("phase_0", role)
        next if left.zero?

        notice("daily/#{today}", user, "#{left} #{LISTS["phase_0"]} #{"check".pluralize(left)} #{left == 1 ? "is" : "are"} yours",
          "Sign before #{name_of(next_flight)}.", "/ops/phase/phase_0")
      end
    end

    def wing
      installed = @operation.wing
      engineer = signers.assoc("maintenance")&.last
      return unless soon? && engineer && installed&.releasable? && gates.include?("wing_release")

      return if @operation.wing_in_use? || wing_blockers.any?

      back = installed.wing_returns.order(returned_at: :desc, id: :desc).first
      back = nil if back && (back.flight&.flight_operation_id != @operation.id || installed.wing_releases.where("released_at > ?", back.returned_at).exists?)
      return unless back || lead?

      title = back ? "The wing is back with you" : "The wing is waiting for you"
      body = [ ("#{back.flight_code} is down." if back), "#{name_of(next_flight).upcase_first} needs your release." ].compact.join(" ")
      notice("wing/#{back ? "return-#{back.id}" : "flight-#{next_flight.id}"}", engineer, title, body, "/ops/action/release")
    end

    def wing_blocked
      return unless soon? && gates.include?("wing_release")

      wing = @operation.wing
      return unless wing&.releasable? && wing_blockers.any?

      blockers = wing_blockers.sort_by(&:id).map { |item| [ item.id, item.serviceability_state ] }
      signature = Digest::SHA256.hexdigest(blockers.to_json).first(16)
      signers.select { |role, _| role.in?(%w[maintenance pilot]) }.map(&:last).uniq.map do |user|
        notice("blocked/#{next_flight.id}/#{wing.id}/#{signature}", user, "Wing release blocked for #{next_flight.code}",
          "A maintenance item needs review before #{name_of(next_flight)}.", nil)
      end
    end

    def wing_blockers
      @wing_blockers ||= @operation.wing.release_blockers
    end

    # The server accepts a new release only once the current one is over.
    def expiring_release
      release = @operation.current_release(@now)
      engineer = signers.assoc("maintenance")&.last
      departure = next_flight && departure_of(next_flight)
      return unless release && engineer && soon? && departure && departure > release.expires_at && release.expires_at - @now <= EXPIRY_WARNING

      time = release.expires_at.in_time_zone(zone).strftime("%H:%M")
      notice("expiry/#{release.id}", engineer, "Wing release expires at #{time}",
        "#{name_of(next_flight).upcase_first} needs a new one, which you can sign from #{time}.", nil)
    end

    # The person whose signature completed the list already knows.
    def all_met
      return unless next_flight&.flown_on == today && gates.empty?

      signers.map(&:last).uniq.reject { |user| user.id == last_signer_id }.map do |user|
        notice("met/#{next_flight.id}", user, "#{name_of(next_flight).delete_prefix("the ").upcase_first}: 5 of 5 prerequisites met",
          "Crew, checklist, #{LISTS["phase_00"]}, #{LISTS["phase_0"]} and wing release are in place.", "/ops/flight/#{next_flight.id}")
      end
    end

    # Choose one current reminder. Later stages supersede earlier ones, including after a flight.
    def debrief_reminder
      signers.filter_map { |role, user| reminder_for(user) if role == "pilot" }
    end

    def reminder_for(pilot)
      pending = flights.filter_map do |flight|
        next unless flight.pilot_id == pilot.id && !flight.cancelled? && all_signed?(flight, "flight_7")

        taxi_at = checks_of(flight).select { |check| check.list == "flight_7" }.map(&:signed_at).max
        taxi_day = taxi_at.in_time_zone(zone).to_date
        next unless taxi_day.in?([ today - 1, today ]) && @now >= taxi_at + RETURN_PAUSE

        state = debrief_state(flight)
        [ flight, taxi_at, taxi_day, state ] if state
      end
      return if pending.empty?

      sent = FlightNotification.where(flight_operation: @operation, user: pilot, sent_at: 2.days.ago(@now)..)
        .pluck(:key, :sent_at).to_h.select { |key, _| key.start_with?(*DEBRIEF_KEYS) }
      return if sent.values.any? { |time| time > @now - DEBRIEF_GAP }

      recap_key = "debrief-recap/#{today}"
      recap_due = @now.in_time_zone(zone).hour >= DEBRIEF_RECAP_HOUR
      overnight, recent = pending.partition { |_, _, day, _| recap_due && day < today }
      if overnight.any? && !sent.key?(recap_key)
        return debrief_recap(pilot, recap_key, overnight)
      end

      recent.sort_by { |flight, taxi_at, _, _| [ taxi_at, flight.id ] }.each do |flight, taxi_at, day, state|
        follow_up = @now >= debrief_follow_up_at(flight, taxi_at, day)
        key = "#{follow_up ? 'debrief-follow-up' : 'return'}/#{flight.id}"
        next if sent.key?(key) || (!follow_up && sent.key?("debrief-follow-up/#{flight.id}"))

        return debrief_notice(pilot, key, flight, state, follow_up)
      end
      nil
    end

    def debrief_state(flight)
      debriefs = flight.flight_debriefs
      return if debriefs.any? { |entry| entry.status == "published" }

      latest = debriefs.max_by { |entry| [ entry.created_at, entry.id ] }
      case latest&.status
      when nil then :missing
      when "recording" then :draft if latest.updated_at <= @now - FlightDebrief::AUDIO_GRACE
      when "ready" then :review
      when "failed" then :failed
      end
    end

    def debrief_follow_up_at(flight, taxi_at, day)
      departure = upcoming.filter_map do |planned|
        next unless planned.pilot_id == flight.pilot_id && planned.flown_on == day

        departure_of(planned)
      end.find { |time| time >= taxi_at + RETURN_PAUSE + 2 * DEBRIEF_GAP }
      [ taxi_at + DEBRIEF_FOLLOW_UP, (departure - DEBRIEF_GAP if departure) ].compact.min
    end

    def debrief_notice(pilot, key, flight, state, follow_up)
      code = flight.code
      case state
      when :missing
        title = follow_up ? "Debrief still pending for #{code}" : "Welcome back"
        body = "Record your debrief for #{code} while it’s fresh."
      when :draft
        title = "Resume your debrief for #{code}"
        body = "Open the debrief to continue your draft."
      when :review
        title = "Review your debrief for #{code}"
        body = "Your draft summary is ready for review."
      when :failed
        title = "Retry your debrief for #{code}"
        body = "Sillage could not finish processing it. Open the flight to recover the debrief."
      end
      path = if state.in?(%i[missing draft])
        "/ops/action/debrief?flight=#{flight.id}"
      else
        "/ops/flight/#{flight.id}"
      end
      notice(key, pilot, title, body, path)
    end

    def debrief_recap(pilot, key, pending)
      count = pending.size
      summary = "#{count} #{"debrief".pluralize(count)} still pending for #{@operation.name}"
      counts = pending.map(&:last).tally
      details = { missing: "to record", draft: "to resume", review: "to review", failed: "to retry" }
      body = details.filter_map { |state, label| "#{counts[state]} #{label}" if counts[state] }.to_sentence
      notice(key, pilot, summary, "#{body}. Open the campaign to review its flights.", nil)
    end

    # A flight can end after midnight: the day is the one it was planned for.
    def day_complete
      [ today - 1, today ].flat_map do |day|
        flown = flights.select { |flight| flight.flown_on == day && !flight.cancelled? }
        next if flown.empty? || flown.any? { |flight| !all_signed?(flight, "flight_7") }

        published = flown.map { |flight| flight.flight_debriefs.select { |debrief| debrief.status == "published" }.map(&:updated_at).max }
        next if published.any?(&:nil?)

        ended = published.max
        next unless ended.between?(@now - DAY_WINDOW, @now - DAY_PAUSE)

        body = [ flown.one? ? "The debrief is in." : "All debriefs are in.", following(day) ].compact.join(" ")
        title = "Day #{(day - @operation.starts_on).to_i + 1} complete · #{flown.size} #{"flight".pluralize(flown.size)}"
        (signers.map(&:last) + @operation.team).uniq.map { |user| notice("day/#{day}", user, title, body, nil, lasts: DAY_WINDOW) }
      end
    end

    def following(day)
      return if day >= @operation.ends_on

      flight = upcoming.find { |entry| entry.flown_on > day }
      return unless flight

      [ "Next flight #{flight.flown_on.strftime("%a %-d %b")}", clock(flight) ].compact.join(", ") + "."
    end

    def notice(key, user, title, body, path, lasts: 30.minutes)
      Notice.new(key:, user:, title:, body:, path:, lasts:)
    end

    def zone = @operation.zone
    def today = @operation.today(@now)
    def gates = @gates ||= @operation.gates(@now)

    def signers
      @signers ||= FlightOperationCrewMember::SIGNERS.keys.flat_map do |role|
        @operation.crew_members.filter_map { |member| [ role, member.user ] if member.role == role && member.qualified? }
      end
    end

    def flights
      @flights ||= @operation.flights.where.missing(:test_flight).includes(:saved_debrief, :flight_debriefs, :pilot, :checklist_version).to_a
    end

    # Planned and still on the ground, in order. One without a time comes last in its day.
    def upcoming
      @upcoming ||= flights.select do |flight|
        flight.flown_on && flight.flown_on >= today - 1 && flight.started_at.nil? && flight.operational_status.in?(%w[planned preparation ready]) &&
          ((departure = departure_of(flight)) ? departure > @now - LEAD : flight.flown_on >= today)
      end.sort_by { |flight| [ flight.flown_on, departure_of(flight) || zone.local(flight.flown_on.year, flight.flown_on.month, flight.flown_on.day).end_of_day, flight.id ] }
    end

    def next_flight = upcoming.first

    def departure_of(flight)
      day, time = flight.flown_on, flight.flown_at
      zone.local(day.year, day.month, day.day, time.hour, time.min) if day && time
    end

    def soon?
      return false unless next_flight

      (departure = departure_of(next_flight)) ? departure <= @now + HORIZON : next_flight.flown_on == today
    end

    def lead?
      (departure = next_flight && departure_of(next_flight)) ? departure <= @now + LEAD : false
    end

    def clock(flight) = flight.flown_at&.strftime("%H:%M")

    def name_of(flight)
      case flight.flown_on
      when today then [ "the", clock(flight) || "next", "flight" ].join(" ")
      when today + 1 then [ "tomorrow's", clock(flight), "flight" ].compact.join(" ")
      else "the next flight"
      end
    end

    def items_left(list, role)
      signed = @operation.checks_for(list, @operation.day_for(list, @now)).keys
      @operation.checklist.phase(list)["items"].count { |item| FlightOperationCrewMember.owner(item["owner"]) == role && signed.exclude?(item["id"]) }
    end

    def left_for_you(list, left)
      "#{left} #{LISTS[list]} #{"check".pluralize(left)} left for you." if left.positive?
    end

    # MET Norway asks to be credited wherever its data shows.
    def weather(flight)
      outlook = Weather::Outlook.for(flight, @operation.forecast, zone)
      "#{outlook.label}, wind #{[ outlook.wind, "km/h", outlook.wind_point ].compact.join(" ")} (MET Norway)." if outlook
    end

    def last_signer_id
      signatures = @operation.checks.select { |check| check.removed_at.nil? && check.list.in?(%w[phase_00 phase_0]) }.map { |check| [ check.signed_at, check.recorded_by_id ] }
      signatures += @operation.procedure_approvals.map { |entry| [ entry.approved_at, entry.recorded_by_id ] }
      release = @operation.current_release(@now)
      signatures << [ release.released_at, release.recorded_by_id ] if release
      signatures.max_by(&:first)&.last
    end

    def checks_of(flight)
      @checks_by_flight ||= @operation.checks.select { |check| check.flight_id && check.removed_at.nil? }.group_by(&:flight_id)
      @checks_by_flight.fetch(flight.id, [])
    end

    def phase_of(flight, key)
      @operation.checklist_for(flight).phases.find { |phase| phase["key"] == key }
    end

    def all_marked?(flight, key, signed_only: false)
      items = phase_of(flight, key)&.fetch("items").to_a.pluck("id")
      marks = checks_of(flight).select { |check| check.list == key && !(signed_only && check.skipped_reason.present?) }.map(&:item_key)
      items.any? && (items - marks).empty?
    end

    def all_signed?(flight, key) = all_marked?(flight, key, signed_only: true)

    # Boarding is the last section of Park. A list without sections counts once complete.
    def boarded?(flight)
      return true if checks_of(flight).any? { |check| check.list.in?(%w[flight_2 flight_3 flight_7]) }

      park = phase_of(flight, "flight_1")
      groups = park ? ChecklistLayout.new(park).groups : []
      return all_marked?(flight, "flight_1") unless groups.many?

      boarding = groups.last[1].pluck("id")
      checks_of(flight).any? { |check| check.list == "flight_1" && check.item_key.in?(boarding) }
    end
  end
end
