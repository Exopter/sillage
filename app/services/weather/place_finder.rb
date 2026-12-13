require "json"
require "net/http"

module Weather
  # Coordinates of a campaign location typed as free text, from the same OpenStreetMap service as landing points.
  class PlaceFinder
    class Error < StandardError; end

    Place = Data.define(:name, :latitude, :longitude)
    CACHE_DURATION = 30.days
    Geocoder = Flights::OpenStreetMapReverseGeocoder

    def initialize(cache: Rails.cache, rate_limiter: Geocoder.method(:within_rate_limit))
      @cache, @rate_limiter = cache, rate_limiter
    end

    def find(query)
      query = query.to_s.squish
      return if query.blank?

      key = "weather/place/v1/#{Digest::SHA256.hexdigest(query.downcase)}"
      attributes = @cache.fetch(key, expires_in: CACHE_DURATION, skip_nil: true) { search(query) }
      Place.new(**attributes) if attributes
    end

    private

    def search(query)
      uri = URI.parse(ENV["NOMINATIM_SEARCH_URL"].presence || Geocoder::DEFAULT_SEARCH_ENDPOINT)
      uri.query = URI.encode_www_form(format: "jsonv2", q: query, limit: 1, addressdetails: 1,
        "accept-language": ENV["NOMINATIM_LANGUAGE"].presence || "en")
      result = JSON.parse(@rate_limiter.call { request(uri) }).first
      return unless result

      address = result["address"].to_h
      name = [ result["name"].presence || query, address["county"] || address["state"], address["country"] ].compact_blank.uniq.join(", ")
      { name:, latitude: Float(result["lat"]), longitude: Float(result["lon"]) }
    rescue JSON::ParserError, ArgumentError, TypeError, NoMethodError => error
      raise Error, "Place search returned an invalid answer: #{error.class}"
    end

    def request(uri)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 2, read_timeout: 4) do |http|
        http.get(uri.request_uri, "Accept" => "application/json",
          "User-Agent" => ENV["NOMINATIM_USER_AGENT"].presence || Geocoder::DEFAULT_USER_AGENT)
      end
      raise Error, "Place search returned HTTP #{response.code}." unless response.is_a?(Net::HTTPSuccess)

      response.body
    rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => error
      raise Error, "Place search failed: #{error.class}"
    end
  end
end
