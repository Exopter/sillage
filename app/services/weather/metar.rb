require "net/http"

module Weather
  class Metar
    class Error < StandardError; end

    SKY = { "CLR" => "Clear", "SKC" => "Clear", "FEW" => "Few clouds", "SCT" => "Scattered clouds",
      "BKN" => "Broken clouds", "OVC" => "Overcast", "VV" => "Sky obscured" }.freeze

    def fetch(latitude:, longitude:, at:)
      # Request a coarse area, never a flight identifier or a precise track.
      lat, lon = latitude.round(1), longitude.round(1)
      width = [ 0.6 / Math.cos(lat * Math::PI / 180), 180 ].min
      box = [ [ lat - 0.6, -90 ].max, [ lon - width, -180 ].max, [ lat + 0.6, 90 ].min, [ lon + width, 180 ].min ]
      uri = URI("https://aviationweather.gov/api/data/metar")
      uri.query = URI.encode_www_form(bbox: box.map { |n| n.round(2) }.join(","), format: "json",
        date: [ at + 1.hour, Time.current ].min.utc.iso8601, hours: 2)
      response = Net::HTTP.start(uri.host, 443, use_ssl: true, open_timeout: 5, read_timeout: 20) do |http|
        http.get(uri.request_uri, "User-Agent" => "Exopter-Sillage/1.0", "Accept" => "application/json")
      end
      return if response.code == "204"
      raise Error, "METAR HTTP #{response.code}" unless response.code == "200"

      nearest(JSON.parse(response.body), latitude:, longitude:, at:)
    rescue JSON::ParserError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, EOFError => e
      raise Error, "METAR retrieval failed: #{e.class}"
    end

    def nearest(reports, latitude:, longitude:, at:)
      raise Error, "Invalid METAR response" unless reports.is_a?(Array)
      candidates = reports.filter_map do |row|
        next unless row.is_a?(Hash) && row.values_at("obsTime", "lat", "lon").all?(Numeric)
        next unless row["icaoId"].present? && row["rawOb"].present? && !row["rawOb"].match?(/\bNIL\b/)

        delta = (row["obsTime"] - at.to_i).abs
        next if delta > 3600

        distance = Observations.distance_km(latitude, longitude, row["lat"], row["lon"])
        next if distance > Observations::RADIUS_KM

        [ distance, delta, row ]
      end
      distance, _, row = candidates.min_by { |km, seconds, report| [ km, seconds, report["obsTime"] ] }
      return unless row

      { "station" => row["icaoId"], "distance_km" => distance.round(1), "at" => Time.at(row["obsTime"]).utc.iso8601,
        "raw" => row["rawOb"], "values" => decode(row) }
    end

    private

    def decode(row)
      raw = row["rawOb"].split(/\b(?:TEMPO|BECMG|RMK)\b/).first
      miles = row["visib"].to_s
      visibility = if raw.match?(/\b(?:9999|CAVOK)\b/)
        "10+"
      elsif miles.match?(/\A\d+(\.\d+)?\+?\z/)
        "#{(miles.to_f * 1.609344).round(2)}#{'+' if miles.end_with?('+')}"
      end
      { "sky" => raw.match?(/\bNCD\b/) ? "No cloud detected" : SKY[row["cover"]],
        "wind" => knots(row["wspd"]), "direction" => row["wdir"]&.to_s, "gusts" => knots(row["wgst"]),
        "temperature" => row["temp"]&.to_s, "visibility" => visibility, "qnh" => row["altim"]&.round&.to_s }.compact
    end

    def knots(value)
      (value * 1.852).round(1).to_s if value.is_a?(Numeric)
    end
  end
end
