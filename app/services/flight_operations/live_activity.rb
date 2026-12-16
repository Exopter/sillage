module FlightOperations
  class LiveActivity
    def initialize(flight, now: Time.current)
      @flight, @operation, @now = flight, flight.flight_operation, now
    end

    def sync!
      state = current_state
      devices = state ? recipients : []
      existing = FlightActivity.where(flight: @flight)
      existing.where.not(app_token_id: devices.map(&:id)).find_each { |entry| deliver(entry, nil) }
      devices.each do |device|
        deliver(existing.find_or_create_by!(app_token: device), state)
      end
    end

    private

    def deliver(entry, state)
      entry.sync!(state)
    rescue StandardError => error
      Rails.error.report(error, handled: true, context: { flight_activity_id: entry.id })
    end

    def recipients
      ids = @operation.team.ids + @operation.crew_members.select(&:active_holder?).map(&:user_id)
      AppToken.where(user_id: ids.uniq).where.not(activity_token: nil).includes(:user)
        .select { |device| device.user.active_for_authentication? }
    end

    def current_state
      return if @operation.closed? || @flight.cancelled? || @flight.landing_at || @flight.saved_debrief

      day, time = @flight.flown_on || @flight.started_at&.in_time_zone(@operation.zone)&.to_date, @flight.flown_at
      departure = @operation.zone.local(day.year, day.month, day.day, time.hour, time.min) if day && time
      if departure
        return unless departure.between?(@now - 8.hours, @now + 30.minutes)
      else
        return unless started?
      end

      status = @flight.operational_status
      return if status.in?(%w[cancelled completed])

      phase, since = milestone(status)
      upcoming = phase == "Park" && departure && departure > @now
      { phase:, campaignName: @operation.name, location: @operation.location,
        departure: upcoming ? departure.to_i - 978_307_200 : nil,
        start: !upcoming && since ? since.to_i - 978_307_200 : nil,
        detail: upcoming ? departure.strftime("Planned %H:%M") : "", offline: false, debrief: false }
    end

    # A signature dates a checklist phase, never a measured takeoff or exit.
    def milestone(status)
      if (test = @flight.test_flight)
        state = test.state
        return [ %w[Park Ascent Exit Flight RSE Canopy Taxi].fetch(state.phase - 1), state.phase_starts[state.phase] ]
      end

      return [ "Canopy", @flight.opening_at ] if @flight.opening_at && @flight.opening_at <= @now
      return [ "Flight", @flight.exit_at ] if @flight.exit_at && @flight.exit_at <= @now

      checks = @operation.checks.signed.where(flight: @flight).group(:list).minimum(:signed_at)
      return [ "Exit", checks["flight_3"] ] if checks["flight_3"]
      return [ "Ascent", checks["flight_2"] ] if status == "in_flight"

      [ "Park", checks["flight_1"] ]
    end

    def started?
      times = [ @flight.started_at, @flight.remote_start_requested_at, @flight.exit_at, @flight.opening_at,
        @flight.test_flight&.started_at, @operation.checks.in_force.where(flight: @flight).maximum(:signed_at),
        @flight.signal_sessions.where(status: "live").maximum(:started_at), @flight.operator_events.maximum(:occurred_at) ]
      return true if times.compact.any? { |time| time.between?(@now - 8.hours, @now) }

      (@flight.flown_on == @operation.today(@now) || (!@flight.flown_on && @flight.updated_at >= @now - 8.hours)) &&
        (@flight.live? || @flight.sample_count.positive? || @flight.sensor_sample_count.positive? ||
          @flight.track_points.exists? || @flight.sensor_samples.exists?)
    end
  end
end
