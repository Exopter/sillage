class Flight < ApplicationRecord
  after_commit on: %i[create update], if: :flight_operation_id? do
    fields = %w[flight_operation_id flown_on flown_at status started_at remote_start_requested_at exit_at opening_at landing_at ended_at pilot_id]
    first_samples = %w[sample_count sensor_sample_count].any? { |key| previous_changes[key]&.first == 0 && self[key].positive? }
    FlightActivitiesJob.refresh(id) if first_samples || previous_changes.keys.intersect?(fields)
  end

  STATUSES = FlightProgress::STATES
  # Kept for recording, import and log entry compatibility. Use operational_status for flight progress.
  RECORDING_STATUSES = %w[logged preparation live waiting_for_recording processing analysed review completed cancelled].freeze
  VIDEO_PROCESSING_STATUSES = %w[empty processing ready failed].freeze
  VIDEO_UPLOAD_EXTENSIONS = %w[.avi .m4v .mkv .mov .mp4 .webm].freeze
  LOCATION_SOURCES = %w[manual openstreetmap].freeze
  VISIBILITIES = %w[private team].freeze
  EFFECTIVE_VISIBILITIES = %w[private public shared].freeze
  # Where the flight is flown. The tunnel has no GPS, no exit and no landing.
  ENVIRONMENTS = %w[sky tunnel].freeze
  TUNNEL_GLIDE_RATIOS = (1.49..3.98)
  # Where tunnel flights are flown unless another place is entered.
  TUNNEL_LOCATION = "Inclined Slovenia"
  # Flying mass used to derive the lift a tunnel flight needs: pilot 75 kg, parachute 10 kg,
  # wing 13 kg, seat 3 kg (values given on 17 November 2026; clothing and helmet not counted).
  TUNNEL_FLYING_MASS_KG = 101
  # Projected wing area, from the 2.498 m CAD span and the sections of the wing model.
  WING_AREA_M2 = 1.31
  # Descriptions written by the application rather than by a person: they name nothing.
  PLACEHOLDER_DESCRIPTIONS = [ "Draft flight", "Prepared flight" ].freeze
  GENERATED_DESCRIPTION = /\AFlySight \d{4}-\d{2}-\d{2} \d{2}:\d{2}\z/

  belongs_to :user
  belongs_to :pilot, class_name: "User", inverse_of: :piloted_flights
  belongs_to :flight_import, optional: true, inverse_of: :flights
  belongs_to :aircraft, optional: true
  belongs_to :flight_operation, optional: true
  belongs_to :checklist_version, optional: true

  before_save :assign_campaign_number, if: :will_save_change_to_flight_operation_id?
  before_save :pin_campaign_checklist, if: :will_save_change_to_flight_operation_id?
  belongs_to :fdr, class_name: "Assembly", optional: true

  # Preserve existing descriptions and compatibility with recording producers.
  alias_attribute :description, :name
  belongs_to :folder, class_name: "FlightFolder", optional: true, inverse_of: :flights
  has_many :imu_checks, dependent: :nullify
  has_many :track_points, dependent: :delete_all, inverse_of: :flight
  has_many :sensor_samples, dependent: :delete_all, inverse_of: :flight
  has_many :signal_sessions, dependent: :restrict_with_error
  has_many :operator_events, dependent: :delete_all
  has_one :flight_weather
  has_many :flight_debriefs, dependent: :destroy
  has_one :saved_debrief, -> { where.not(status: "recording").order(created_at: :desc, id: :desc).select(:id, :flight_id, :status) }, class_name: "FlightDebrief"
  has_one :draft_debrief, -> { where(status: "recording").select(:id, :flight_id) }, class_name: "FlightDebrief"
  has_many :comments, class_name: "FlightComment", dependent: :destroy, inverse_of: :flight
  has_many :tunnel_videos, dependent: :destroy
  has_one :test_flight, dependent: :nullify
  attr_accessor :initial_comment, :initial_comment_images
  has_one_attached :video_upload
  has_one_attached :video

  before_validation :assign_default_pilot, on: :create
  before_validation :apply_operation
  before_validation :assign_personal_code
  validate :validate_operation
  before_validation :assign_tunnel_location
  before_validation :deduce_fdr_from_aircraft
  after_save :return_wing_after_flight, if: -> { flight_operation_id && sky? }
  after_save :record_campaign_schedule_change, if: -> { flight_operation_id && campaign_event_actor }
  after_create :create_initial_comment
  validates :initial_comment, length: { maximum: FlightComment::MAX_LENGTH }, allow_blank: true
  validate :validate_initial_comment_images, if: :new_record?

  validates :code, presence: true, unless: :flight_operation_id?
  validates :flown_on, presence: true, if: -> { logged? || validation_context == :logbook }
  validates :location, presence: true, if: -> { sky? && (logged? || validation_context == :logbook) }
  validates :environment, inclusion: { in: ENVIRONMENTS }
  validates :tunnel_glide_ratio, numericality: { greater_than_or_equal_to: TUNNEL_GLIDE_RATIOS.min, less_than_or_equal_to: TUNNEL_GLIDE_RATIOS.max }, allow_nil: true
  validate :fdr_must_be_recorder
  validate :pilot_must_be_available, if: -> { new_record? || will_save_change_to_pilot_id? }
  validate :log_time_must_be_valid
  validates :code, uniqueness: true, allow_nil: true
  validates :status, inclusion: { in: RECORDING_STATUSES }
  validate :preserve_cancellation, if: :will_save_change_to_status?
  validates :visibility, inclusion: { in: VISIBILITIES }
  validates :video_processing_status, inclusion: { in: VIDEO_PROCESSING_STATUSES }
  validates :location_source, inclusion: { in: LOCATION_SOURCES }, allow_nil: true
  validates :video_exit_offset_seconds, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :video_duration_seconds, numericality: { greater_than: 0 }, allow_nil: true
  validate :video_upload_must_be_video
  attr_accessor :folder_assignment_user, :campaign_event_actor
  # Set by lists that resolve the expectation for a whole page at once.
  attr_writer :recording_expected

  validate :folder_must_accept_contributor, if: -> { new_record? || will_save_change_to_folder_id? || will_save_change_to_user_id? }

  scope :in_logbook, -> {
    where.not(flight_operation_id: nil).or(where(flight_import_id: nil)).or(where.not(flight_import_id: FlightImport.set_aside.select(:id)))
  }
  LOGBOOK_TIME = "COALESCE(flights.flown_on + flights.flown_at, CASE WHEN flights.flown_on IS NULL OR abs(flights.started_at::date - flights.flown_on) <= 1 THEN flights.started_at END, flights.flown_on::timestamp, flights.started_at)".freeze
  scope :logbook_order, -> { order(Arel.sql("#{LOGBOOK_TIME} DESC NULLS LAST"), created_at: :desc, id: :desc) }
  scope :recent, -> { order(started_at: :desc, created_at: :desc) }
  scope :visible_to, ->(user) {
    next none unless user

    scope = where(user_id: user.id, flight_operation_id: nil).or(where(folder_id: FlightFolder.visible_to(user).select(:id)))
    user.sees_public_flights? ? scope.or(where(folder_id: nil, visibility: "team")) : scope
  }
  scope :editable_by, ->(user) {
    user&.operations_access? ? visible_to(user) : visible_to(user).where(flight_operation_id: nil)
  }
  scope :with_effective_visibility, ->(value) {
    value == "private" ? where(folder_id: nil, visibility: "private").or(where(folder_id: FlightFolder.personal.where(visibility: "private").select(:id))) :
      value == "shared" ? where(folder_id: FlightFolder.where(visibility: "shared").or(FlightFolder.where.not(flight_operation_id: nil)).select(:id)) :
      where(folder_id: nil, visibility: "team").or(where(folder_id: FlightFolder.where(visibility: "public").select(:id)))
  }

  ENVIRONMENTS.each do |value|
    define_method("#{value}?") { environment == value }
  end

  def environment_label
    environment.capitalize
  end

  def logbook_tunnel?
    location.to_s.strip.casecmp?(TUNNEL_LOCATION)
  end

  # Angle of the tunnel airflow below the horizon, in degrees, for the set glide ratio.
  def tunnel_airflow_angle
    Math.atan(1 / tunnel_glide_ratio.to_f) * 180 / Math::PI if tunnel_glide_ratio
  end

  def raw_samples?
    track_points.exists? || sensor_samples.exists?
  end

  def raw_binaries_for(user)
    return [] unless user&.admin?

    imports = FlightImport.accessible_to(user)
    linked = imports.where(target_flight_id: id).or(imports.where("details ->> 'signal_flight_id' = ?", id.to_s))
    linked = linked.or(imports.where(id: flight_import_id)) if flight_import_id
    linked.with_attached_source_files.order(:id).flat_map do |recording|
      files = recording.source_files.attachments.select { |file| file.filename.extension.to_s.casecmp?("bin") }
      if files.any? && recording.flights.where.not(id: id).exists?
        # A multi-flight import can contain a different binary for each flight.
        blob_ids = files.map(&:blob_id)
        own = track_points.where(source_blob_id: blob_ids).distinct.pluck(:source_blob_id) |
          sensor_samples.where(source_blob_id: blob_ids).distinct.pluck(:source_blob_id)
        files = files.select { |file| own.include?(file.blob_id) }
      end
      files
    end.uniq { |file| [ file.filename.to_s, file.byte_size, file.checksum || file.blob_id ] }
  end

  def owned_by?(user)
    user.present? && user_id == user.id
  end

  def campaign_label
    campaign_number ? format("Flight %02d", campaign_number) : code
  end

  def visible_to?(user)
    return folder&.visible_to?(user) if flight_operation_id?

    user.present? && (owned_by?(user) || (folder ? folder.visible_to?(user) : visibility == "team" && user.sees_public_flights?))
  end

  def effective_visibility
    return "shared" if flight_operation_id?

    folder&.visibility || (visibility == "team" ? "public" : "private")
  end

  RECORDING_STATUSES.each do |value|
    define_method("#{value}?") { status == value }
  end

  def operational_status
    FlightProgress.new(self).status
  end

  def cancellable_by?(person)
    preparation? && !started_at && !test_flight && !remote_start_requested_at && !flight_operation&.closed? &&
      (person.admin? || person == pilot) &&
      operational_status.in?(%w[planned preparation ready])
  end

  def bounds
    [ exit_at || started_at, opening_at, landing_at || ended_at ].compact
  end

  def display_started_at
    started_at
  end

  # The description when a person wrote one.
  def display_description
    description.presence unless description.in?(PLACEHOLDER_DESCRIPTIONS) || description&.match?(GENERATED_DESCRIPTION)
  end

  def title
    return [ campaign_label, display_description ].compact.join(" · ") if campaign_number

    display_description || location.presence || (tunnel? ? "Tunnel flight" : "Flight")
  end

  # Plain-text name for page titles, confirmations and menus, where the viewer's time zone is unknown.
  def label
    [ display_flown_on&.strftime("%d %b %Y"), title ].compact.join(" \u00b7 ")
  end

  # Time spent flying, not the length of the recording: exit to opening in the sky (to landing
  # when no opening was found), and the span at flying airspeed in the tunnel.
  def flight_duration_seconds
    return Flights::TunnelFlyingDuration.call(self) if tunnel?

    finish = opening_at || landing_at
    finish - exit_at if exit_at && finish && finish > exit_at
  end

  def display_aircraft
    aircraft&.display_name || "Not linked"
  end

  def display_pilot
    pilot.full_name || pilot.email_address
  end

  # Use the standalone logbook page for plans, cancellations and captures without data.
  def logbook_view?
    cancelled? || preparation? || ((review? || processing?) && !flight_import_id && sample_count.zero? && sensor_sample_count.zero?)
  end

  def recording_enabled?
    return false if cancelled?

    fdr_id.present? || flight_import_id.present? || signal_sessions.exists? || imu_checks.exists?
  end

  # A closed flight waits for a recording only when something can still deliver one:
  # a flight ended from the remote without acquisition has nothing to wait for.
  def recording_expected?
    return false unless waiting_for_recording?
    return @recording_expected unless @recording_expected.nil?

    recording_enabled?
  end

  def debrief_saved?
    saved_debrief.present? || test_flight&.debriefed?
  end

  def manually_completable?
    preparation? && !flight_operation_id && !test_flight && !remote_start_requested_at && !started_at && !flight_import_id
  end

  def accepts_flysight?
    sky? && !flight_operation_id && !flight_import_id && (logged? || manually_completable?)
  end

  def debrief_required?
    flight_operation_id.present?
  end

  def debrief_pending?(progress = operational_status)
    debrief_required? && progress == "completed" && !debrief_saved?
  end

  def debrief_status(progress = operational_status)
    return "published" if test_flight&.debriefed?
    return "failed" if saved_debrief&.status == "failed"
    return "published" if saved_debrief&.status == "published"
    return "submitted" if saved_debrief
    return "draft" if draft_debrief
    return unless progress == "completed"

    debrief_required? ? "pending" : "optional"
  end

  # A date entered without a time keeps the time of the recording: saving another
  # field stores the date alone and must not move the flight to midnight.
  def time_from_recording?
    flown_on.present? && flown_at.nil? && started_at.present? && (started_at.to_date - flown_on).abs <= 1
  end

  def display_flown_on
    flown_on || display_started_at&.to_date
  end

  def display_location
    location.presence || "Not recorded"
  end

  def capture_configuration!(replace: false, at: started_at)
    return if configuration_snapshot.present? && !replace

    snapshot = if flight_import && started_at.nil?
      { "unavailable_reason" => "The recording has no absolute timestamp." }
    else
      aircraft&.configuration_snapshot(at:) || {}
    end
    update!(configuration_snapshot: snapshot)
  end

  def height_m
    return nil unless min_altitude_m && max_altitude_m

    max_altitude_m - min_altitude_m
  end

  def video_ready?
    video.attached?
  end

  def video_processing?
    video_processing_status == "processing"
  end

  def video_failed?
    video_processing_status == "failed"
  end


  def self.video_file?(content_type:, filename:)
    content_type.to_s.start_with?("video/") || VIDEO_UPLOAD_EXTENSIONS.include?(File.extname(filename.to_s).downcase)
  end

  private

  def assign_tunnel_location
    return unless tunnel? && location.blank?

    self.location = TUNNEL_LOCATION
    self.location_source = "manual"
  end

  def assign_default_pilot
    self.pilot = user if pilot_id.nil? && !flight_operation_id
  end

  def pilot_must_be_available
    return unless pilot
    return if new_record? && pilot_id == user_id
    return unless pilot.disabled?

    errors.add(:pilot, "must be an active user")
  end

  def create_initial_comment
    if @initial_comment_with_images
      @initial_comment_with_images.flight = self
      @initial_comment_with_images.save!
    elsif initial_comment.present?
      comments.create!(user:, body: initial_comment)
    end
  end

  def validate_initial_comment_images
    @initial_comment_with_images = nil
    return if Array(initial_comment_images).reject(&:blank?).empty?

    @initial_comment_with_images = FlightComment.new(flight: self, user:, body: initial_comment)
    @initial_comment_with_images.assign_images(uploads: initial_comment_images)
    unless @initial_comment_with_images.valid?
      errors.add(:initial_comment, @initial_comment_with_images.errors.full_messages.to_sentence)
    end
  end

  def preserve_cancellation
    errors.add(:status, "cannot change after cancellation") if status_in_database == "cancelled"
  end

  def pin_campaign_checklist
    return unless flight_operation_id

    self.checklist_version_id = FlightOperation.lock.where(id: flight_operation_id).pick(:checklist_version_id)
  end

  def return_wing_after_flight
    if saved_change_to_ended_at?(from: nil) && ended_at
      WingReturn.record!(self, at: ended_at)
    elsif saved_change_to_status? && status_before_last_save.in?(%w[live preparation]) && status.in?(%w[completed waiting_for_recording])
      WingReturn.record!(self, at: ended_at || Time.current)
    end
  end

  def record_campaign_schedule_change
    FlightOperations::CampaignEvents.new(flight_operation, actor: campaign_event_actor).flight_changed(self)
  end

  def apply_operation
    return unless flight_operation

    if will_save_change_to_flight_operation_id? && (folder_id.nil? || !will_save_change_to_folder_id?)
      self.folder = flight_operation.flight_folder
    end
    errors.add(:folder, "is fixed by the campaign") unless folder_id == flight_operation.flight_folder&.id
    self.aircraft = flight_operation.aircraft
    # The campaign can move: a saved flight keeps its own location.
    linked = persisted? && !will_save_change_to_flight_operation_id?
    self.location = (location_in_database.presence if linked) || flight_operation.location
    self.location_source = nil
    self.pilot = flight_operation.pilot if new_record? && pilot_id.nil? && pilot_id_before_type_cast.blank?
  end

  def validate_operation
    if flight_operation_id_in_database && will_save_change_to_flight_operation_id?
      errors.add(:flight_operation, "cannot be changed once linked")
    end
    if flight_operation
      errors.add(:environment, "must match the campaign") unless environment == flight_operation.environment
      if new_record? || will_save_change_to_flight_operation_id?
        errors.add(:flight_operation, "is closed") if flight_operation.closed?
        unless Aircraft.active.with_exowing.exists?(flight_operation.aircraft_id)
          errors.add(:flight_operation, "requires an active wing in Hangar")
        end
      end
      if new_record? || will_save_change_to_flight_operation_id? || will_save_change_to_pilot_id?
        if pilot_id && pilot_id_before_type_cast.to_s != pilot_id.to_s
          errors.add(:pilot, "is invalid")
        end
        errors.add(:pilot, "must be an eligible campaign pilot") unless flight_operation.signer?("pilot", pilot)
      end
      if new_record? || will_save_change_to_flight_operation_id? || will_save_change_to_flown_on? || will_save_change_to_flown_at?
        errors.add(:flown_on, "is required for a campaign flight") unless flown_on
        errors.add(:flown_at, "is required for a campaign flight") unless flown_at
      end
      date = flown_on || (flight_operation.today(started_at) if started_at)
      if flown_on_before_type_cast.present? && !flown_on
        errors.add(:flown_on, "is invalid")
      elsif flown_at && !date
        errors.add(:flown_on, "is required when a campaign flight has a time")
      elsif date && !date.between?(flight_operation.starts_on, flight_operation.ends_on)
        errors.add(:flown_on, "must fall within the operation dates")
      elsif flown_at && date
        local = Time.utc(date.year, date.month, date.day, flown_at.hour, flown_at.min, flown_at.sec)
        if flown_at_before_type_cast.to_s.start_with?("24:") || flight_operation.zone.tzinfo.periods_for_local(local).empty?
          errors.add(:flown_at, "must be a valid local time in the campaign time zone")
        end
      end
    elsif flight_operation_id || (aircraft_id && (new_record? || will_save_change_to_aircraft_id?) && Aircraft.with_exowing.exists?(aircraft_id))
      errors.add(:flight_operation, "is required for an Exowing flight")
    end
  end

  # The FDR is never chosen: it is the ExoFDR installed in the aircraft when the aircraft is
  # assigned, or when the flight has none yet. Signal assigns the recorder it is connected to.
  def deduce_fdr_from_aircraft
    return if will_save_change_to_fdr_id? && fdr_id.present?
    return unless will_save_change_to_aircraft_id? || (fdr_id.nil? && aircraft_id)

    self.fdr = aircraft&.installed_fdr
  end

  def fdr_must_be_recorder
    errors.add(:fdr, "must be an ExoFDR") if fdr_id.present? && !fdr&.controlled_fdr?
  end

  def log_time_must_be_valid
    errors.add(:flown_at, "is invalid") if flown_at_before_type_cast.present? && flown_at.nil?
  end

  def folder_must_accept_contributor
    return if folder_id.nil?
    # Campaign assignment controls the folder independently of personal contribution rights.
    return if flight_operation_id && folder_id == flight_operation&.flight_folder&.id

    errors.add(:folder, "must allow the person moving the flight to contribute") unless folder&.contributable_by?(folder_assignment_user || user)
  end

  def assign_campaign_number
    return unless flight_operation_id

    self.campaign_number = IdentifierSequence.next_value!("campaign_flight/#{flight_operation_id}")
    self.code = flight_operation.flight_reference(campaign_number)
  end

  def assign_personal_code
    return if flight_operation_id || !pilot_id || !environment.in?(ENVIRONMENTS)
    return if new_record? && code.present? && !@personal_scope
    return unless new_record? || will_save_change_to_pilot_id? || will_save_change_to_environment?

    scope = "personal_flight/#{pilot_id}/#{environment}"
    return if scope == @personal_scope && code.present?

    number = IdentifierSequence.next_value!(scope)
    self.code = format("P%d-%s%02d", pilot_id, tunnel? ? "T" : "S", number)
    @personal_scope = scope
  end

  def video_upload_must_be_video
    return unless video_upload.attached?
    return if video_upload.blob.content_type&.start_with?("video/")
    return if VIDEO_UPLOAD_EXTENSIONS.include?(video_upload.blob.filename.extension_with_delimiter.downcase)

    errors.add(:video_upload, :invalid)
  end
end
