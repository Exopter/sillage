# A test flight campaign: who flies, what is signed before each flight, and its flights.
class FlightOperation < ApplicationRecord
  belongs_to :aircraft, optional: true
  belongs_to :checklist_version, optional: true
  has_one :flight_folder, dependent: :destroy
  after_create :sync_campaign_folder!
  after_update :sync_campaign_folder!, if: :saved_change_to_name?
  has_many :flights, dependent: :restrict_with_error
  after_update :move_unflown_flights!, if: :saved_change_to_location?
  validate { errors.add(:checklist_version, "must be published") if checklist_version&.draft? }
  before_create { self.checklist_version ||= ChecklistVersion.published.first unless tunnel? }
  before_save :assign_reference, if: :will_save_change_to_aircraft_id?
  validates :environment, inclusion: { in: Flight::ENVIRONMENTS }
  validate :preserve_environment, on: :update
  normalizes :mothership, with: ->(value) { value.to_s.squish }
  validates :mothership, length: { maximum: 200 }
  validates :aircraft, presence: true, if: :planning?
  validates :mothership, presence: true, if: -> { planning? && !tunnel? }
  validates :closed_at, presence: true, if: :tunnel?
  validate :validate_plan, if: :planning?
  belongs_to :created_by, class_name: "User", optional: true
  has_many :crew_members, class_name: "FlightOperationCrewMember", dependent: :destroy, inverse_of: :flight_operation
  has_many :followers, class_name: "FlightOperationFollower", dependent: :destroy, inverse_of: :flight_operation
  has_many :team, through: :followers, source: :user
  has_many :checks, class_name: "FlightOperationCheck", dependent: :destroy, inverse_of: :flight_operation
  has_many :procedure_approvals, class_name: "FlightProcedureApproval", dependent: :destroy, inverse_of: :flight_operation
  has_many :wing_releases, dependent: :destroy, inverse_of: :flight_operation
  has_many :test_flights, dependent: :restrict_with_error, inverse_of: :flight_operation

  normalizes :name, :location, :pilot_seat_setting, with: ->(value) { value.to_s.squish }

  validates :name, :location, :starts_on, :ends_on, presence: true
  validates :name, :location, :pilot_seat_setting, length: { maximum: 200 }
  validates :time_zone, inclusion: { in: ->(_) { ActiveSupport::TimeZone::MAPPING.values } }
  # The place picked among the suggestions: all three or none.
  normalizes :place_name, with: ->(value) { value.to_s.squish.presence }
  validates :place_name, length: { maximum: 300 }
  validates :latitude, numericality: { in: -90..90 }, allow_nil: true
  validates :longitude, numericality: { in: -180..180 }, allow_nil: true
  before_validation :unlink_renamed_place
  validates :ends_on, comparison: { greater_than_or_equal_to: :starts_on }, if: -> { starts_on && ends_on }
  validate :planned_items_must_be_in_program

  scope :open, -> { where(closed_at: nil) }
  scope :ordered, -> { order(starts_on: :desc, id: :desc) }
  scope :followed_by, ->(user) { where(id: FlightOperationFollower.where(user:).select(:flight_operation_id)) }
  # A linked crew assignment grants access for its duration, independently of explicit followers.
  scope :with_team_member, ->(user) {
    next none unless user&.id

    followed_by(user).or(where(id: FlightOperationCrewMember.where(user: user).select(:flight_operation_id)))
  }
  # Operators work on every campaign; everyone else reads the ones whose team they are on.
  scope :visible_to, ->(user) { user&.operations_access? ? all : with_team_member(user) }

  def sync_campaign_folder!
    (flight_folder || build_flight_folder).update!(name: name.first(100).rstrip)
  end

  # One writer at a time; the revision moves once per recorded change.
  def record
    with_lock do
      result = yield
      update!(revision: revision + 1)
      result
    end
  end

  def tunnel?
    environment == "tunnel"
  end

  def flight_reference(number)
    format("%s-F%02d", reference, number)
  end

  def closed?
    closed_at.present?
  end

  def place
    Weather::PlaceFinder::Place.new(name: place_name, latitude:, longitude:) if place_name && latitude && longitude
  end

  # The forecast where the campaign flies: the linked place, or else the best match for the typed name.
  def forecast
    @forecast ||= Weather::Forecast.new(location, place:)
  end

  # Asked when a planned flight is close enough to be forecast, and answered by a job.
  def request_forecast
    return if closed? || !forecast.stale?

    days = today..(today + Weather::Forecast::HORIZON_DAYS)
    forecast.request_refresh if flights.exists?(status: "preparation", started_at: nil, flown_on: days)
  end

  def zone
    ActiveSupport::TimeZone[time_zone]
  end

  def today(now = Time.current)
    now.in_time_zone(zone).to_date
  end

  # The day a list is signed for; phase 00 is signed once for the whole operation.
  def day_for(list, now = Time.current)
    today(now) if list == "phase_0"
  end

  def crew_names
    crew_by_role.transform_values { |members| members.map(&:name).join(", ") }
  end

  def crew_by_role
    crew_members.sort_by(&:id).group_by(&:role)
  end

  def replace_operators!(names)
    replace_crew_role!("flightOperator", names)
  end

  def replace_crew_role!(role, names)
    raise ArgumentError unless FlightOperationCrewMember::MULTIPLE.include?(role)

    requested = names.map(&:squish).compact_blank.index_by(&:downcase)
    crew_members.where(role:).each do |member|
      if requested.delete(member.name.downcase)
        unless member.qualified?
          member.errors.add(:base, "Reassign the #{FlightOperationCrewMember::SIGNERS.fetch(role)} role.")
          raise ActiveRecord::RecordInvalid, member
        end
      else
        member.destroy!
      end
    end
    requested.each_value { |name| crew_members.create!(role:, name:) }
  end

  def crew_complete?
    FlightOperationCrewMember::SIGNERS.keys.all? { |role| qualified_member(role) }
  end

  # One name signs both checks of a double-checked block.
  def lacks_second_person?
    names = crew_names.transform_values(&:downcase)
    crew_members.any? { |member| member.role == "pilot" && member.name.downcase == names["maintenance"] }
  end

  def pilots
    crew_by_role.fetch("pilot", []).select(&:qualified?).map(&:user)
  end

  # Single-pilot clients must never infer the first person on a multi-pilot roster.
  def pilot
    candidates = pilots
    candidates.first if candidates.one?
  end

  def qualified_member(role)
    crew_members.find { |member| member.role == role && member.qualified? }
  end

  def signer?(role, user)
    user.present? && crew_members.any? { |member| member.role == role && member.user_id == user.id && member.qualified? }
  end

  def checklist
    checklist_version || (@baseline ||= ChecklistVersion.baseline)
  end

  def checklist_for(flight)
    return checklist unless flight

    flight.checklist_version || (@baseline ||= ChecklistVersion.baseline)
  end

  def checklist_flights_started
    checks.signed.where(list: %w[flight_2 flight_3 flight_7]).where.not(flight_id: nil).select(:flight_id)
  end

  # Prepared here and still on the ground: these follow a change of location.
  def unflown_flights
    flights.where(status: "preparation", started_at: nil).where.missing(:test_flight).where.not(id: checklist_flights_started)
  end

  def outstanding_debrief
    flights.where.missing(:test_flight).includes(:saved_debrief, :checklist_version).find(&:debrief_pending?)
  end

  def checklist_update_blocked?
    return true if closed? || active_flight.present? || flights.exists?(status: "live")

    flights.where(id: checklist_flights_started).where.missing(:test_flight).includes(:saved_debrief).any? do |flight|
      status = flight.operational_status
      status == "in_flight" || flight.debrief_pending?(status)
    end
  end

  def adopt_checklist!(target_id, expected_revision, actor: nil)
    record do
      # Serialize with a prepared flight starting or being logged on another screen.
      flights.where(status: %w[preparation live]).lock.pluck(:id)
      latest = ChecklistVersion.published.first
      if checklist_update_blocked?
        errors.add(:base, "The campaign must be open with no flight or debrief in progress.")
      elsif !latest || latest.id.to_s != target_id || latest.id == checklist_version_id || revision.to_s != expected_revision
        errors.add(:base, "The campaign or checklist changed. Review the current version before upgrading.")
      end
      raise ActiveRecord::RecordInvalid, self if errors.any?

      prepared = flights.where(status: "preparation", started_at: nil).where.not(id: checklist_flights_started)
      reset_checks = checks.in_force.where(flight_id: [ nil ] + prepared.ids)
      signatures = actor ? reset_checks.to_a : []
      reset_checks.update_all(removed_at: Time.current, updated_at: Time.current)
      prepared.update_all(checklist_version_id: latest.id, updated_at: Time.current)
      previous = checklist.label
      self.checklist_version = latest
      FlightOperations::CampaignEvents.new(self, actor:).checklist_changed(previous, signatures) if actor
    end
  end

  def owns_item?(item, user, flight: nil)
    owner = FlightOperationCrewMember.owner(item["owner"])
    return false if flight && owner == "pilot" && flight.pilot_id != user&.id

    signer?(owner, user)
  end

  def suggested_value(item)
    return unless item["mode"] == "supervised"

    case item["source"]
    when "aircraft" then aircraft&.registration
    when "mothership" then mothership
    end
  end

  def checks_for(list, day = day_for(list), flight: nil, include_skipped: false)
    checks.select do |check|
      (!flight || include_skipped || check.skipped_reason.blank?) && check.list == list && check.flight_id == flight&.id && (flight || check.day == day) && check.removed_at.nil?
    end.index_by(&:item_key)
  end

  def list_complete?(list, day = day_for(list))
    (checklist.phase(list)["items"].pluck("id") - checks_for(list, day).keys).empty?
  end

  def documents
    return FlightProcedures::DOCUMENTS unless checklist_version

    FlightProcedures::DOCUMENTS.merge("Check-list" => { version: checklist.label, edited_on: checklist.published_at.to_date.iso8601 })
  end

  def approval_of(document)
    current = documents.fetch(document)
    ids = pilots.map(&:id)
    return if ids.empty?

    procedure_approvals.find do |approval|
      ids.include?(approval.recorded_by_id) && approval.document == document &&
        approval.version == current[:version] && approval.source_edited_on == current[:edited_on]
    end
  end

  def wing
    aircraft if aircraft&.exowing?
  end

  def wing_revision(digest: nil)
    installed = wing
    return "" unless installed

    digest ||= installed.configuration_digest
    [ installed.id, digest, installed.wing_returns.maximum(:id), installed.wing_releases.maximum(:id),
      current_release(Time.current, installed:, digest:)&.id ].join("/")
  end

  def wing_in_use?
    return true if active_flight || aircraft.flights.exists?(status: "live")
    return true if aircraft.flights.where(id: FlightOperationCheck.signed.where(list: "flight_2").select(:flight_id))
      .where.not(id: FlightOperationCheck.signed.where(list: "flight_7").where.not(flight_id: nil).select(:flight_id)).exists?

    # An outstanding debrief belongs to its own campaign. Only a flight still
    # in progress can block a different campaign using the same aircraft.
    TestFlight.joins(:flight_operation).where(flight_operations: { aircraft_id: }, debriefed_at: nil)
      .includes(:actions).any? { |flight| !flight.state.ended? }
  end

  # A release follows one aircraft configuration, one campaign and one flight for up to 24 hours.
  def current_release(now = Time.current, installed: wing, digest: nil)
    return unless installed&.id == aircraft_id && installed&.releasable?

    release = installed.wing_releases.order(released_at: :desc, id: :desc).first
    return unless release && release.flight_operation_id == id && release.valid_at?(now)
    return if installed.wing_returns.where("returned_at >= ?", release.released_at).exists?
    return unless release.configuration_digest == (digest || installed.configuration_digest)

    last = test_flights.max_by(&:started_at)
    release unless last && release.released_at <= (last.state.ended_at || last.started_at)
  end

  def seat_mismatch?(now = Time.current)
    wing_setting = current_release(now)&.seat_setting.to_s
    [ pilot_seat_setting, wing_setting ].all?(&:present?) && !pilot_seat_setting.casecmp?(wing_setting)
  end

  def active_flight
    test_flights.select { |flight| !flight.debriefed? }.max_by(&:started_at)
  end

  # What still blocks the next flight, in the order to deal with it.
  def gates(now = Time.current)
    if (active = active_flight)
      return [ active.state.ended? ? "debrief" : "flight_in_progress" ]
    end

    prerequisites(now)
  end

  def prerequisites(now = Time.current)
    { "crew" => crew_complete?,
      "procedures" => FlightProcedures::DOCUMENTS.keys.all? { |document| approval_of(document) },
      "phase_00" => list_complete?("phase_00"),
      "phase_0" => list_complete?("phase_0", today(now)),
      "wing_release" => current_release(now).present? }.reject { |_, done| done }.keys
  end

  def followed_by?(user)
    user.present? && followers.any? { |follower| follower.user_id == user.id }
  end

  def team_members
    (team.to_a + crew_members.filter_map(&:user)).uniq
  end

  def flights_followed_by(user)
    return flights if user&.operations_access? || followed_by?(user)
    return flights if user&.id && crew_members.any? { |member| member.user_id == user.id }

    flights.none
  end

  def published_debrief_count
    FlightDebrief.available.where(flight_id: flights.select(:id)).distinct.count(:flight_id)
  end

  def flight_count(user)
    test_flights.size + flights_followed_by(user).where.not(id: test_flights.where.not(flight_id: nil).select(:flight_id)).count
  end

  def next_number
    test_flights.map(&:number).max.to_i + 1
  end

  def result_count(order, result)
    test_flights.count { |flight| flight.debriefed? && flight.results.any? { |entry| entry.item == order && entry.result == result } }
  end

  private

  # A name typed over the previous one must not keep the weather of another place.
  def unlink_renamed_place
    renamed = persisted? && will_save_change_to_location? && %w[place_name latitude longitude].none? { |key| will_save_change_to_attribute?(key) }
    assign_attributes(place_name: nil, latitude: nil, longitude: nil) if renamed || !(place_name && latitude && longitude)
  end

  def preserve_environment
    errors.add(:environment, "is fixed at creation") if will_save_change_to_environment?
  end

  def assign_reference
    return unless aircraft

    wing = Aircraft.lock.find(aircraft_id)
    unless wing.wing_number
      serial = wing.registration[/SN_(\d+)\z/, 1]
      IdentifierSequence.reserve_through!("wing_number", serial) if serial
      wing.update_column(:wing_number, serial ? serial.to_i : IdentifierSequence.next_value!("wing_number"))
    end
    number = IdentifierSequence.next_value!("campaign/#{environment}/#{aircraft_id}")
    self.reference = format("E%03d-%s%02d", wing.wing_number, tunnel? ? "T" : "S", number)
  end

  def planning?
    new_record? || %w[aircraft_id starts_on ends_on location mothership time_zone].any? { |key| will_save_change_to_attribute?(key) }
  end

  def validate_plan
    if (new_record? || will_save_change_to_aircraft_id?) && aircraft && !Aircraft.active.with_exowing.exists?(aircraft.id)
      errors.add(:aircraft, "must be registered as an Exowing in Hangar")
    end
    return if new_record? || !flights.exists?

    errors.add(:aircraft, "is fixed once a flight is linked") if will_save_change_to_aircraft_id?
    if starts_on && ends_on && flights.where.not(flown_on: starts_on..ends_on).exists?
      errors.add(:base, "The operation must cover all linked flight dates")
    end
  end

  # Flights that left keep the place they were flown from.
  def move_unflown_flights!
    unflown_flights.update_all(location:, location_source: nil, updated_at: Time.current)
  end

  def planned_items_must_be_in_program
    errors.add(:planned_items, "must be part of the test program") unless (planned_items - FlightProcedures::PROGRAM.keys).empty?
  end
end
