require "json"
require "net/http"

module Weather
  # Towns and airfields suggested while a location is typed. Photon serves OpenStreetMap data and
  # accepts searches as you type, which the Nominatim service used elsewhere forbids.
  class PlaceSearch
    class Error < StandardError; end

    ENDPOINT = "https://photon.komoot.io/api/"
    MINIMUM_LENGTH = 2
    LIMIT = 6
    TAGS = %w[place:city place:town place:village place:hamlet aeroway:aerodrome aeroway:airstrip].freeze

    def initialize(cache: Rails.cache)
      @cache = cache
    end

    def call(query)
      query = query.to_s.squish.first(100)
      return [] if query.length < MINIMUM_LENGTH

      @cache.fetch("weather/places/v1/#{Digest::SHA256.hexdigest(query.downcase)}", expires_in: 1.day) { search(query) }
    end

    private

    def search(query)
      uri = URI.parse(ENDPOINT)
      uri.query = URI.encode_www_form([ [ "q", query ], [ "limit", LIMIT ], [ "lang", "en" ], *TAGS.map { |tag| [ "osm_tag", tag ] } ])
      JSON.parse(request(uri)).fetch("features").filter_map { |feature| place(feature) }.uniq { |place| place[:place_name] }
    rescue JSON::ParserError, KeyError, TypeError, ArgumentError, NoMethodError => error
      raise Error, "Place suggestions returned an invalid answer: #{error.class}"
    end

    def place(feature)
      properties = feature.fetch("properties")
      name = properties["name"].presence or return
      longitude, latitude = feature.fetch("geometry").fetch("coordinates").map { |value| Float(value) }
      area = [ properties["county"].presence || properties["state"], properties["country"] ].compact_blank.uniq.join(", ")
      { name:, area:, airfield: properties["osm_key"] == "aeroway", place_name: [ name, area ].compact_blank.join(", "), latitude:, longitude: }
    end

    def request(uri)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 2, read_timeout: 4) do |http|
        http.get(uri.request_uri, "Accept" => "application/json", "User-Agent" => Flights::OpenStreetMapReverseGeocoder::DEFAULT_USER_AGENT)
      end
      raise Error, "Place suggestions returned HTTP #{response.code}." unless response.is_a?(Net::HTTPSuccess)

      response.body
    rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => error
      raise Error, "Place suggestions failed: #{error.class}"
    end
  end
end
