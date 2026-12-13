require "net/http"

module Weather
  # Altitude of the 0 °C isotherm above sea level, every three hours, from the NOAA GFS model.
  # MET Norway does not give it. NOAA data is public domain, read here from the Unidata server.
  class FreezingLevel
    class Error < StandardError; end

    ENDPOINT = "https://thredds.ucar.edu/thredds/ncss/grid/grib/NCEP/GFS/Global_0p25deg/Best"
    VARIABLE = "Geopotential_height_zeroDegC_isotherm"
    # A forecast further from the model time than this keeps no level.
    REACH = 90.minutes

    # Meters by time, in order.
    def fetch(latitude:, longitude:, from: Time.current)
      uri = URI.parse(ENDPOINT)
      uri.query = URI.encode_www_form(var: VARIABLE, latitude: latitude.round(4), longitude: longitude.round(4), accept: "csv",
        time_start: (from - 3.hours).utc.iso8601, time_end: (from + (Forecast::HORIZON_DAYS + 1).days).utc.iso8601)
      header, *rows = request(uri).lines(chomp: true)
      raise Error, "0 °C level returned an invalid answer." unless header.to_s.include?(VARIABLE)

      rows.filter_map { |row| read(row) }.to_h
    rescue ArgumentError, TypeError => error
      raise Error, "0 °C level returned an invalid answer: #{error.class}"
    end

    def self.at(levels, time)
      nearest = levels.keys.min_by { |entry| (entry - time).abs }
      levels[nearest] if nearest && (nearest - time).abs <= REACH
    end

    private

    def read(row)
      cells = row.split(",")
      # Missing values are written NaN.
      level = Float(cells.last, exception: false)
      [ Time.iso8601(cells.first), level ] if level
    end

    def request(uri)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 12) do |http|
        http.get(uri.request_uri, "User-Agent" => Flights::OpenStreetMapReverseGeocoder::DEFAULT_USER_AGENT)
      end
      raise Error, "0 °C level returned HTTP #{response.code}." unless response.is_a?(Net::HTTPSuccess)

      response.body
    rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => error
      raise Error, "0 °C level failed: #{error.class}"
    end
  end
end
