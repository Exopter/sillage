# A test flight campaign: who flies, what is signed before each flight, and its flights.
class FlightOperation < ApplicationRecord
  # From this hour the pilot packs for tomorrow.
  EQUIPMENT_TOMORROW_HOUR = 17

  belongs_to :aircraft, optional: true
  belongs_to :checklist_version, optional: true
  has_many :flights, dependent: :restrict_with_error
  before_create { self.checklist_version ||= ChecklistVersion.last }
  normalizes :mothership, with: ->(value) { value.to_s.squish }
  validates :mothership, length: { maximum: 200 }
  validates :mothership, :aircraft, presence: true, if: :planning?
  validate :validate_plan, if: :planning?
  belongs_to :created_by, class_name: "User", optional: true
  has_many :crew_members, class_name: "FlightOperationCrewMember", dependent: :destroy, inverse_of: :flight_operation
  has_many :checks, class_name: "FlightOperationCheck", dependent: :destroy, inverse_of: :flight_operation
  has_many :procedure_approvals, class_name: "FlightProcedureApproval", dependent: :destroy, inverse_of: :flight_operation
  has_many :wing_releases, dependent: :destroy, inverse_of: :flight_operation
  has_many :test_flights, dependent: :restrict_with_error, inverse_of: :flight_operation

  normalizes :name, :location, :pilot_seat_setting, with: ->(value) { value.to_s.squish }

  validates :name, :location, :starts_on, :ends_on, presence: true
  validates :name, :location, :pilot_seat_setting, length: { maximum: 200 }
  validates :time_zone, inclusion: { in: ->(_) { ActiveSupport::TimeZone::MAPPING.values } }
  validates :ends_on, comparison: { greater_than_or_equal_to: :starts_on }, if: -> { starts_on && ends_on }
  validate :planned_items_must_be_in_program

  scope :open, -> { where(closed_at: nil) }
  scope :ordered, -> { order(starts_on: :desc, id: :desc) }

  # One writer at a time; the revision moves once per recorded change.
  def record
    with_lock do
      result = yield
      update!(revision: revision + 1)
      result
    end
  end

  def closed?
    closed_at.present?
  end

  def zone
    ActiveSupport::TimeZone[time_zone]
  end

  def today(now = Time.current)
    now.in_time_zone(zone).to_date
  end

  def equipment_day(now = Time.current)
    local = now.in_time_zone(zone)
    local.hour >= EQUIPMENT_TOMORROW_HOUR ? local.to_date + 1 : local.to_date
  end

  # The day a list is signed for; phase 00 is signed once for the whole operation.
  def day_for(list, now = Time.current)
    { "phase_0" => today(now), "equipment" => equipment_day(now) }[list]
  end

  def crew_names
    crew_members.to_h { |member| [ member.role, member.name ] }
  end

  def crew_complete?
    (FlightOperationCrewMember::REQUIRED_ROLES - crew_names.keys).empty?
  end

  # One name signs both checks of a double-checked block.
  def lacks_second_person?
    names = crew_names.transform_values(&:downcase)
    names["pilot"].present? && names.values_at("rigger", "maintenance").include?(names["pilot"])
  end

  def pilot
    crew_members.find { |member| member.role == "pilot" }&.user
  end

  def chief_pilot?(user)
    user.present? && crew_members.any? { |member| member.role == "chiefPilot" && member.user_id == user.id }
  end

  def checklist
    checklist_version || (@baseline ||= ChecklistVersion.baseline)
  end

  def owns_item?(item, user)
    crew_members.any? { |member| member.role == item["owner"] && member.user_id == user.id }
  end

  def suggested_value(item)
    return unless item["mode"] == "supervised"

    case item["source"]
    when "aircraft" then aircraft&.registration
    when "fdr" then aircraft&.installed_fdr&.display_name
    when "pilot" then crew_names["pilot"]
    when "location" then location
    when "mothership" then mothership
    when "pilot_seat_setting" then pilot_seat_setting
    when "starts_on" then starts_on.iso8601
    when "ends_on" then ends_on.iso8601
    end
  end

  def checks_for(list, day = day_for(list), flight: nil)
    checks.select do |check|
      check.list == list && check.flight_id == flight&.id && (flight || check.day == day) && check.removed_at.nil?
    end.index_by(&:item_key)
  end

  def list_complete?(list, day = day_for(list))
    (checklist.phase(list)["items"].pluck("id") - checks_for(list, day).keys).empty?
  end

  def documents
    return FlightProcedures::DOCUMENTS unless checklist_version

    FlightProcedures::DOCUMENTS.merge("Check-list" => { version: checklist.label, edited_on: checklist.created_at.to_date.iso8601 })
  end

  def approval_of(document)
    current = documents.fetch(document)
    procedure_approvals.find { |approval| approval.document == document && approval.version == current[:version] && approval.source_edited_on == current[:edited_on] }
  end

  def wing
    return unless aircraft

    Assembly.where(assembly_type: "Exowing").joins(:installations).merge(aircraft.installations.active.recent).first
  end

  # Signed today, and after the end of the last flight.
  def current_release(now = Time.current)
    release = wing_releases.max_by(&:released_at)
    return unless release && today(release.released_at) == today(now)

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

    { "crew" => crew_complete?,
      "procedures" => FlightProcedures::DOCUMENTS.keys.all? { |document| approval_of(document) },
      "phase_00" => list_complete?("phase_00"),
      "phase_0" => list_complete?("phase_0", today(now)),
      "wing_release" => current_release(now).present? }.reject { |_, done| done }.keys
  end

  def flight_count(user)
    test_flights.size + flights.visible_to(user).where.not(id: test_flights.where.not(flight_id: nil).select(:flight_id)).count
  end

  def next_number
    test_flights.map(&:number).max.to_i + 1
  end

  def result_count(order, result)
    test_flights.count { |flight| flight.debriefed? && flight.results.any? { |entry| entry.item == order && entry.result == result } }
  end

  private

  def planning?
    new_record? || %w[aircraft_id starts_on ends_on location mothership time_zone].any? { |key| will_save_change_to_attribute?(key) }
  end

  def validate_plan
    if (new_record? || will_save_change_to_aircraft_id?) && aircraft && !Aircraft.active.with_exowing.exists?(aircraft.id)
      errors.add(:aircraft, "must have an Exowing installed in Hangar")
    end
    return if new_record? || !flights.exists?

    if will_save_change_to_aircraft_id? || will_save_change_to_location? || will_save_change_to_time_zone?
      errors.add(:base, "The wing, time zone and location are fixed once a flight is linked")
    end
    if starts_on && ends_on && flights.where.not(flown_on: starts_on..ends_on).exists?
      errors.add(:base, "The operation must cover all linked flight dates")
    end
  end

  def planned_items_must_be_in_program
    errors.add(:planned_items, "must be part of the test program") unless (planned_items - FlightProcedures::PROGRAM.keys).empty?
  end
end
