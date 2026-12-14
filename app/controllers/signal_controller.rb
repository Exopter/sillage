class SignalController < ApplicationController
  STATION_COOKIE = :signal_station_flight
  ENVIRONMENT_COOKIE = :signal_environment

  def index
    no_store
    context = Signal::FlightContext.new(Current.user, heard: params[:device_id])
    @flight, @problem = context.flight, context.problem
    session = context.session
    connected = session&.gateway_seen_at && session.gateway_seen_at > 15.seconds.ago
    owner = session && cookies.signed[STATION_COOKIE] == session.uuid && session.passive?
    @active_session = session if (owner || connected) && !@problem
    if request.format.json?
      return render json: { flight_id: @flight&.id, code: @flight&.code, problem: @problem,
        session: @active_session&.uuid, observer: !!(@active_session && !owner), environment: @flight&.environment }
    end
    if params[:session].present?
      requested = SignalSession.accessible_to(Current.user).find_by!(uuid: params[:session])
      return redirect_to signal_path if requested.status == "discarded"
      if requested.status != "live" || requested != session
        @active_session = requested
        return history_view
      end
    end
    if @active_session && (!owner || !can_manage_operations? || params[:watch] == "1" || params[:join] == "1")
      return render :watch
    end
    return history_view unless can_manage_operations?

    @environment = @flight&.environment || signal_environment
    @cesium_ion_token = ENV["CESIUM_ION_TOKEN"].presence || Rails.application.credentials.dig(:cesium, :ion_token).presence
    @live_recorders = EmbeddedController.order(:device_id)
    controllers = EmbeddedController.where.not(device_id: nil).includes(part: :assembly).to_a
    @imu_mount_profiles = controllers.to_h { |controller| [ controller.device_id, controller.imu_mount_profile ] }
    @imu_mount_zeros = controllers.to_h { |controller| [ controller.device_id, controller.imu_zero ] }.compact
    return if @active_session

    @assignment_configurations = FdrFunctionalConfiguration.ordered
    @assignable_assemblies = Assembly.not_retired.connectable_fdrs.where("fdr_component_type IS DISTINCT FROM 'PACK'").includes(:fdr_functional_configuration,
      active_fdr_board_installation: :embedded_controller).ordered.reject(&:embedded_controller)
  end

  private

  # Signal Tunnel or Signal Sky. A recording follows its flight; standby follows
  # the last choice made on this computer, then the operator's latest flight.
  def signal_environment
    chosen = params[:environment].presence_in(Flight::ENVIRONMENTS)
    cookies.permanent[ENVIRONMENT_COOKIE] = { value: chosen, httponly: true, same_site: :lax } if chosen
    chosen || cookies[ENVIRONMENT_COOKIE].presence_in(Flight::ENVIRONMENTS) || Current.user.flights.order(:id).last&.environment || "sky"
  end

  def history_view
    @read_only_sessions = SignalSession.accessible_to(Current.user).where.not(status: "discarded").includes(:flight).recent.limit(50)
    render :read_only
  end
end
