# Headings live between checks, including at the end of an empty phase.
# Older versions only have a group label on each check.
class ChecklistLayout
  # The trigger tells the onboard Display when a climb section becomes active.
  Heading = Data.define(:id, :title, :trigger) do
    def initialize(id:, title:, trigger: nil) = super
  end

  attr_reader :rows

  def initialize(phase)
    @phase = phase
    @rows = phase.fetch("items").dup
    sections = phase["sections"] || inferred_sections
    sections.reverse_each do |section|
      rows.insert(section.fetch("offset"), Heading.new(id: section.fetch("id"), title: section.fetch("title"), trigger: section["trigger"]))
    end
    @original_rows = rows.dup
  end

  def headings
    rows.grep(Heading)
  end

  def groups
    result = [ [ nil, [], nil ] ]
    rows.each do |row|
      if row.is_a?(Heading)
        result << [ row.title, [], row.trigger ]
      else
        result.last[1] << row
      end
    end
    result.reject { |title, items| title.nil? && items.empty? }
  end

  def heading(id)
    headings.find { |row| row.id == id } || raise(ActiveRecord::RecordNotFound)
  end

  def start_position(section)
    rows.take_while { |row| row != section }.grep(Hash).size + 1
  end

  def revise(section, title, position, trigger = section&.trigger)
    return rows.delete(section) unless title

    replacement = Heading.new(id: section&.id || SecureRandom.uuid, title:, trigger:)
    if section && start_position(section) == position
      rows[rows.index(section)] = replacement
    else
      rows.delete(section) if section
      target = @phase.fetch("items")[position - 1]
      rows.insert(rows.index(target) || rows.size, replacement)
    end
  end

  def place(item, position)
    rows.delete(item)
    raise ActionController::BadRequest unless position.is_a?(Integer) && position.between?(1, rows.size + 1)

    rows.insert(position - 1, item)
  end

  def apply
    return if rows == @original_rows

    items = []
    sections = []
    group = nil
    rows.each do |row|
      if row.is_a?(Heading)
        group = row.title
        sections << { "id" => row.id, "title" => group, "offset" => items.size, "trigger" => row.trigger }.compact
      else
        if group
          row["group"] = group
        else
          row.delete("group")
        end
        items << row
      end
    end
    @phase["items"] = items
    @phase["sections"] = sections if sections.any? || @phase["sections"]
  end

  private

  def inferred_sections
    rows.each_with_index.filter_map do |item, index|
      next if item["group"].blank? || (index.positive? && rows[index - 1]["group"] == item["group"])

      { "id" => item["id"], "title" => item["group"], "offset" => index }
    end
  end
end
