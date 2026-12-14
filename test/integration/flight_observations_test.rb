require "test_helper"

class FlightObservationsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @user = users(:operator)
    sign_in_as @user
    @flight = @user.flights.create!(status: "logged", location: "Viuz", flown_on: Date.current,
      started_at: 20.minutes.ago, environment: "sky")
  end

  test "a manual entry is versioned, validated and retained when an observation arrives" do
    get preview_flights_path(id: @flight.id)
    assert_select "a", "Add weather"
    get edit_flight_weather_path(@flight)
    assert_response :success
    version = css_select("input[name=version]").first["value"]
    patch flight_weather_path(@flight), params: { version:, weather: { wind: "-2" } }
    assert_response :unprocessable_entity
    assert_nil @flight.reload.flight_weather
    patch flight_weather_path(@flight), params: { version:, weather: { wind: "12", note: "On site" } }
    assert_redirected_to flight_weather_path(@flight)
    follow_redirect!
    assert_select "dd", "12 km/h"
    assert_select "summary", "Weather edits (1)"
    patch flight_weather_path(@flight), params: { version:, weather: { wind: "1" } }
    assert_response :conflict

    provider = Object.new
    provider.define_singleton_method(:fetch) do |**|
      { "values" => { "wind" => "6", "temperature" => "8" }, "sources" => [
        { "station" => "Nearby", "distance_km" => 3, "provider" => "Test", "at" => Time.current.iso8601,
          "values" => { "wind" => "6", "temperature" => "8" } } ] }
    end
    places = Object.new
    places.define_singleton_method(:find) { |_| Weather::PlaceFinder::Place.new("Viuz", 46.14, 6.41) }
    archive = Weather::Archive.new(@flight.reload)
    weather = archive.capture(provider:, places:)
    assert_equal "12", weather.values["wind"]
    assert_equal "6", weather.observation.dig("values", "wind")
    assert_nil archive.capture(provider: nil)
    get flight_weather_path(@flight)
    assert_select "dt", "Wind · edited"
    assert_select "dd", "8 °C"
    assert_select "summary", /Nearby/
    assert_equal @user.id, weather.revisions.first["author_id"]
    FlightWeatherJob.perform_now
    assert_not enqueued_jobs.any? { |job| job[:job] == FlightWeatherJob && job[:args] == [ @flight.id ] }
  end

  test "only visible landed outdoor flights permit weather edits" do
    assert_enqueued_with(job: FlightWeatherJob, args: [ @flight.id ]) { FlightWeatherJob.perform_now }
    @flight.update!(environment: "tunnel")
    get edit_flight_weather_path(@flight)
    assert_response :forbidden
    @flight.update!(environment: "sky", status: "preparation")
    get flight_weather_path(@flight)
    assert_response :forbidden
    @flight.update!(status: "logged", user: users(:julien), visibility: "private")
    get flight_weather_path(@flight)
    assert_response :not_found
  end

  test "nearest available fields from six minute readings, never beyond ten kilometres" do
    travel_to Time.utc(2026, 12, 14, 12)
    provider = Weather::Observations.new
    provider.define_singleton_method(:stations) do
      [ 46.10, 46.12, 46.15 ].map { |lat| { lat:, lon: 6.4, id: lat.to_s } }
    end
    provider.define_singleton_method(:request) do |url|
      raise "outside radius" if url.include?("46.15")
      cells = if url.include?("46.1&")
        '<td data-field="t">3.5 °C</td>'
      else
        '<td data-field="t">4 °C</td><td data-field="ff">5 km/h (8 km/h)<i style="--fa-rotate-angle: 290deg;"></i></td>'
      end
      %(<table><tr data-freq="6min"><th>10:30</th>#{cells}</tr></table>)
    end
    report = provider.fetch(latitude: 46.04, longitude: 6.4, at: Time.utc(2026, 12, 14, 9, 27))
    assert_equal({ "temperature" => "3.5", "wind" => "5", "gusts" => "8", "direction" => "110" }, report["values"])
    assert_equal 2, report["sources"].size
    assert_equal "2026-12-14T09:30:00Z", report["sources"].first["at"]
  end

  test "METAR rejects distant or old reports and preserves variable wind" do
    now = Time.current
    row = { "icaoId" => "LSGG", "lat" => 46.248, "lon" => 6.128, "obsTime" => now.to_i,
      "rawOb" => "METAR LSGG VRB03KT 9999 NCD", "wdir" => "VRB", "wspd" => 3 }
    provider = Weather::Metar.new
    assert_nil provider.nearest([ row ], latitude: 46.1477, longitude: 6.41, at: now)
    assert_nil provider.nearest([ row ], latitude: 46.24, longitude: 6.13, at: now - 2.hours)
    report = provider.nearest([ row ], latitude: 46.24, longitude: 6.13, at: now)
    assert_equal "VRB", report["values"]["direction"]
    assert_equal "10+", report["values"]["visibility"]
  end
end
