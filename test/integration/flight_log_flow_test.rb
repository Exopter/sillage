require "test_helper"

class FlightLogFlowTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @owner = users(:julien)
    sign_in_as @owner
  end

  test "new flight offers preparation and logging with browser context" do
    get flights_path, params: { q: "Bouloc" }
    assert_select ".exds-browser-create summary", text: /New flight/
    assert_select ".exds-browser-create-options a[href=?]", new_flight_path(q: "Bouloc", intent: "prepare"), text: "Prepare a flight"
    assert_select ".exds-browser-create-options a[href=?]", new_flight_path(q: "Bouloc", intent: "log"), text: "Log a flight"
  end

  test "preparation accepts incomplete details and stays in preparation when edited" do
    get new_flight_path(intent: "prepare")
    assert_response :success
    assert_select "#flight-panel-title", text: "Prepare a flight"
    assert_select "input[name=intent][value=prepare]"
    assert_select "input[name='flight[flown_on]'][required], input[name='flight[location]'][required]", count: 0
    assert_select "input[name='flight[flown_on]'][value]", count: 0
    assert_select "input[name='flight[flown_at]'][data-controller=local-time]", count: 0
    assert_select "input[type=submit][value='Create flight']"

    assert_difference "Flight.count" do
      post flights_path, params: { intent: "prepare", flight: { description: "Upcoming flight" } }
    end
    flight = @owner.flights.order(:id).last
    assert flight.preparation?
    assert_nil flight.flown_on
    assert_nil flight.flown_at
    assert_nil flight.location

    patch flight_path(flight), params: { intent: "prepare", flight: { location: "", flown_on: "" } }
    assert_response :redirect
    assert flight.reload.preparation?
    assert_nil flight.flown_on
    get flight_path(flight)
    assert_select ".flight-replay-page a[href=?]", edit_flight_path(flight, intent: "log"), count: 0
    assert_select ".flight-replay-header a[aria-label='Edit flight'][href=?]", edit_flight_path(flight), count: 1
  end

  test "logging requires date and location and keeps the local time default" do
    get new_flight_path(intent: "log")
    assert_select "#flight-panel-title", text: "Log a flight"
    assert_select "input[name=intent][value=log]"
    assert_select "input[name='flight[flown_on]'][required]"
    assert_select "input[name='flight[location]'][required]"
    assert_select "input[name='flight[flown_at]'][data-controller=local-time]"
    assert_select "input[type=submit][value='Log flight']"

    post flights_path, params: { intent: "log", flight: { description: "Missing details", flown_at: "14:35" } }
    assert_response :unprocessable_entity
    assert_select "input[name=intent][value=log]"
    assert_select "input[name='flight[flown_at]']" do |inputs|
      assert_match(/\A14:35(?::00(?:\.0+)?)?\z/, inputs.first["value"])
    end
    assert_select "input[name='flight[flown_at]'][data-controller=local-time]", count: 0
  end

  test "saving a date without a time keeps the recorded time and the browser order" do
    earlier = @owner.flights.create!(started_at: Time.utc(2026, 11, 16, 9, 14))
    later = @owner.flights.create!(started_at: Time.utc(2026, 11, 16, 16, 12))
    # The flight form resubmits the derived date with an empty time when another field changes.
    patch flight_path(later), params: { flight: { flown_on: "2026-11-16", flown_at: "", location: "Tunnel" } }
    assert_response :redirect
    assert later.reload.time_from_recording?
    assert_equal ApplicationController.helpers.logbook_date(@owner.flights.create!(started_at: later.started_at)),
      ApplicationController.helpers.logbook_date(later)
    entries = Flights::Logbook.new(user: @owner, filter: "flights").page(1)
    assert_operator entries.index(later), :<, entries.index(earlier)
    later.update!(flown_on: Date.new(2026, 11, 10))
    assert_not later.time_from_recording?
    assert_equal "10 Nov 2026", ApplicationController.helpers.logbook_date(later)
  end

  test "the flight preview edits pilot, date and location in place" do
    flight = @owner.flights.create!(status: "review", started_at: Time.utc(2026, 11, 16, 16, 12), location: "Tunnel")
    get flights_path(selected: "flight:#{flight.id}")
    assert_select "#flight-preview details.exds-inline-edit", count: 4
    assert_select "#flight-preview details.exds-inline-edit select[name='flight[environment]']", count: 1
    assert_select "#flight-preview details.exds-inline-edit form[data-turbo-frame='flight-browser'] select[name='flight[pilot_id]']", count: 1
    assert_select "#flight-preview details.exds-inline-edit input[name='flight[location]'][value='Tunnel']", count: 1
    # Changing the pilot alone leaves the recorded date and time untouched.
    patch flight_path(flight), params: { intent: "log", return_to_browser: "1", flight: { pilot_id: @owner.id } }
    assert_redirected_to flights_path(selected: "flight:#{flight.id}")
    assert_nil flight.reload.flown_on
    patch flight_path(flight), params: { intent: "log", return_to_browser: "1", flight: { location: "Inclined Slovenia" } }
    assert_equal "Inclined Slovenia", flight.reload.location
  end

  test "preparation can be logged only after required details are supplied" do
    flight = @owner.flights.create!(status: "preparation", description: "Upcoming flight")
    [ flight_path(flight), preview_flights_path(id: flight.id) ].each do |path|
      get path
      assert_select ".exds-browser-preview-menu a[href=?]", edit_flight_path(flight, intent: "complete"), text: "Mark as completed"
    end
    get edit_flight_path(flight, intent: "complete")
    assert_select "#flight-panel-title", text: "Mark as completed"
    assert_select "input[name=intent][value=complete]"
    assert_select "input[name='flight[flown_on]'][required]"
    assert_select "input[type=submit][value='Mark as completed']"

    patch flight_path(flight), params: { intent: "complete", return_to_browser: "1", flight: { flown_on: "", location: "" } }
    assert_response :unprocessable_entity
    assert flight.reload.preparation?
    assert_select "input[name=intent][value=complete]"

    patch flight_path(flight), params: { intent: "complete", flight: { flown_on: "2026-11-15", location: "Bouloc", flown_at: "14:35" } }
    assert_response :redirect
    assert flight.reload.logged?
    assert_equal Date.new(2026, 11, 15), flight.flown_on
    assert_equal "14:35", flight.flown_at.strftime("%H:%M")
  end

  test "preparation validation preserves intent and entered details" do
    post flights_path, params: { intent: "prepare", flight: { flown_at: "invalid", description: "Upcoming flight" } }
    assert_response :unprocessable_entity
    assert_select "#flight-panel-title", text: "Prepare a flight"
    assert_select "input[name=intent][value=prepare]"
    assert_select "input[name='flight[description]'][value='Upcoming flight']"
    assert_select "input[name='flight[location]'][required]", count: 0
  end

  test "location suggestions reuse visible flight locations without exposing private flights" do
    first = log_entry(location: "Bouloc")
    log_entry(location: "Bouloc")
    log_entry(location: "  Bouloc  ")
    users(:operator).flights.create!(status: "preparation", location: "Private airfield")
    users(:operator).flights.create!(status: "preparation", location: "Shared airfield", visibility: "team")

    [ new_flight_path, edit_flight_path(first) ].each do |path|
      get path
      assert_response :success
      assert_select "input[name='flight[location]'][role='combobox'][aria-controls='flight-location-suggestions'][aria-describedby='flight-location-help']"
      assert_select "#flight-location-suggestions button[role=option]", text: "Bouloc", count: 1
      assert_select "#flight-location-suggestions button[role=option]", text: "Shared airfield"
      assert_select "#flight-location-suggestions button[role=option]", text: "Private airfield", count: 0
    end

    post flights_path, params: { flight: { location: "New drop zone" } }
    assert_response :unprocessable_entity
    assert_select "input[name='flight[location]'][value='New drop zone']"
    assert_select "#flight-location-suggestions button[role=option]", text: "Bouloc"

    assert_difference "Flight.count" do
      post flights_path, params: { flight: { flown_on: "2026-11-15", location: "New drop zone" } }
    end
    assert_equal "New drop zone", @owner.flights.order(:id).last.location
  end

  test "date and location alone create a complete log entry" do
    get new_flight_path
    assert_select "input[name='flight[flown_on]'][required]"
    assert_select "input[name='flight[location]'][required]"
    assert_select "input[name='flight[name]']", count: 0
    assert_select "select[name='flight[aircraft_id]'][required]", count: 0
    assert_select "select[name='flight[fdr_id]'][required]", count: 0
    assert_difference "Flight.count" do
      post flights_path, params: { flight: { flown_on: "2025-06-15", location: "Bouloc" } }
    end
    flight = @owner.flights.order(:created_at).last
    assert flight.logged?
    assert_match(/\AP#{flight.pilot_id}-S\d+\z/, flight.code)
    assert_nil flight.aircraft
    assert_nil flight.fdr
    assert_nil flight.description
    assert_nil flight.started_at
    assert_nil flight.flown_at
    assert_redirected_to flights_path(selected: "flight:#{flight.id}")
    follow_redirect!
    assert_select ".exds-browser-preview-heading h2", flight.title
    assert_select ".exds-browser-preview-actions a[href=?]", flight_path(flight), text: /Open flight/
    assert_select "textarea[name='flight_comment[body]']"
    assert_select "a", text: /Start Signal|Import data|Run preflight/, count: 0
    assert_select ".exds-browser-map", count: 0
    assert_not_includes response.body, "Preparation"
    assert_not_includes response.body, "No recorded route"
  end

  test "date and location are both required and validation retains the initial comment" do
    [ { location: "Bouloc" }, { flown_on: "2026-10-18", location: "  " }, { flown_on: "invalid", location: "Bouloc" } ].each do |attributes|
      assert_no_difference "Flight.count" do
        post flights_path, params: { flight: attributes.merge(initial_comment: "Keep this observation") }
      end
      assert_response :unprocessable_entity
      assert_select "textarea[name='flight[initial_comment]']", text: "Keep this observation"
    end
  end

  test "the FDR is deduced from the aircraft installation and enables acquisition" do
    flight = log_entry
    fdr = create_exofdr_assembly
    spare = create_exofdr_assembly
    pilatus = aircraft(:pilatus)
    Installation.create!(aircraft: pilatus, installable: fdr, installed_at: 1.hour.ago)
    # The FDR cannot be chosen: a posted one is ignored.
    patch flight_path(flight), params: { flight: { fdr_id: spare.id } }
    assert_nil flight.reload.fdr
    patch flight_path(flight), params: { flight: { aircraft_id: pilatus.id } }
    assert_equal fdr, flight.reload.fdr
    # A later installation change leaves the recorded FDR of this flight alone.
    Installation.active.find_by!(installable: fdr).remove!
    Installation.create!(aircraft: pilatus, installable: spare, installed_at: 1.minute.ago)
    patch flight_path(flight), params: { flight: { description: "Unchanged aircraft" } }
    assert_equal fdr, flight.reload.fdr
    assert_equal spare, log_entry(aircraft: pilatus).fdr
    # Without an aircraft there is no FDR.
    other = log_entry(aircraft: pilatus)
    other.update!(aircraft: nil)
    assert_nil other.fdr
    get preview_flights_path(id: flight.id)
    assert_select "select[name='flight[fdr_id]']", count: 0
    assert_select "a[href=?]", new_flight_import_path(flight_id: flight.id)
    assert_select "a[href=?]", signal_path(flight_id: flight.id), count: 0
    recorder = create_embedded_controller(assembly: fdr, device_id: "ECU-112233445566")
    session = Signal::StartSession.new(device_id: recorder.device_id, user: @owner, flight_id: flight.id).call
    assert_equal flight, session.flight
    assert_equal Date.new(2026, 10, 18), flight.reload.flown_on
  end

  test "aircraft alone does not enable recording controls" do
    flight = log_entry(aircraft: aircraft(:pilatus))
    get preview_flights_path(id: flight.id)
    assert_select "dd", text: aircraft(:pilatus).display_name
    assert_select "a", text: /Start Signal|Import data|Run preflight/, count: 0
    assert_raises Signal::StartSession::InvalidFlight do
      Signal::StartSession.new(device_id: signal_recorder.device_id, user: @owner, flight_id: flight.id).call
    end
    assert_no_difference "FlightImport.count" do
      post flight_imports_path, params: { flight_import: { target_flight_id: flight.id, import_type: "exofdr",
        source_files: [ fixture_file_upload("flysight_v2/TRACK.CSV", "text/csv") ] } }, as: :html
    end
  end

  test "a FlySight upload completes the selected standalone plan only after import" do
    flight = @owner.flights.create!(status: "preparation", location: "Bouloc")
    get new_flight_import_path(flight_id: flight.id)
    assert_select "input[value=flysight][checked]"
    assert_select "input[value=exofdr][disabled]"
    assert_no_difference "Flight.count" do
      post flight_imports_path, params: { flight_import: { target_flight_id: flight.id, import_type: "flysight",
        source_files: [ fixture_file_upload("flysight_v2/TRACK.CSV", "text/csv"), fixture_file_upload("flysight_v2/SENSOR.CSV", "text/csv") ] } }
      assert_response :redirect
      assert_equal "planned", flight.reload.operational_status
      perform_enqueued_jobs only: FlySightImportJob
    end
    assert_equal "completed", flight.reload.operational_status
    assert_equal flight, flight.flight_import.target_flight
  end

  test "a tunnel plan can be completed once without a location or recording" do
    flight = @owner.flights.create!(status: "preparation", environment: "tunnel")
    patch flight_path(flight), params: { intent: "complete", flight: { flown_on: Date.current } }
    assert_response :redirect
    assert_equal "completed", flight.reload.operational_status
    patch flight_path(flight), params: { intent: "complete", flight: { flown_on: Date.yesterday } }
    assert_response :forbidden
    assert_equal Date.current, flight.reload.flown_on
  end

  test "a recording preserves log metadata and optional aircraft" do
    fdr = create_exofdr_assembly
    flight = log_entry(fdr:, description: "Canopy test", initial_comment: "Keep my observation", flown_at: "14:35")
    comment = flight.comments.sole
    code = flight.code
    post flight_imports_path, params: { flight_import: { target_flight_id: flight.id, import_type: "flysight",
      source_files: [ fixture_file_upload("flysight_v2/TRACK.CSV", "text/csv"), fixture_file_upload("flysight_v2/SENSOR.CSV", "text/csv") ] } }
    assert_response :redirect
    perform_enqueued_jobs only: FlySightImportJob
    flight.reload
    assert flight.analysed?
    assert_equal code, flight.code
    assert_equal "Canopy test", flight.description
    assert_equal comment, flight.comments.sole
    assert_equal "Keep my observation", comment.reload.body
    assert_equal "Bouloc", flight.location
    assert_equal Date.new(2026, 10, 18), flight.flown_on
    assert_equal "14:35", flight.flown_at.strftime("%H:%M")
    assert_nil flight.aircraft
    assert_equal fdr, flight.fdr
    assert flight.track_points.exists?
    assert flight.started_at
  end

  test "log entries are ordered by flight date rather than entry creation date" do
    older = log_entry(flown_on: "2024-01-01")
    newer = log_entry(flown_on: "2025-01-01")
    older.update_columns(created_at: 1.day.from_now)
    results = Flights::Logbook.new(user: @owner, filter: "flights").page(1)
    assert_operator results.index(newer), :<, results.index(older)
  end

  test "generic assemblies cannot be linked as an FDR and descriptions can be cleared" do
    flight = log_entry(description: "Old name")
    generic = Assembly.create!(name: "Generic equipment")
    flight.fdr = generic
    assert_not flight.valid?
    assert_includes flight.errors[:fdr], "must be an ExoFDR"
    flight.reload
    patch flight_path(flight), params: { flight: { description: "" } }
    assert_response :redirect
    assert_equal "", flight.reload.description
  end

  private

  test "a logged flight always carries a video section where whoever sees it adds a video" do
    flight = log_entry
    share_flight(flight, with: users(:operator))
    preview = preview_flights_path(id: flight.id)
    get preview
    assert_response :success
    assert_select ".exds-comments + section[aria-label='Flight videos']" do
      assert_select ".exds-comments-heading", text: "Videos"
      assert_select "p.video-status", text: I18n.t("flights.video.log_empty")
      assert_select "form.video-upload-form[action='#{flight_path(flight)}'] input[type='file'][name='flight[video_upload]']", 1
      assert_select "form.video-upload-form span", text: "Add video"
    end

    assert_enqueued_with(job: FlightVideoProcessingJob) do
      patch flight_path(flight), params: { flight: { video_upload: fixture_file_upload("sample.mp4", "video/mp4") } }, headers: { "Accept" => "application/json" }
    end
    assert_response :success
    assert_equal flight_path(flight), response.parsed_body.fetch("redirect_url")
    get preview
    assert_select "section[aria-label='Flight videos'] p.video-status", text: I18n.t("flights.video.processing")

    flight.video.attach(io: StringIO.new("0123456789"), filename: "own.mp4", content_type: "video/mp4", identify: false)
    flight.update!(video_processing_status: "ready")
    get preview
    assert_select "section[aria-label='Flight videos']" do
      assert_select ".exds-comments-heading", text: "Videos1"
      assert_select "[data-controller='video-source'] video.flight-video[src=?]", attachment_path(flight.video.attachment)
      assert_select ".video-player-bar", 0
      assert_select "form.video-upload-form span", text: "Replace video"
    end

    sign_in_as users(:operator)
    get preview
    assert_select "section[aria-label='Flight videos'] video.flight-video", 1
    assert_select "section[aria-label='Flight videos'] form.video-upload-form", 1
  end

  test "a logged flight opens as a flight page like any other" do
    flight = log_entry
    share_flight(flight, with: users(:operator))
    assert_not flight.logbook_view?
    get flights_path(selected: "flight:#{flight.id}")
    assert_select ".exds-browser-preview-actions a[href=?]", flight_path(flight), text: /Open flight/

    get flight_path(flight)
    assert_response :success
    assert_select "[data-controller='flight-viewer']"
    assert_select ".flight-record-tabs a", text: "Pilot log"
    assert_select "section.analysis-mode-banner[aria-label='No recording']" do
      assert_select "a", count: 0
    end
    assert_select "section.video-sync form.video-upload-form[action='#{flight_path(flight)}']", 1

    sign_in_as users(:operator)
    get flight_path(flight)
    assert_response :success
    assert_select "section.video-sync form.video-upload-form[action='#{flight_path(flight)}']", 1
    assert_select "form.details-form[action='#{flight_path(flight)}']", 1
  end

  test "preparing from the browser returns a matching frame with the flight selected" do
    post flights_path, params: { intent: "prepare", return_to_browser: "1", flight: { description: "Field test" } },
      headers: { "Turbo-Frame" => "flight-browser" }
    flight = @owner.flights.order(:id).last
    assert_redirected_to flights_path(selected: "flight:#{flight.id}")
    follow_redirect!
    assert_select "turbo-frame#flight-browser #flight-preview a[href=?]", flight_path(flight), text: /Open flight/
  end

  test "every flight without a replay opens a standalone page from either browser action" do
    %w[preparation cancelled review processing].each do |status|
      flight = @owner.flights.create!(status: status, description: "Field test")
      get flights_path(selected: "flight:#{flight.id}", q: "Field test")
      url = flight_path(flight, q: "Field test")
      assert_select ".exds-browser-entry-link[data-open-url=?]", url
      assert_select ".exds-browser-preview-actions a[href=?][data-turbo-frame='_top']", url, text: /Open flight/
      get url
      assert_response :success
      assert_select "turbo-frame#flight-browser, [data-controller='flight-viewer']", count: 0
      assert_select ".flight-replay-header a[href=?]", flights_path(q: "Field test", selected: "flight:#{flight.id}")
      assert_select ".flight-replay-page section[aria-label='Flight videos']"
      assert_select ".flight-replay-page section[aria-label='Flight equipment']"
    end
  end

  def log_entry(**attributes)
    @owner.flights.create!({ status: "logged", flown_on: "2026-10-18", location: "Bouloc" }.merge(attributes))
  end
end
