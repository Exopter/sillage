# A test flight campaign: who flies, what is signed before each flight, and its flights.
class FlightOperation < ApplicationRecord
  # From this hour the pilot packs for tomorrow.
  EQUIPMENT_TOMORROW_HOUR = 17

  belongs_to :aircraft, optional: true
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

  def checks_for(list, day = day_for(list))
    checks.select { |check| check.list == list && check.day == day && check.removed_at.nil? }.index_by(&:item_key)
  end

  def list_complete?(list, day = day_for(list))
    (FlightProcedures::LISTS.fetch(list).pluck("id") - checks_for(list, day).keys).empty?
  end

  def approval_of(document)
    current = FlightProcedures::DOCUMENTS.fetch(document)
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

  def next_number
    test_flights.map(&:number).max.to_i + 1
  end

  def result_count(order, result)
    test_flights.count { |flight| flight.debriefed? && flight.results.any? { |entry| entry.item == order && entry.result == result } }
  end

  private

  def planned_items_must_be_in_program
    errors.add(:planned_items, "must be part of the test program") unless (planned_items - FlightProcedures::PROGRAM.keys).empty?
  end
end
