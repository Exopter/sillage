require "csv"
require "net/http"

module Weather
  class Observations
    class Error < StandardError; end

    RADIUS_KM = 10
    CATALOG = "https://static.data.gouv.fr/resources/stations-meteo-france/20250104-124154/stations-meteo-france.csv"
    PARIS = ActiveSupport::TimeZone["Europe/Paris"]

    def self.distance_km(lat, lon, other_lat, other_lon)
      rad = Math::PI / 180
      h = Math.sin((other_lat - lat) * rad / 2)**2 +
        Math.cos(lat * rad) * Math.cos(other_lat * rad) * Math.sin((other_lon - lon) * rad / 2)**2
      12742 * Math.asin(Math.sqrt(h.clamp(0, 1)))
    end

    def fetch(latitude:, longitude:, at:)
      if latitude.between?(41, 52) && longitude.between?(-6, 10)
        result = local_reports(latitude, longitude, at)
        return result if result
      end
      return if at < 30.days.ago

      report = Metar.new.fetch(latitude:, longitude:, at:)
      return unless report

      { "values" => report["values"], "sources" => [ report.merge("provider" => "NOAA METAR") ] }
    end

    private

    def stations
      Rails.cache.fetch("weather/fr/stations/v1", expires_in: 7.days) do
        CSV.parse(request(CATALOG), headers: true).filter_map do |row|
          next unless row["is_open"] == "true" && row["is_public"] == "true" && row["is_minutely"] == "true"
          next unless row["id"].to_s.match?(/\A\d{8}\z/) && row["lon"].present? && row["lat"].present?

          { id: row["id"], name: row["name"].squish.gsub(/- /, "-").downcase.capitalize, altitude: row["alt"],
            lat: Float(row["lat"]), lon: Float(row["lon"]) }
        end
      end
    rescue CSV::MalformedCSVError, ArgumentError => error
      raise Error, "Invalid station catalogue: #{error.class}"
    end

    def local_reports(lat, lon, at)
      nearby = stations.filter_map do |station|
        next if (station[:lat] - lat).abs > 0.1

        km = Observations.distance_km(lat, lon, station[:lat], station[:lon])
        station.merge(distance: km) if km <= RADIUS_KM
      end
      values, sources = {}, []
      nearby.sort_by { |s| s[:distance] }.first(5).each do |station|
        report = reading(station, at.in_time_zone(PARIS))
        next unless report

        fields = report["values"].except(*values.keys)
        next if fields.empty?

        values.merge!(fields)
        sources << report.merge("fields" => fields.keys)
        break if values.key?("temperature") && values.key?("wind") && values.key?("gusts") && values.key?("rain")
      end
      { "values" => values, "sources" => sources } if sources.any?
    end

    def reading(station, local)
      day = local.to_date
      url = "https://meteo-npdc.fr/observations-station.php?insee=#{station[:id]}&date=#{day}&fragment=6min"
      body = Rails.cache.fetch("weather/fr/#{station[:id]}/#{day}", expires_in: 6.minutes) { request(url) }
      rows = Nokogiri::HTML(body).css("tr[data-freq]").filter_map do |row|
        clock = row.at_css("th")&.text&.strip
        next unless clock&.match?(/\A(?:[01]\d|2[0-3]):[0-5]\d\z/)

        wall = Time.utc(day.year, day.month, day.day, *clock.split(":").map(&:to_i))
        next unless PARIS.tzinfo.periods_for_local(wall).one?

        instant = PARIS.local_to_utc(wall)
        next if (instant - local).abs > 12.minutes || instant > Time.current

        [ instant, row ]
      end
      instant, row = rows.min_by { |time, _| (time - local).abs }
      return unless row

      wind = row.at_css('[data-field="ff"]')
      speed, gust = wind&.text.to_s.scan(/(\d+(?:\.\d+)?)\s*km\/h/).flatten
      # The arrow points downwind. The logbook records where the wind comes from.
      angle = wind&.at_css("i")&.[]("style").to_s[/--fa-rotate-angle:\s*(\d+)deg/, 1]
      values = { "temperature" => row.at_css('[data-field="t"]')&.text.to_s[/(-?\d+(?:\.\d+)?)\s*°C/, 1],
        "rain" => row.at_css('[data-per="6min"]')&.text.to_s[/(\d+(?:\.\d+)?)\s*mm/, 1],
        "wind" => speed, "gusts" => gust, "direction" => (((angle.to_i + 180) % 360).to_s if angle && speed.to_f.positive?) }.compact
      return if values.empty?

      { "provider" => "Météo-France via Météo NPDC", "station" => station[:name], "id" => station[:id],
        "altitude" => station[:altitude], "distance_km" => station[:distance].round(1), "at" => instant.iso8601,
        "url" => url, "values" => values }
    end

    def request(url)
      uri = URI(url)
      response = Net::HTTP.start(uri.host, 443, use_ssl: true, open_timeout: 5, read_timeout: 15) do |http|
        http.get(uri.request_uri, "User-Agent" => "Exopter-Sillage/1.0")
      end
      return "" if response.code == "404" && uri.host == "meteo-npdc.fr"
      raise Error, "Observation HTTP #{response.code}" unless response.code == "200"

      response.body.force_encoding("UTF-8")
    rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, EOFError => e
      raise Error, "Observation retrieval failed: #{e.class}"
    end
  end
end
