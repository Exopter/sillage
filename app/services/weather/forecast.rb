module Weather
  # The forecast kept for one location. Pages only read the cache; a job fills it.
  class Forecast
    HORIZON_DAYS = 9
    FRESH_FOR = 30.minutes
    KEPT_FOR = 12.hours
    RETRY_AFTER = 5.minutes

    attr_reader :location

    # A linked place gives the point directly; a name alone is searched on the map.
    def initialize(location, place: nil, cache: Rails.cache)
      @location, @linked, @cache = location.to_s.squish, place, cache
      @key = "weather/forecast/v3/#{Digest::SHA256.hexdigest(place ? place.to_h.values.join("|") : @location.downcase)}"
    end

    def steps = data&.fetch(:steps) || []
    def place = data&.fetch(:place)
    def updated_at = data&.fetch(:updated_at)

    # The location was searched and is not on the map.
    def unknown_place? = data.present? && place.nil?

    # Moves each time a new forecast is stored: open pages compare it.
    def version = data ? data.fetch(:fetched_at).to_i.to_s : ""

    def stale? = data.nil? || data.fetch(:fetched_at) < FRESH_FOR.ago

    # One job at a time; a failed one is asked again after the delay.
    def request_refresh
      return unless stale? && location.present?

      WeatherForecastJob.perform_later(location, @linked&.to_h) if @cache.write("#{@key}/requested", true, unless_exist: true, expires_in: RETRY_AFTER)
    end

    def refresh!(places: PlaceFinder.new, provider: MetNorway.new, freezing: FreezingLevel.new)
      place = @linked || places.find(location)
      forecast = place ? provider.fetch(latitude: place.latitude, longitude: place.longitude) : { updated_at: nil, steps: [] }
      forecast[:steps] = with_freezing_level(forecast[:steps], place, freezing) if place
      @data = forecast.merge(place: place&.name, fetched_at: Time.current)
      @cache.write(@key, @data, expires_in: KEPT_FOR)
    end

    private

    # The rest of the forecast stays useful without it.
    def with_freezing_level(steps, place, freezing)
      levels = freezing.fetch(latitude: place.latitude, longitude: place.longitude)
      steps.map { |step| step.merge(freezing_level: FreezingLevel.at(levels, step[:at])) }
    rescue FreezingLevel::Error => error
      Rails.logger.warn("Weather forecast without 0 °C level: #{error.message}")
      steps
    end

    def data
      return @data if defined?(@data)

      @data = @cache.read(@key)
    end
  end
end
