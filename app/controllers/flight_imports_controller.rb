class FlightImportsController < ApplicationController
  include FlightBrowser

  before_action :require_target_flight, only: %i[new create]

  def new
    no_store
    @aircraft = Aircraft.active.where.not(id: Aircraft.with_exowing.select(:id)).ordered
    @target_flight = Flight.editable_by(Current.user).find(params[:flight_id]) if params[:flight_id].present?
    if @target_flight && !@target_flight.accepts_flysight? && !@target_flight.recording_enabled?
      redirect_to edit_flight_path(@target_flight), alert: "Link an FDR to this flight before importing a recording."
      return
    end
    load_browser(panel: "import", focus: @target_flight)
  end

  def create
    target_flight = Flight.editable_by(Current.user).find(import_params[:target_flight_id]) if import_params[:target_flight_id].present?
    flysight = import_params[:import_type] == "flysight" && target_flight&.accepts_flysight?
    if target_flight && !flysight && !target_flight.recording_enabled?
      raise FlySight::Error, "Link an FDR to this flight before importing a recording."
    end
    aircraft = target_flight&.aircraft || Aircraft.find_by(id: import_params[:aircraft_id])

    if !target_flight && aircraft && Aircraft.with_exowing.exists?(aircraft.id)
      raise FlySight::Error, "Create the flight under an operation, then import its recording."
    end

    service = import_params[:import_type] == "exofdr" ? ExoFdr::ImportService : FlySight::ImportService
    flight_import = service.create!(
      source_files,
      user: Current.user,
      aircraft:,
      target_flight:
    )
    target_flight&.update!(status: "processing") unless target_flight&.preparation? || target_flight&.logged?
    (flight_import.import_type == "exofdr" ? ExoFdrImportJob : FlySightImportJob).perform_later(flight_import)

    respond_to_upload_success(flights_path(recording: flight_import.id), t(".queued"))
  rescue FlySight::Error, ExoFdr::Error, Zip::Error, ActiveRecord::RecordInvalid, ActiveStorage::Error => error
    respond_to_upload_failure(error.message)
  end

  def show
    @flight_import = FlightImport.accessible_to(Current.user).find(params[:id])
    @flights = @flight_import.flights.recent

    if @flight_import.imported? && !@flight_import.set_aside? && @flights.one?
      redirect_to @flights.first
    else
      redirect_to flights_path(recording: @flight_import.id, filter: @flight_import.set_aside? ? "set_aside" : "flights")
    end
  end

  def include_in_flights
    flight_import = FlightImport.accessible_to(Current.user).where(import_type: "exofdr").find(params[:id])
    flight_import.include_in_flights!
    redirect_to flights_path(recording: flight_import.id), notice: "Recording included in Flights."
  rescue ExoFdr::Error => error
    redirect_to flights_path(recording: flight_import.id), alert: error.message
  rescue ActiveJob::EnqueueError
    redirect_to flights_path(recording: flight_import.id), alert: "The recording could not be queued. Please try again."
  end

  def destroy
    flight_import = FlightImport.accessible_to(Current.user).find(params[:id])
    Flights::DeleteRecording.new(flight_import:).call
    redirect_to flights_path, notice: "Recording deleted."
  rescue ActiveJob::EnqueueError
    redirect_to flights_path(recording: flight_import.id), alert: "The recording could not be deleted. Please try again."
  end

  private

  # A regular user imports the recording of a flight they can see. A recording without a flight stays with administrators.
  def require_target_flight
    deny_role_access unless can_manage_operations? || (params[:flight_id] || import_params[:target_flight_id]).present?
  end

  def source_files
    params.dig(:flight_import, :source_files) || []
  end

  def import_params
    params.fetch(:flight_import, {}).permit(:import_type, :aircraft_id, :target_flight_id)
  end

  def respond_to_upload_success(redirect_url, notice)
    if request.format.json?
      flash[:notice] = notice
      render json: { redirect_url: redirect_url }, status: :created
    else
      redirect_to(redirect_url, notice: notice)
    end
  end

  def respond_to_upload_failure(message)
    if request.format.json?
      render json: { error: message }, status: :unprocessable_entity
    else
      redirect_back fallback_location: root_path, alert: message
    end
  end
end
