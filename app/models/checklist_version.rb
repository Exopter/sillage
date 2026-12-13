# Published versions are immutable. Each operation keeps the version it started with.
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

  def self.current
    last || baseline
  end

  def label
    id ? "Revision #{id}" : FlightProcedures::CONTENT["checklistVersion"]
  end

  def phase(key)
    phases.find { |entry| entry["key"] == key } || raise(ActiveRecord::RecordNotFound)
  end

  def title(entry)
    [ ("Phase #{entry["number"]}" if entry["number"].present?), entry["name"] ].compact.join(" · ")
  end

  def flight_phases
    phases.reject { |entry| PREPARATION.key?(entry["key"]) }
  end

  def move!(key, item_id, position)
    raise ActiveRecord::ReadOnlyRecord if persisted?

    items = phase(key).fetch("items")
    source = items.index { |item| item["id"] == item_id }
    raise ActiveRecord::RecordNotFound unless source
    raise ActionController::BadRequest unless position.is_a?(Integer) && position.between?(1, items.size)

    items.insert(position - 1, items.delete_at(source))
    save!
  end

  def revise!(key, attributes, item_id:, remove: false)
    raise ActiveRecord::ReadOnlyRecord if persisted?

    items = phase(key).fetch("items")
    item = item_id == "new" ? { "id" => SecureRandom.uuid, "mode" => "manual" } : items.find { |i| i["id"] == item_id }
    raise ActiveRecord::RecordNotFound unless item && item["mode"] == "manual"

    if remove
      errors.add(:base, "Keep at least one preparation item") if PREPARATION.key?(key) && items.one?
      items.delete(item)
    else
      edit_item(items, item, attributes)
    end
    raise ActiveRecord::RecordInvalid, self if errors.any?

    save!
  end

  private

  def edit_item(items, item, attributes)
    item["notePrompt"] = attributes[:note_prompt].to_s.strip
    %w[title detail owner].each { |field| item[field] = attributes[field].to_s.strip }
    item.delete("notePrompt") if item["notePrompt"].blank?
    errors.add(:base, "Note prompt exceeds 200 characters") if item["notePrompt"].to_s.length > 200
    errors.add(:base, "Enter a title (up to 200 characters)") unless item["title"].length.in?(1..200)
    errors.add(:base, "Instructions exceed 2,000 characters") if item["detail"].length > 2_000
    errors.add(:base, "Select a crew role") unless FlightOperationCrewMember::SIGNERS.key?(item["owner"])
    position = attributes[:position].presence&.to_i || (items.index(item) || items.size) + 1
    items.delete(item)
    items.insert(position.clamp(1, items.size + 1) - 1, item)
  end
end
