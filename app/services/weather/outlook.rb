module Weather
  # What the forecast says for a planned flight: at its time, or over the day when it has none.
  class Outlook
    DAYTIME = (7...19)
    POINTS = %w[N NE E SE S SW W NW].freeze
    SKIES = { "clearsky" => [ "Clear sky", "sun", "moon" ], "fair" => [ "Fair", "sun", "moon" ],
      "partlycloudy" => [ "Partly cloudy", "cloud-sun", "cloud-moon" ], "cloudy" => [ "Cloudy", "cloud" ], "fog" => [ "Fog", "cloud-fog" ] }.freeze
    PRECIPITATION = /\A(light|heavy)?s?(rain|sleet|snow)(showers)?(andthunder)?\z/

    attr_reader :time

    def self.for(flight, forecast, zone)
      return unless flight.flown_on

      day = flight.flown_on
      time = zone.local(day.year, day.month, day.day, flight.flown_at.hour, flight.flown_at.min) if flight.flown_at
      steps = if time
        forecast.steps.select { |step| step[:at] <= time && time < step[:at] + step[:hours].hours }.last(1)
      else
        forecast.steps.select { |step| (local = step[:at].in_time_zone(zone)).to_date == day && DAYTIME.cover?(local.hour) }
      end
      new(steps, time, zone) if steps.any?
    end

    def initialize(steps, time, zone)
      @steps, @time, @zone = steps, time, zone
    end

    def label = sky.first
    def icon = sky.last

    def temperatures = @steps.map { |step| step[:temperature].round }.minmax.uniq
    def wind = windiest[:wind].round
    def wind_from = windiest[:wind_from]
    def wind_point = wind_from && POINTS[(wind_from / 45.0).round % 8]
    def cloud = (covers = @steps.filter_map { |step| step[:cloud] }).any? ? (covers.sum / covers.size).round : nil
    def rain = @steps.sum { |step| step[:rain] }.round(1)

    # The model is far less precise than a meter.
    def freezing_levels = @steps.filter_map { |step| step[:freezing_level]&.round(-2)&.to_i }.minmax.compact.uniq

    private

    def windiest = @windiest ||= @steps.max_by { |step| step[:wind] }

    # Over a day the wettest moment matters more than midday.
    def sky
      @sky ||= begin
        wettest = @steps.max_by { |step| step[:rain] }
        step = wettest[:rain].positive? ? wettest : @steps.min_by { |entry| (entry[:at].in_time_zone(@zone).hour - 13).abs }
        describe(step[:symbol])
      end
    end

    def describe(symbol)
      code, light = symbol.split("_")
      if (match = PRECIPITATION.match(code))
        strength, kind, showers, thunder = match.captures
        label = [ strength, kind, showers ].compact.join(" ").capitalize
        return [ "#{label}, thunder", "cloud-lightning" ] if thunder

        return [ label, kind == "rain" ? (strength == "light" ? "cloud-drizzle" : "cloud-rain") : "cloud-snow" ]
      end

      label, day, night = SKIES.fetch(code) { [ code.humanize, "cloud" ] }
      [ label, light == "night" && night || day ]
    end
  end
end
