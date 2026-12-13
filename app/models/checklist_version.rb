# Published versions are immutable. Campaigns can explicitly adopt the latest release.
class ChecklistVersion < ApplicationRecord
  belongs_to :author, class_name: "User", optional: true
  has_many :flight_operations, dependent: :restrict_with_error

  PREPARATION = {
    "phase_00" => [ "00", "Pre-ops" ],
    "phase_0" => [ "0", "Daily" ]
  }.freeze
  SOURCES = { "aircraft" => "Wing registration", "mothership" => "Mothership" }.freeze
  SUPERVISED = [
    { "id" => "park.wing", "title" => "Assigned wing", "source" => "aircraft" },
    { "id" => "park.mothership", "title" => "Mothership", "source" => "mothership" }
  ].freeze

  TRIGGERS = {
    "height_ft" => { label: "Height above landing site (ft)", range: 100..30_000 },
    "flight_level" => { label: "Flight level", range: 10..300 }
  }.freeze

  def self.trigger_label(trigger)
    trigger["type"] == "flight_level" ? format("FL%03d", trigger["value"]) : "#{trigger["value"]} ft"
  end

  def self.baseline
    phases = PREPARATION.map do |key, (number, name)|
      items = FlightProcedures::LISTS.fetch(key).map do |item|
        item.merge("owner" => "flightOperator", "mode" => "manual")
      end
      if key == "phase_0"
        items.concat(FlightProcedures::LISTS.fetch("equipment").map { |item| item.merge("owner" => "pilot", "mode" => "manual") })
      end
      { "key" => key, "number" => number, "name" => name, "items" => items }
    end
    FlightProcedures::PHASES.each_value do |phase|
      items = phase["blocks"].flat_map do |block|
        block["items"].map do |item|
          owner = item["id"] == "1.initial-conditions.parachutes-main-reserve-wing-rescue-parachute" ? "maintenance" : "pilot"
          item.merge("group" => block["title"], "block" => block["id"], "detail" => item["check"], "owner" => owner, "mode" => "manual")
        end
      end
      if phase["number"] == 1
        items = SUPERVISED.map do |item|
          item.merge("owner" => "pilot", "mode" => "supervised", "detail" => "Confirm against the operation.")
        end + items
      end
      phases << { "key" => "flight_#{phase["number"]}", "number" => phase["number"].to_s, "name" => phase["name"], "items" => items }
    end
    phases << { "key" => "debrief", "number" => (FlightProcedures::PHASES.keys.max + 1).to_s, "name" => "Debrief", "items" => [] }
    new(phases:)
  end

  scope :published, -> { where.not(published_at: nil).order(published_at: :desc, id: :desc) }
  scope :drafts, -> { where(published_at: nil) }

  def self.current
    published.first || baseline
  end

  def self.release(key)
    case key
    when "latest" then current
    when "baseline" then baseline
    when /\A[0-9]+\z/ then published.find(key)
    else raise ActiveRecord::RecordNotFound
    end
  end

  def draft?
    base_label.present? && published_at.nil?
  end

  def readonly?
    super || (persisted? && published_at_in_database.present?)
  end

  def label
    return FlightProcedures::CONTENT.fetch("checklistVersion") unless persisted?

    version_label || "Draft"
  end

  def revision
    persisted? ? "#{id}:#{lock_version}" : "baseline"
  end

  def publish!(number, author)
    raise ActiveRecord::ReadOnlyRecord unless draft?

    value = number.to_s.strip.sub(/\Av/i, "")
    unless value.match?(/\A(?:0|[1-9]\d{0,5})(?:\.(?:0|[1-9]\d{0,5})){1,2}\z/)
      errors.add(:base, "Use a version number such as 0.6 or 1.0.1.")
    end
    if "V#{value}" == FlightProcedures::CONTENT.fetch("checklistVersion") || self.class.published.exists?(version_label: "V#{value}")
      errors.add(:base, "This version number is already published.")
    end
    raise ActiveRecord::RecordInvalid, self if errors.any?

    update!(version_label: "V#{value}", published_at: Time.current, author:)
  end

  def phase(key)
    phases.find { |entry| entry["key"] == key } || raise(ActiveRecord::RecordNotFound)
  end

  def title(entry)
    [ entry["number"].presence, entry["name"] ].compact.join(" · ")
  end

  def french?
    phases.first&.fetch("locale", nil) == "fr"
  end

  def flight_phases
    phases.reject { |entry| PREPARATION.key?(entry["key"]) }
  end

  def revise_section!(key, id, title:, position:, trigger: nil, remove: false)
    raise ActiveRecord::ReadOnlyRecord unless draft?

    entry = phase(key)
    layout = ChecklistLayout.new(entry)
    section = layout.heading(id) unless id == "new"
    raise ActiveRecord::RecordNotFound if remove && !section

    title = title.to_s.strip
    unless remove
      errors.add(:base, "Enter a section name (up to 200 characters)") unless title.length.in?(1..200)
      errors.add(:base, "Choose a starting item") unless position.between?(1, entry["items"].size + 1)
      # Without a trigger in the request, the section keeps the one it has.
      trigger = trigger ? parse_trigger(trigger, entry) : section&.trigger
      raise ActiveRecord::RecordInvalid, self if errors.any?
    end

    layout.revise(section, (title unless remove), position, trigger)
    layout.apply
    save_changes!
  end

  def move!(key, item_id, position, with_headings: false)
    raise ActiveRecord::ReadOnlyRecord unless draft?

    items = phase(key).fetch("items")
    source = items.index { |item| item["id"] == item_id }
    raise ActiveRecord::RecordNotFound unless source
    if with_headings || phase(key)["sections"]
      layout = ChecklistLayout.new(phase(key))
      item = items.fetch(source)
      unless with_headings
        raise ActionController::BadRequest unless position.is_a?(Integer) && position.between?(1, items.size)
        position = layout.rows.index(items.fetch(position - 1)) + 1
      end
      layout.place(item, position)
      layout.apply
      return save_changes!
    end
    raise ActionController::BadRequest unless position.is_a?(Integer) && position.between?(1, items.size)

    items.insert(position - 1, items.delete_at(source))
    save_changes!
  end

  def revise!(key, attributes, item_id:, remove: false)
    raise ActiveRecord::ReadOnlyRecord unless draft?

    items = phase(key).fetch("items")
    item = item_id == "new" ? { "id" => SecureRandom.uuid, "mode" => "manual" } : items.find { |i| i["id"] == item_id }
    raise ActiveRecord::RecordNotFound unless item && item["mode"] == "manual"

    layout = ChecklistLayout.new(phase(key))
    if remove
      errors.add(:base, "Keep at least one preparation item") if PREPARATION.key?(key) && items.one?
      layout.rows.delete(item)
    else
      edit_item(item, attributes)
      field = layout.headings.any? ? :row_position : :position
      position = attributes[field].presence&.to_i || (layout.rows.index(item) || layout.rows.size) + 1
      layout.place(item, position)
    end
    raise ActiveRecord::RecordInvalid, self if errors.any?

    layout.apply
    save_changes!
  end

  private

  def save_changes!
    return if new_record? && phases == self.class.current.phases

    save!
  end

  def parse_trigger(trigger, entry)
    type = trigger[:type].to_s
    return if type.blank?

    limits = TRIGGERS[type]&.fetch(:range)
    value = Integer(trigger[:value].to_s.strip, 10, exception: false)
    if !limits || PREPARATION.key?(entry["key"])
      errors.add(:base, "Choose a Display activation for a flight phase")
    elsif !limits.cover?(value)
      errors.add(:base, "Enter a whole number from #{limits.min} to #{limits.max} for the Display activation")
    end
    { "type" => type, "value" => value }
  end

  def edit_item(item, attributes)
    item["notePrompt"] = attributes[:note_prompt].to_s.strip
    %w[title detail owner].each { |field| item[field] = attributes[field].to_s.strip }
    item.delete("notePrompt") if item["notePrompt"].blank?
    errors.add(:base, "Note prompt exceeds 200 characters") if item["notePrompt"].to_s.length > 200
    errors.add(:base, "Enter a title (up to 200 characters)") unless item["title"].length.in?(1..200)
    errors.add(:base, "Instructions exceed 2,000 characters") if item["detail"].length > 2_000
    errors.add(:base, "Select a crew role") unless FlightOperationCrewMember::SIGNERS.key?(item["owner"])
  end
end
