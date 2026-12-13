require "test_helper"

class Weather::ForecastTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  ZONE = ActiveSupport::TimeZone["Europe/Paris"]
  Plan = Struct.new(:flown_on, :flown_at)
  Places = Struct.new(:place) { def find(_query) = place }

  setup do
    travel_to Time.utc(2026, 12, 14, 8)
    @cache = ActiveSupport::Cache::MemoryStore.new
  end

  test "a forecast is stored once and asked again when it ages" do
    forecast = build
    assert_enqueued_with(job: WeatherForecastJob, args: [ "Marnaz", nil ]) { 2.times { forecast.request_refresh } }
    assert_enqueued_jobs 1
    fill
    assert_equal "Marnaz, Haute-Savoie, France", build.place
    assert_not build.stale?
    travel Weather::Forecast::FRESH_FOR + 1.minute
    assert_predicate build, :stale?
    assert_enqueued_jobs(1) { build.request_refresh }
  end

  test "a place that is not on the map is told apart from a missing forecast" do
    assert_not build.unknown_place?
    build.refresh!(places: Places.new(nil), provider: nil)
    assert_predicate build, :unknown_place?
    assert_empty build.steps
  end

  test "a timed flight reads the step that covers its local time" do
    fill
    outlook = outlook(Date.new(2026, 12, 14), Time.utc(2000, 1, 1, 13, 30))
    assert_equal [ "Partly cloudy", "cloud-sun" ], [ outlook.label, outlook.icon ]
    assert_equal [ 6 ], outlook.temperatures
    assert_equal [ 18, "SE" ], [ outlook.wind, outlook.wind_point ]
    assert_nil outlook(Date.new(2026, 12, 30), Time.utc(2000, 1, 1, 13))
  end

  test "a flight without a time reads the whole day and its wettest moment" do
    fill
    outlook = outlook(Date.new(2026, 12, 14), nil)
    assert_nil outlook.time
    assert_equal [ "Light rain showers", "cloud-drizzle" ], [ outlook.label, outlook.icon ]
    assert_equal [ -2, 6 ], outlook.temperatures
    assert_equal 36, outlook.wind
    assert_equal 0.4, outlook.rain
    assert_nil outlook(nil, nil)
  end

  test "every kind of sky has a label and an icon" do
    { "clearsky_night" => %w[moon], "heavysnow" => %w[cloud-snow], "sleet" => %w[cloud-snow], "lightssnowshowersandthunder_day" => %w[cloud-lightning],
      "rain" => %w[cloud-rain], "somethingnew" => %w[cloud] }.each do |symbol, (icon)|
      outlook = Weather::Outlook.new([ step(12, symbol:) ], nil, ZONE)
      assert_equal icon, outlook.icon, symbol
      assert_includes ApplicationHelper::SILLAGE_ICON_PATHS, icon
    end
  end

  test "the provider answer becomes steps in km/h" do
    body = { properties: { meta: { updated_at: "2026-12-14T07:00:00Z" }, timeseries: [
      { time: "2026-12-14T09:00:00Z", data: { instant: { details: { air_temperature: 5.7, wind_speed: 10, wind_from_direction: 123.2, cloud_area_fraction: 100.0 } },
        next_1_hours: { summary: { symbol_code: "rain" }, details: { precipitation_amount: 0.8 } } } },
      { time: "2026-12-24T00:00:00Z", data: { instant: { details: { air_temperature: 5.7, wind_speed: 1 } } } } ] } }.to_json
    provider = Weather::MetNorway.new
    provider.define_singleton_method(:request) { |_uri| body }
    result = provider.fetch(latitude: 46.06356, longitude: 6.52653)
    assert_equal 1, result[:steps].size
    assert_in_delta 36, result[:steps].first[:wind]
    body = "{}"
    assert_raises(Weather::MetNorway::Error) { provider.fetch(latitude: 46.0, longitude: 6.0) }
  end

  test "the 0 °C level comes from the nearest model time" do
    body = <<~CSV
      time,station,latitude[unit="degrees_north"],longitude[unit="degrees_east"],Geopotential_height_zeroDegC_isotherm[unit="gpm"]
      2026-12-14T09:00:00Z,Grid[46.150N_6.420E],46.250,6.500,2070.56
      2026-12-14T12:00:00Z,Grid[46.150N_6.420E],46.250,6.500,NaN
    CSV
    source = Weather::FreezingLevel.new
    source.define_singleton_method(:request) { |_uri| body }
    levels = source.fetch(latitude: 46.15, longitude: 6.42)
    assert_equal({ Time.utc(2026, 12, 14, 9) => 2070.56 }, levels)
    assert_equal 2070.56, Weather::FreezingLevel.at(levels, Time.utc(2026, 12, 14, 8))
    assert_nil Weather::FreezingLevel.at(levels, Time.utc(2026, 12, 14, 12))
    assert_nil Weather::FreezingLevel.at({}, Time.utc(2026, 12, 14, 12))
    body = "<html></html>"
    assert_raises(Weather::FreezingLevel::Error) { source.fetch(latitude: 46.15, longitude: 6.42) }
  end

  test "a flight reads the 0 °C level to the nearest hundred meters" do
    fill(levels: { Time.utc(2026, 12, 14, 6) => 1616.3, Time.utc(2026, 12, 14, 12) => 2172.0, Time.utc(2026, 12, 14, 15) => 2100.8 })
    assert_equal [ 2200 ], outlook(Date.new(2026, 12, 14), Time.utc(2000, 1, 1, 13, 30)).freezing_levels
    assert_equal [ 1600, 2200 ], outlook(Date.new(2026, 12, 14), nil).freezing_levels
  end

  test "the forecast is kept when the 0 °C level is unavailable" do
    fill(levels: nil)
    outlook = outlook(Date.new(2026, 12, 14), nil)
    assert_equal [ -2, 6 ], outlook.temperatures
    assert_empty outlook.freezing_levels
  end

  test "a location becomes coordinates and is remembered" do
    answers = [ [ { name: "Marnaz", lat: "46.05", lon: "6.52", address: { county: "Haute-Savoie", country: "France" } } ].to_json, "[]" ]
    finder = Weather::PlaceFinder.new(cache: @cache, rate_limiter: ->(&block) { block.call })
    finder.define_singleton_method(:request) { |_uri| answers.shift }
    2.times { assert_equal "Marnaz, Haute-Savoie, France", finder.find(" marnaz ").name }
    assert_nil finder.find("Nowhere")
    assert_nil finder.find("")
  end

  test "a linked place is used without searching its name" do
    place = Weather::PlaceFinder::Place.new(name: "Gap-Tallard Aerodrome, France", latitude: 44.454, longitude: 6.038)
    asked = nil
    provider = Object.new
    provider.define_singleton_method(:fetch) { |**point| asked = point; { updated_at: Time.current, steps: [] } }
    Weather::Forecast.new("Gap", place:, cache: @cache).refresh!(places: nil, provider:, freezing: freezing({}))
    assert_equal({ latitude: 44.454, longitude: 6.038 }, asked)
    assert_equal place.name, Weather::Forecast.new("Gap", place:, cache: @cache).place
    assert_nil Weather::Forecast.new("Gap", cache: @cache).place
  end

  test "suggestions keep towns and airfields with their area" do
    feature = ->(name, key, **more) { { geometry: { coordinates: [ 6.5, 46.0 ] }, properties: { name:, osm_key: key, county: "Upper Savoy", country: "France", **more } } }
    body = { features: [ feature.("Marnaz", "place"), feature.("Marnaz", "place"), feature.("Gap-Tallard Aerodrome", "aeroway", county: nil, state: "PACA"), feature.(nil, "place") ] }.to_json
    search = Weather::PlaceSearch.new(cache: @cache)
    uris = []
    search.define_singleton_method(:request) { |uri| uris << uri; body }
    places = 2.times.map { search.call(" marn ") }.last
    assert_equal [ "Marnaz, Upper Savoy, France", "Gap-Tallard Aerodrome, PACA, France" ], places.pluck(:place_name)
    assert_equal [ false, true ], places.pluck(:airfield)
    assert_equal [ 46.0, 6.5 ], places.first.values_at(:latitude, :longitude)
    assert_equal 1, uris.size
    assert_includes uris.first.query, "osm_tag=aeroway%3Aaerodrome"
    assert_empty search.call("m")
    body = "oops"
    assert_raises(Weather::PlaceSearch::Error) { search.call("other") }
  end

  private

  def build = Weather::Forecast.new("Marnaz", cache: @cache)

  def freezing(levels)
    Object.new.tap { |source| source.define_singleton_method(:fetch) { |**| levels || raise(Weather::FreezingLevel::Error, "down") } }
  end

  def fill(levels: {})
    steps = [ step(6, temperature: -2.2, wind: 10.0), step(12, symbol: "partlycloudy_day", wind: 18.0),
      step(15, symbol: "lightrainshowers_day", wind: 36.0, rain: 0.4), step(22, temperature: -9.0, wind: 90.0) ]
    provider = Object.new
    provider.define_singleton_method(:fetch) { |**| { updated_at: Time.current, steps: } }
    build.refresh!(places: Places.new(Weather::PlaceFinder::Place.new("Marnaz, Haute-Savoie, France", 46.0, 6.5)), provider:, freezing: freezing(levels))
  end

  def step(hour, symbol: "cloudy", temperature: 5.8, wind: 5.0, rain: 0)
    { at: Time.utc(2026, 12, 14, hour), hours: 1, symbol:, temperature:, wind:, wind_from: 135.0, cloud: 45.0, rain: }
  end

  def outlook(day, time) = Weather::Outlook.for(Plan.new(day, time), build, ZONE)
end
