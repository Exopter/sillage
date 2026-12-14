module Weather
  class Archive
    def initialize(flight)
      @flight = flight
    end

    def eligible?
      @flight.sky? && !@flight.live? && @flight.operational_status.in?(%w[landed debriefed])
    end

    def capture(provider: Observations.new, places: PlaceFinder.new)
      return unless eligible? && @flight.flight_weather&.observation.blank?

      location = @flight.location
      zone = logbook_zone(places)
      at, source = reference(zone)
      return unless at && at <= Time.current

      lat, lon = coordinates(places)
      return unless lat && lon

      report = provider.fetch(latitude: lat, longitude: lon, at:)
      return unless report

      @flight.with_lock do
        return unless eligible? && @flight.location == location && reference(zone) == [ at, source ]

        weather = @flight.flight_weather || @flight.build_flight_weather
        return if weather.observation.present?

        weather.update!(observation: report.merge("reference" => source, "reference_at" => at.utc.iso8601,
          "location" => @flight.location, "retrieved_at" => Time.current.iso8601))
        weather
      end
    end

    private

    # Standalone logbook clocks are local wall times without a stored offset.
    # Only infer a zone for an unambiguous metropolitan French location.
    def logbook_zone(places)
      return @flight.flight_operation.zone if @flight.flight_operation
      return unless @flight.logged? && @flight.flown_at && !@flight.started_at

      @place = places.find(@flight.location)
      return unless @place && @place.name.split(", ").last == "France"
      return unless @place.latitude.between?(41, 52) && @place.longitude.between?(-6, 10)

      Observations::PARIS
    end

    def reference(zone)
      campaign = @flight.flight_operation
      ascent = campaign&.checks_for("flight_2", flight: @flight)&.values&.map(&:signed_at)&.min ||
        @flight.test_flight&.state&.phase_starts&.fetch(2, nil)
      return [ ascent, "Ascent checklist" ] if ascent

      date = @flight.flown_on
      if @flight.started_at
        # A recording linked to another logbook day cannot establish the flight time.
        return if date && (@flight.started_at.to_date - date).abs > 1

        return [ @flight.started_at, "Recording start" ]
      end

      clock = @flight.flown_at
      return unless zone && date && clock && @flight.logged?

      local = Time.utc(date.year, date.month, date.day, clock.hour, clock.min)
      return unless zone.tzinfo.periods_for_local(local).one?

      [ zone.local_to_utc(local), "Logbook" ]
    end

    def coordinates(places)
      campaign = @flight.flight_operation
      point = @flight.track_points.where.not(lat: nil).where.not(lon: nil).where.not(lat: 0, lon: 0).order(:recorded_at).pick(:lat, :lon)
      return point if point && point.first.between?(-90, 90) && point.last.between?(-180, 180)
      return [ campaign.latitude, campaign.longitude ] if campaign&.latitude && campaign.location == @flight.location

      place = @place || places.find(@flight.location)
      [ place.latitude, place.longitude ] if place
    end
  end
end
