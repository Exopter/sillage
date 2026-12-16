require "test_helper"

class FlightWeatherFlowTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    travel_to Time.utc(2026, 12, 14, 7)
    @previous_cache, Rails.cache = Rails.cache, ActiveSupport::Cache::MemoryStore.new
    @user = users(:operator)
    @user.update!(role: "operator", first_name: "Olga", last_name: "Perez")
    wing = campaign_aircraft
    wing.installations.create!(installable: Assembly.create!(name: "Wing"), installed_at: Time.current)
    sign_in_as @user
    @campaign = FlightOperation.create!(name: "First flights", starts_on: "2026-12-14", ends_on: "2026-12-30", location: "Marnaz", aircraft: wing, mothership: "Carrier")
    @campaign.team << @user
    assign_campaign_pilot(@campaign, @user)
  end

  teardown { Rails.cache = @previous_cache }

  test "a planned flight shows its forecast as soon as the job has stored it" do
    flight = plan("2026-12-14", "13:30")
    assert_enqueued_with(job: WeatherForecastJob, args: [ "Marnaz", nil ]) { get flight_operation_path(@campaign) }
    assert_select ".flight-weather", count: 0
    store_forecast
    get state_flight_operation_path(@campaign, format: :json)
    version = response.parsed_body.fetch("weather")
    assert_predicate version, :present?

    get flight_operation_path(@campaign)
    assert_select "[data-operation-live-weather-value=?]", version
    assert_select ".flight-weather[aria-label=?]", "Forecast for #{flight.code}" do
      assert_select "strong", "Partly cloudy"
      assert_select "small", "Forecast at 13:30"
      assert_select "dd", text: /−2 °C/
      assert_select "dt", "0 °C level"
      assert_select "dd", "2200 m"
      assert_select "dd", text: /18 km\/h\s+SE/
      assert_select "[style='--wind-heading: 315deg']"
    end
    assert_select ".flight-weather-source", text: /Marnaz, France · MET Norway, updated 14 Dec, 08:00 · 0 °C level above sea level from the NOAA GFS model/

    get flight_path(flight)
    assert_select ".flight-weather", count: 1
    get preview_flights_path(id: flight.id)
    assert_select ".flight-weather", count: 1
  end

  test "only dated flights still on the ground get a forecast" do
    store_forecast
    plan("2026-12-14").update_columns(flown_on: nil, flown_at: nil) # Legacy unscheduled flight
    plan("2026-12-28")
    plan("2026-12-14").update!(status: "cancelled")
    get flight_operation_path(@campaign)
    assert_select ".flight-weather", count: 0
    assert_select ".flight-weather-later", count: 1, text: /Forecast from Sat 19 Dec/
  end

  test "nothing is asked without a flight close enough" do
    plan("2026-12-28")
    assert_no_enqueued_jobs(only: WeatherForecastJob) { get flight_operation_path(@campaign) }
  end

  test "an unknown location says what to change" do
    plan("2026-12-14")
    Weather::Forecast.new("Marnaz").refresh!(places: Struct.new(:place) { def find(_) = nil }.new, provider: nil)
    get flight_operation_path(@campaign)
    assert_select ".flight-weather-source", text: /“Marnaz” was not found/
  end

  test "the place picked in the form carries the forecast until the location is renamed" do
    get edit_flight_operation_path(@campaign)
    assert_select "[data-controller=place-search][data-place-search-url-value=?]", places_flight_operations_path
    place = { place_name: "Marnaz, Upper Savoy, France", latitude: "46.0589925", longitude: "6.5264868" }
    patch flight_operation_path(@campaign), params: { flight_operation: { location: "Marnaz", **place } }
    assert_equal 46.0589925, @campaign.reload.place.latitude
    plan("2026-12-14")
    assert_enqueued_with(job: WeatherForecastJob, args: [ "Marnaz", { name: "Marnaz, Upper Savoy, France", latitude: 46.0589925, longitude: 6.5264868 } ]) { get flight_operation_path(@campaign) }
    get edit_flight_operation_path(@campaign)
    assert_select "[data-place-search-target=linked]:not([hidden])", text: /Weather linked to Marnaz, Upper Savoy, France/

    # A browser without the script sends the previous place along with a new name.
    patch flight_operation_path(@campaign), params: { flight_operation: { location: "Elsewhere", **place } }
    assert_nil @campaign.reload.place
    patch flight_operation_path(@campaign), params: { flight_operation: { location: "Marnaz", place_name: "Marnaz", latitude: "95", longitude: "6" } }
    assert_response :unprocessable_entity
    patch flight_operation_path(@campaign), params: { flight_operation: { location: "Marnaz", place_name: "", latitude: "46", longitude: "" } }
    assert_nil @campaign.reload.latitude
  end

  test "campaigns typed before suggestions are linked only when a single place fits" do
    others = { "Viuz" => nil, "Drop zone" => nil, "Gap Tallard" => "Gap-Tallard Aerodrome, France", "Offline" => nil }.map do |location, expected|
      campaign = @campaign.dup
      campaign.update!(location:)
      [ campaign, expected ]
    end
    linked = @campaign.dup.tap { |campaign| campaign.update!(location: "Marnaz", place_name: "Picked by hand", latitude: 1, longitude: 2) }
    place = ->(name) { { place_name: name, latitude: 46.0, longitude: 6.5, name: "", area: "", airfield: false } }
    answers = { "Marnaz" => [ place.("Marnay, France"), place.("Marnaz, France") ], "Drop zone" => [ place.("Drop, Poland") ], "Viuz" => [ place.("Viuz, Savoy, France"), place.("Viuz-en-Sallaz, France") ], "Gap Tallard" => [ place.("Gap-Tallard Aerodrome, France") ] }
    search = Object.new
    search.define_singleton_method(:call) { |query| answers[query] || raise(Weather::PlaceSearch::Error, "down") }
    lines = []
    revision = @campaign.revision
    Weather::PlaceLinker.new(search:, output: ->(line) { lines << line }).call

    assert_equal [ "Marnaz, France", revision ], @campaign.reload.values_at(:place_name, :revision)
    others.each { |campaign, expected| expected ? assert_equal(expected, campaign.reload.place_name) : assert_nil(campaign.reload.place_name) }
    assert_equal "Picked by hand", linked.reload.place_name
    assert_includes lines, "Drop zone -> not linked"
    assert_includes lines, "Offline -> down"
  end

  test "place suggestions answer operators and stay quiet when the service is down" do
    places = [ { name: "Marnaz", area: "France" } ]
    search = Weather::PlaceSearch
    original = search.instance_method(:call)
    search.define_method(:call) { |query| query == "down" ? raise(Weather::PlaceSearch::Error, "down") : places }
    get places_flight_operations_path(q: "marn")
    assert_equal "Marnaz", response.parsed_body.dig("places", 0, "name")
    get places_flight_operations_path(q: "down")
    assert_response :bad_gateway
    assert_empty response.parsed_body["places"]
    @user.update!(role: "user")
    get places_flight_operations_path(q: "marn", format: :json)
    assert_response :forbidden
  ensure
    search.define_method(:call, original)
  end

  test "a landed checklist replaces the forecast and dates the observation by ascent" do
    @campaign.update!(latitude: 46.14, longitude: 6.41, place_name: "Marnaz")
    flight = plan(Date.current, "06:00")
    %w[flight_2 flight_7].each do |list|
      @campaign.checks.create!(flight:, list:, day: Date.current, item_key: @campaign.checklist.phase(list)["items"].first["id"],
        signer_name: "Pilot", signed_at: list == "flight_2" ? 20.minutes.ago : Time.current)
    end
    provider = Object.new
    provider.define_singleton_method(:fetch) do |latitude:, longitude:, at:|
      { "values" => { "temperature" => "4" }, "sources" => [ { "station" => "Local", "at" => at.iso8601,
        "distance_km" => 5, "values" => { "temperature" => "4" } } ] }
    end
    weather = Weather::Archive.new(flight.reload).capture(provider:)
    assert_equal 20.minutes.ago, Time.iso8601(weather.observation["reference_at"])
    get preview_flights_path(id: flight.id)
    assert_select "a", "Edit weather"
    assert_select "dd", "4 °C"
    assert_select ".flight-weather[aria-label^=Forecast]", count: 0
  end

  private

  def plan(day, time = "10:30")
    @user.flights.create!(flight_operation: @campaign, status: "preparation", environment: "sky", flown_on: day, flown_at: time)
  end

  def store_forecast
    place = Weather::PlaceFinder::Place.new("Marnaz, France", 46.0, 6.5)
    steps = [ { at: Time.utc(2026, 12, 14, 12), hours: 1, symbol: "partlycloudy_day", temperature: -2.1, wind: 18.0, wind_from: 135.0, cloud: 45.0, rain: 0 } ]
    provider = Object.new
    provider.define_singleton_method(:fetch) { |**| { updated_at: Time.current, steps: } }
    freezing = Object.new
    freezing.define_singleton_method(:fetch) { |**| { Time.utc(2026, 12, 14, 12) => 2172.0 } }
    Weather::Forecast.new("Marnaz").refresh!(places: Struct.new(:place) { def find(_) = place }.new(place), provider:, freezing:)
  end
end
