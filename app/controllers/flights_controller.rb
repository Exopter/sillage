class FlightsController < ApplicationController
  include Pagination
  include FlightBrowser

  before_action :set_flight, only: [ :show, :edit, :update, :destroy ]
  before_action :disable_caching
  before_action :check_completion, only: %i[edit update]

  def index
    if params[:recording].present?
      @flight_import = FlightImport.accessible_to(Current.user).find(params[:recording])
      @recording_flights = @flight_import.flights.includes(pilot: :avatar_attachment).recent
      if @flight_import.imported? && !@flight_import.set_aside? && @recording_flights.one?
        redirect_to @recording_flights.first
        return
      end
    end
    load_browser(panel: (@flight_import ? "recording" : nil))
  end

  def preview
    load_browser_context
    @selected_entry = if params[:kind] == "import"
      FlightImport.accessible_to(Current.user).find(params[:id])
    else
      Flight.visible_to(Current.user).includes(:aircraft, :fdr, pilot: :avatar_attachment, folder: :memberships).find(params[:id])
    end
    @destination_folders = FlightFolder.contributable_to(Current.user).ordered
    @preview_points = Flights::RoutePreview.call(@selected_entry)
    @preview_videos = @selected_entry.is_a?(Flight) ? @selected_entry.tunnel_videos.ready.with_attached_file.playback_order.select(&:ready?) : []
    @selected_entry.flight_operation&.request_forecast if @selected_entry.is_a?(Flight)
    render partial: "flights/browser_preview", locals: { entry: @selected_entry }
  end

  def new
    status = params[:intent] == "prepare" ? "preparation" : "logged"
    @flight = Current.user.flights.new(pilot: Current.user, status:, flown_on: (Date.current if status == "logged"),
      environment: params[:environment].presence_in(Flight::ENVIRONMENTS) || Current.user.flights.order(:id).last&.environment || "sky")
    if can_manage_operations? && params[:flight_operation_id].present?
      operation = FlightOperation.open.find(params[:flight_operation_id])
      @flight.assign_attributes(flight_operation: operation, aircraft: operation.aircraft, location: operation.location,
        pilot: operation.pilot, flown_on: operation.today.clamp(operation.starts_on, operation.ends_on), environment: operation.environment)
    end
    load_browser(panel: "new")
    @flight.folder = @folder if !@flight.flight_operation_id && @folder&.contributable_by?(Current.user)
    load_form_options
  end

  def create
    attributes = flight_params
    prepare_manual_location(attributes)
    status = params[:intent] == "prepare" ? "preparation" : "logged"
    @flight = Current.user.flights.new(attributes.merge(status:))
    @flight.campaign_event_actor = Current.user

    saved = Flight.transaction do
      @flight.flight_operation&.lock!
      @flight.save
    end
    if saved
      @flight.capture_configuration!
      context = params[:return_to_browser] == "1" ? browser_return_parameters : {}
      if @flight.flight_operation_id && !@flight.visible_to?(Current.user)
        return redirect_to flight_operation_path(@flight.flight_operation, anchor: "flights"), notice: "Flight saved."
      end
      destination = if @flight.preparation? && !turbo_frame_request?
        flight_path(@flight, **context)
      else
        flights_path(**context, selected: "flight:#{@flight.id}")
      end
      redirect_to destination, notice: (@flight.preparation? ? "Flight prepared." : "Flight logged.")
    else
      load_browser(panel: "new")
      load_form_options
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    load_browser(panel: "edit", focus: @flight)
    load_form_options
  end

  def show
    if request.format.csv?
      return head :not_found unless @flight.raw_samples?

      filename = "#{@flight.code}-raw-data.csv"
      response.headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(disposition: "attachment", filename:)
      response.headers["Last-Modified"] = @flight.updated_at.httpdate
      self.content_type = "text/csv; charset=utf-8"
      self.response_body = Flights::RawDataCsv.new(@flight)
      return
    end

    if @flight.logbook_view?
      @flight.flight_operation&.request_forecast
      load_browser_context
      render :preparation
      return
    end

    load_form_options
    # Authorize on every request; cache only derived telemetry, never permissions or HTML.
    @telemetry_version = Flights::ProcessedTrack.version(@flight)
    payload = Rails.cache.fetch([ "flight-replay-quality", Flights::TrackQuality::VERSION, @flight.cache_key_with_version, @telemetry_version ], expires_in: 30.minutes) { replay_payload }
    @sensor_counts, @flight_analysis, @analysis, @visualization_points, @visualization_sensors, @bounds, @track_quality = payload
    @cesium_ion_token = cesium_ion_token
    @radio_histories = can_access_signal? ? Signal::RadioHistory.for_flight(@flight) : []
    @radio_signal = Signal::RadioHistory.ground_signal_for(@flight, histories: @radio_histories)
    @analysis_debrief = @flight.flight_debriefs.where.not(flight_comment_id: nil).order(:created_at, :id).last
    @raw_binaries = @flight.raw_binaries_for(Current.user)
    @imu_quality_events = @flight.operator_events.where("metadata ->> 'source' = ?", "imu_health").order(occurred_at: :desc, id: :desc).to_a
    @imu_checks = @flight.imu_checks.recent.limit(10).to_a
  end

  def update
    attributes = flight_params
    prepare_manual_location(attributes, current_location: @flight.location)
    requested_status = attributes.delete(:status)
    return cancel_flight if requested_status == "cancelled"
    video_upload = attributes.delete(:video_upload)

    if video_upload.present? && !video_upload?(video_upload)
      respond_to_upload_failure(t(".video_invalid"))
      return
    end

    saved = if @logging_preparation
      @flight.with_lock do
        return head :forbidden unless @flight.manually_completable? && attributes[:flight_operation_id].blank?

        save_flight_changes(attributes)
      end
    else
      save_flight_changes(attributes)
    end
    if saved
      @flight.capture_configuration!(replace: true) if @flight.saved_change_to_aircraft_id?
      enqueue_video_processing(video_upload) if video_upload.present?
      destination = if !@flight.visible_to?(Current.user)
        flights_path(**browser_return_parameters)
      elsif params[:return_to_browser] == "1"
        flights_path(**browser_return_parameters, selected: "flight:#{@flight.id}")
      else
        flight_path(@flight)
      end
      respond_to_upload_success(destination, t(".success"))
    else
      respond_to_upload_failure(@flight.errors.full_messages.to_sentence)
    end
  end

  def destroy
    Flights::DeleteRecording.new(flight: @flight).call
    # Deleted from the flight browser: return to the folder, filter and search it was opened from.
    redirect_to (params[:browser].present? ? selection_return_path : flights_path), status: :see_other, notice: t(".success")
  rescue ActiveJob::EnqueueError
    redirect_to @flight, alert: "The flight could not be deleted. Please try again."
  end

  def bulk_destroy
    count = Flights::DeleteSelection.new(user: Current.user, entries: params[:entries]).call
    redirect_to selection_return_path, status: :see_other, notice: "#{count} #{'entry'.pluralize(count)} deleted."
  rescue Flights::DeleteSelection::InvalidSelection => error
    redirect_to selection_return_path, status: :see_other, alert: error.message
  rescue ActiveJob::EnqueueError
    redirect_to selection_return_path, status: :see_other, alert: "The selection could not be deleted. Please try again."
  end

  def bulk_action
    return bulk_destroy if params[:operation] == "delete"
    unless params[:operation] == "move"
      redirect_to selection_return_path, status: :see_other, alert: "Choose a selection action."
      return
    end

    count = Flights::MoveSelection.new(user: Current.user, entries: params[:entries], folder_id: params[:destination_folder_id]).call
    redirect_to selection_return_path, status: :see_other, notice: "#{count} #{'flight'.pluralize(count)} moved."
  rescue Flights::MoveSelection::InvalidSelection => error
    redirect_to selection_return_path, status: :see_other, alert: error.message
  end

  # Opens the edit panel for the ticked flights, or for every flight of the list.
  def bulk_edit
    load_browser(panel: "bulk_edit")
    @bulk_scope = params[:scope] == "all" ? "all" : "page"
    @bulk_ids = selected_flight_ids
    @bulk_flights = Flight.where(id: @bulk_ids).includes(:pilot, :aircraft, :folder).to_a
    load_form_options
  rescue Flights::Selection::Invalid => error
    redirect_to selection_return_path, status: :see_other, alert: error.message
  end

  def bulk_update
    changes = params.fetch(:changes, {}).permit(:pilot_id, :aircraft_id, :location, :flown_on, :folder_id, :environment)
    result = Flights::EditSelection.new(user: Current.user, flight_ids: selected_flight_ids, changes:).call
    notice = "#{result.updated} #{'flight'.pluralize(result.updated)} updated."
    notice += " #{result.unchanged} already matched." if result.unchanged.positive?
    if result.skipped.any?
      redirect_to selection_return_path, status: :see_other, alert: "#{notice} Skipped: #{result.skipped.first(10).to_sentence}#{' and more' if result.skipped.size > 10}."
    else
      redirect_to selection_return_path, status: :see_other, notice:
    end
  rescue Flights::Selection::Invalid, Flights::EditSelection::Invalid => error
    redirect_to selection_return_path, status: :see_other, alert: error.message
  end

  private

  def selected_flight_ids
    Flights::Selection.flight_ids(user: Current.user, scope: params[:scope], entries: params[:entries],
      filter: params[:filter].presence_in(Flights::Logbook::FILTERS) || "flights", query: params[:q],
      visibility: params[:visibility], folder: requested_folder, environment: params[:environment])
  end

  def replay_payload
    processed = Flights::ProcessedTrack.call(@flight, version: @telemetry_version)
    analysis = processed.fetch(:analysis)
    boundaries = analysis.bounds.values.compact.map { |timestamp| @flight.started_at && timestamp - @flight.started_at }
    points = Flights::SampleTrack.call(processed.fetch(:points), limit: 2_000, boundaries: boundaries)
    counts = @flight.sensor_samples.group(:sensor_type).count
    sensors = Flights::SampleSensors.call(@flight, limit_per_type: 1_200, counts:)
    @ground_altitude_m = analysis.altitude_min
    [ counts, analysis, analysis_payload(analysis), points.map { |point| serialize_point(point) },
      sensors.map { |sample| serialize_sensor_sample(sample) }, bounds_payload(analysis.bounds), processed.fetch(:quality) ]
  end

  def selection_return_path
    flights_path(filter: params[:filter].presence_in(Flights::Logbook::FILTERS) || "flights",
      q: params[:q].to_s.strip.presence, visibility: params[:visibility].presence_in(Flight::EFFECTIVE_VISIBILITIES), folder: params[:folder].presence,
      environment: params[:environment].presence_in(Flight::ENVIRONMENTS))
  end

  def set_flight
    scope = action_name == "show" ? Flight.visible_to(Current.user) : Flight.editable_by(Current.user)
    @flight = scope.includes(:aircraft, :fdr, pilot: :avatar_attachment, folder: :memberships).find(params[:id])
  end

  def disable_caching
    no_store
  end

  def check_completion
    # Older forms sent "log" for both ordinary edits and completion of a plan.
    @logging_preparation = params[:intent] == "complete" || (params[:intent] == "log" && @flight.preparation?)
    head :forbidden if @logging_preparation && !@flight.manually_completable?
  end

  def cancel_flight
    operation = @flight.flight_operation
    Flight.transaction do
      operation&.lock!
      @flight.lock!
      return head :forbidden unless @flight.cancellable_by?(Current.user)

      @flight.campaign_event_actor = Current.user
      @flight.update!(status: "cancelled")
      operation&.increment!(:revision)
    end
    destination = if operation && params[:return_to_campaign] == "1" && can_manage_operations?
      flight_operation_path(operation, anchor: "flights")
    else
      flights_path(**browser_return_parameters, selected: "flight:#{@flight.id}")
    end
    redirect_to destination, status: :see_other, notice: "#{@flight.code} cancelled."
  end

  def save_flight_changes(attributes)
    @flight.flown_on ||= @flight.display_flown_on if !@flight.preparation? && attributes.key?(:location) && !attributes.key?(:flown_on)
    @flight.folder_assignment_user = Current.user
    @flight.campaign_event_actor = Current.user
    @flight.assign_attributes(attributes)
    @flight.status = "logged" if @logging_preparation
    context = !@flight.preparation? && (attributes.key?(:flown_on) || attributes.key?(:location)) ? :logbook : nil
    @flight.save(context:)
  end

  def cesium_ion_token
    ENV["CESIUM_ION_TOKEN"].presence ||
      Rails.application.credentials.dig(:cesium, :ion_token).presence
  end

  def flight_params
    attributes = params.require(:flight).permit(
      :name,
      :description,
      :flown_on,
      :flown_at,
      :pilot_id,
      :visibility,
      :folder_id,
      :location,
      :aircraft_id,
      :flight_operation_id,
      :environment,
      :tunnel_glide_ratio,
      :initial_comment,
      :exit_at,
      :opening_at,
      :landing_at,
      :status,
      :video_upload,
      :video_exit_offset_seconds,
      initial_comment_images: []
    )
    can_manage_operations? ? attributes : attributes.except(:pilot_id, :flight_operation_id)
  end

  def load_form_options
    if can_manage_operations?
      @pilots = @bulk_flights ? Flights::EditSelection.available_pilots(@bulk_flights.filter_map(&:flight_operation_id).uniq) : User.available_as_pilot
      @pilots = @pilots.or(User.where(id: @flight.pilot_id_in_database)) if @flight&.pilot_id_in_database
      @pilots = @pilots.order(:first_name, :last_name, :email_address)
    end
    @location_suggestions = Flight.visible_to(Current.user).where.not(location: [ nil, "" ])
      .distinct.order(:location).pluck(:location).map(&:strip).reject(&:blank?).uniq
    @form_folders = FlightFolder.contributable_to(Current.user).ordered
    if @flight && !@flight.flight_operation_id && @flight.visible_to?(Current.user) && @flight.folder_id_in_database
      @form_folders = @form_folders.or(FlightFolder.where(id: @flight.folder_id_in_database).ordered)
    end
    available_aircraft = Aircraft.active
    available_aircraft = available_aircraft.or(Aircraft.where(id: @flight.aircraft_id)) if @flight&.aircraft_id
    @operations = if can_manage_operations?
      available = FlightOperation.open.where(aircraft_id: Aircraft.active.with_exowing.select(:id))
      available = available.or(FlightOperation.where(id: @flight.flight_operation_id)) if @flight&.flight_operation_id
      available.includes(:aircraft, crew_members: { user: :active_certifications }).ordered
    else
      FlightOperation.none
    end
    @wing_ids = Aircraft.with_exowing.ids
    available_aircraft = available_aircraft.where.not(id: @wing_ids - [ @flight&.aircraft_id ]) unless can_manage_operations?
    @aircraft = available_aircraft.ordered
    @installed_fdr_names = Aircraft.installed_fdr_names
  end

  def prepare_manual_location(attributes, current_location: nil)
    return unless attributes.key?(:location)

    location = attributes[:location].to_s.strip.presence
    attributes[:location] = location
    attributes[:location_source] = location ? "manual" : nil if location != current_location
  end

  def video_upload?(upload)
    Flight.video_file?(content_type: upload.content_type, filename: upload.original_filename)
  end

  def enqueue_video_processing(video_upload)
    Flights::QueueVideoProcessing.upload(
      flight: @flight, io: video_upload, filename: video_upload.original_filename, content_type: video_upload.content_type
    )
  end

  def respond_to_upload_success(redirect_url, notice)
    if request.format.json?
      flash[:notice] = notice
      render json: { redirect_url: redirect_url }, status: :ok
    else
      redirect_to(redirect_url, notice: notice)
    end
  end

  def respond_to_upload_failure(message)
    if request.format.json?
      render json: { error: message }, status: :unprocessable_entity
    elsif params[:return_to_browser] == "1"
      @flight.errors.add(:base, message) if @flight.errors.empty?
      load_browser(panel: "edit")
      load_form_options
      render :edit, status: :unprocessable_entity
    else
      redirect_to(@flight, alert: message)
    end
  end

  def serialize_point(point)
    {
      t: point[:elapsed_seconds]&.round(3),
      lat: point[:lat],
      lon: point[:lon],
      alt: point[:altitude_m],
      height: height_from_ground(point[:altitude_m]),
      hspeed: point[:horizontal_speed_mps],
      vspeed: point[:vertical_speed_mps],
      glide: point[:glide_ratio],
      distance: point[:distance_from_start_m],
      segment: point[:segment]
    }
  end

  def serialize_sensor_sample(sample)
    readings = sample.installed_readings
    if sample.sensor_type == "BARO" && readings["pressure_altitude_m"].blank?
      readings = readings.merge("pressure_altitude_m" => Flights::PressureAltitude.from_pascals(readings["pressure"]))
    end

    {
      type: sample.sensor_type,
      t: sensor_elapsed_seconds(sample)&.round(3),
      readings: readings
    }
  end

  def height_from_ground(altitude)
    return nil unless altitude && @ground_altitude_m

    [ altitude.to_f - @ground_altitude_m.to_f, 0.0 ].max
  end

  def sensor_elapsed_seconds(sample)
    return sample.recorded_at - @flight.started_at if sample.recorded_at && @flight.started_at

    sample.elapsed_seconds
  end

  def analysis_payload(analysis)
    analysis.to_h.except(:bounds).merge(
      timeline_start: analysis.timeline_start&.round(3),
      timeline_end: analysis.timeline_end&.round(3),
      replay_start: analysis.replay_start&.round(3),
      replay_end: analysis.replay_end&.round(3),
      altitude_min: analysis.altitude_min&.round(3),
      altitude_max: analysis.altitude_max&.round(3)
    )
  end

  def bounds_payload(bounds)
    {
      exit: elapsed_for(bounds[:exit_at]),
      opening: elapsed_for(bounds[:opening_at]),
      landing: elapsed_for(bounds[:landing_at])
    }.compact
  end

  def elapsed_for(timestamp)
    return nil unless timestamp && @flight.started_at

    (timestamp - @flight.started_at).round(3)
  end
end
