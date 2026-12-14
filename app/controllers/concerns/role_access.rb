module RoleAccess
  extend ActiveSupport::Concern

  READ_ACTIONS = {
    "landing" => %w[show],
    "flights" => %w[index show preview],
    "flight_imports" => %w[show],
    "flight_comments" => %w[index],
    "signal" => %w[index],
    "api/v1/signal_sessions" => %w[shared_state],
    "signal_radio_histories" => %w[show],
    "attachments" => %w[show]
  }.freeze
  # Regular users prepare and log flights, and do everything on a flight they can see: its details,
  # comments, debrief, videos, deletion and the import of its recording. Each controller scopes the
  # flight to the ones visible to the user. Standalone recordings, Signal, hardware and selections of
  # several flights require operations access.
  FLIGHT_ACTIONS = {
    "flight_weathers" => %w[show edit update],
    "flights" => %w[new create edit update destroy],
    "flight_imports" => %w[new create],
    "flight_comments" => %w[create edit update destroy],
    "flight_debriefs" => %w[create show update destroy upload process_audio publish realtime checklist live],
    "flight_video_uploads" => %w[create sign complete],
    "tunnel_videos" => %w[destroy]
  }.freeze
  # Open to someone on the team of a campaign. Each controller scopes to the campaigns they follow.
  TEAM_ACTIONS = {
    "flight_operations" => %w[index show state procedures checklist],
    "test_flights" => %w[show]
  }.freeze
  ACCOUNT_CONTROLLERS = %w[sessions passwords invitations profiles two_factor/setups two_factor/challenges flight_club/welcomes flight_club/memberships].freeze

  included do
    before_action :enforce_role_access
    helper_method :can_manage_operations?, :can_access_signal?, :can_manage_flight?, :can_follow_campaigns?
  end

  private

  def can_manage_operations?
    Current.user&.operations_access? == true
  end

  def can_follow_campaigns?
    return @can_follow_campaigns if defined?(@can_follow_campaigns)

    @can_follow_campaigns = can_manage_operations? || (Current.user.present? && FlightOperation.followed_by(Current.user).exists?)
  end

  def can_access_signal?
    Current.user&.signal_access? == true
  end

  # Seeing a flight is enough to work on it.
  def can_manage_flight?(flight)
    flight.visible_to?(Current.user)
  end

  def enforce_role_access
    return unless Current.user || resume_session
    return deny_role_access("Administrator access is required.") if controller_path.start_with?("core/") && !Current.user.admin?
    return if can_manage_operations? || ACCOUNT_CONTROLLERS.include?(controller_path)
    return if FLIGHT_ACTIONS.fetch(controller_path, []).include?(action_name)
    return if (request.get? || request.head?) && READ_ACTIONS.fetch(controller_path, []).include?(action_name) &&
      (!controller_path.start_with?("signal", "api/v1/signal_sessions") || can_access_signal?)
    return if (request.get? || request.head?) && TEAM_ACTIONS.fetch(controller_path, []).include?(action_name) && can_follow_campaigns?

    deny_role_access
  end

  def deny_role_access(message = nil)
    rooms = can_access_signal? ? "Flights and Signal" : "Flights"
    message ||= "Your account works on the flights it can see and has read-only access to the rest of #{rooms}. Operator or Administrator access is required for this action."
    if request.format.json? || controller_path.start_with?("api/")
      render json: { error: message }, status: :forbidden
    else
      render plain: message, status: :forbidden
    end
  end
end
