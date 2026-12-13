# Published versions are immutable. Each operation keeps the version it started with.
class ChecklistVersion < ApplicationRecord
  belongs_to :author, class_name: "User", optional: true
  has_many :flight_operations, dependent: :restrict_with_error

  SOURCES = { "location" => "Location", "mothership" => "Mothership", "aircraft" => "Wing registration",
    "starts_on" => "Start date", "ends_on" => "End date", "pilot_seat_setting" => "Pilot seat setting",
    "pilot" => "Pilot name", "fdr" => "Installed FDR" }.freeze
  PREPARATION = {
    "phase_00" => [ "00", "Operation preparation" ],
    "phase_0" => [ "0", "Daily preparation" ],
    "equipment" => [ "", "Pilot equipment" ]
  }.freeze

  def self.baseline
    phases = PREPARATION.map do |key, (number, name)|
      items = FlightProcedures::LISTS.fetch(key).map do |item|
        item.merge("owner" => (key == "equipment" ? "pilot" : "chiefPilot"), "mode" => "manual")
      end
      { "key" => key, "number" => number, "name" => name, "items" => items }
    end
    FlightProcedures::PHASES.each_value do |phase|
      items = phase["blocks"].flat_map do |block|
        block["items"].map do |item|
          item.merge("group" => block["title"], "block" => block["id"], "detail" => item["check"], "owner" => "pilot", "mode" => "manual")
        end
      end
      phases << { "key" => "flight_#{phase["number"]}", "number" => phase["number"].to_s, "name" => phase["name"], "items" => items }
    end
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

  def revise!(key, attributes, item_id: nil, remove: false)
    raise ActiveRecord::ReadOnlyRecord if persisted?

    entry = key == "new" ? { "key" => SecureRandom.uuid, "items" => [] } : phase(key)
    if item_id
      edit_item(entry, item_id, attributes, remove)
    elsif remove
      errors.add(:base, "Built-in phases cannot be removed") if built_in?(entry)
      phases.delete(entry)
    else
      entry["name"] = attributes[:name].to_s.squish
      entry["number"] = attributes[:number].to_s.strip unless PREPARATION.key?(key)
      errors.add(:base, "Enter a phase name (up to 100 characters)") unless entry["name"].length.in?(1..100)
      unless key == "equipment" || entry["number"].match?(/\A(?:00|0|[1-9]\d{0,2})\z/)
        errors.add(:base, "Enter a phase number from 1 to 999")
      end
      if phases.any? { |other| other != entry && other["number"] == entry["number"] }
        errors.add(:base, "That phase number is already in use")
      end
      phases << entry if key == "new"
      phases.replace(phases.select { |p| PREPARATION.key?(p["key"]) } + flight_phases.sort_by { |p| p["number"].to_i })
    end
    raise ActiveRecord::RecordInvalid, self if errors.any?

    save!
    entry["key"]
  end

  def built_in?(entry)
    PREPARATION.key?(entry["key"]) || entry["key"].start_with?("flight_")
  end

  private

  def edit_item(entry, id, attributes, remove)
    items = entry["items"]
    item = id == "new" ? { "id" => SecureRandom.uuid } : items.find { |i| i["id"] == id }
    raise ActiveRecord::RecordNotFound unless item
    if remove
      errors.add(:base, "Keep at least one preparation item") if PREPARATION.key?(entry["key"]) && items.one?
      return items.delete(item)
    end

    %w[title detail owner mode source].each { |field| item[field] = attributes[field].to_s.strip }
    errors.add(:base, "Enter a title (up to 200 characters)") unless item["title"].length.in?(1..200)
    errors.add(:base, "Instructions exceed 2,000 characters") if item["detail"].length > 2_000
    errors.add(:base, "Select a crew role") unless FlightOperationCrewMember::ROLES.key?(item["owner"])
    errors.add(:base, "Select a validation mode") unless item["mode"].in?(%w[manual supervised])
    if item["mode"] == "manual"
      item.delete("source")
    elsif !SOURCES.key?(item["source"])
      errors.add(:base, "Select a source for supervised validation")
    end
    position = attributes[:position].presence&.to_i || (items.index(item) || items.size) + 1
    items.delete(item)
    items.insert(position.clamp(1, items.size + 1) - 1, item)
  end
end
