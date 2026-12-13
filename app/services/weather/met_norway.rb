require "json"
require "net/http"

module Weather
  # Global point forecast, about nine days ahead: hourly at first, then every six hours.
  # Data from MET Norway under CC BY 4.0: screens showing it must credit the source.
  class MetNorway
    class Error < StandardError; end

    ENDPOINT = "https://api.met.no/weatherapi/locationforecast/2.0/compact"

    def fetch(latitude:, longitude:)
      uri = URI.parse(ENDPOINT)
      # The service refuses more than four decimals.
      uri.query = URI.encode_www_form(lat: latitude.round(4), lon: longitude.round(4))
      properties = JSON.parse(request(uri)).fetch("properties")
      { updated_at: Time.iso8601(properties.dig("meta", "updated_at")), steps: properties.fetch("timeseries").filter_map { |entry| step(entry) } }
    rescue JSON::ParserError, KeyError, ArgumentError, TypeError, NoMethodError => error
      raise Error, "Forecast returned an invalid answer: #{error.class}"
    end

    private

    def step(entry)
      data = entry.fetch("data")
      hours = [ 1, 6 ].find { |length| data.key?("next_#{length}_hours") }
      return unless hours

      now, ahead = data.fetch("instant").fetch("details"), data.fetch("next_#{hours}_hours")
      { at: Time.iso8601(entry.fetch("time")), hours:, symbol: ahead.fetch("summary").fetch("symbol_code"),
        temperature: now.fetch("air_temperature"), wind: now.fetch("wind_speed") * 3.6, wind_from: now["wind_from_direction"],
        cloud: now["cloud_area_fraction"], rain: ahead.dig("details", "precipitation_amount") || 0 }
    end

    def request(uri)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 8) do |http|
        http.get(uri.request_uri, "Accept" => "application/json", "User-Agent" => Flights::OpenStreetMapReverseGeocoder::DEFAULT_USER_AGENT)
      end
      raise Error, "Forecast returned HTTP #{response.code}." unless response.is_a?(Net::HTTPSuccess)

      response.body
    rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => error
      raise Error, "Forecast failed: #{error.class}"
    end
  end
end
