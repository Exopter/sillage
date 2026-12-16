module FlightCommentsHelper
  DEBRIEF_LABEL = /\A(?<label>\p{L}[\p{L} '\u2019\/-]{1,39}?)\s*:\s+(?<text>\S.*)\z/
  DEBRIEF_HEADING = /\A(?<label>\p{L}[\p{L} '\u2019\/-]{1,39}?)\s*:\z/
  DEBRIEF_ACTIONS = /\A(?:(?:next\s+)?actions?|to-?\s?do|prochaines?\s+actions?|\u00e0\s+faire)\z/i
  DEBRIEF_BULLET = /\A[-*\u2022]\s+/

  def comment_author_name(user)
    user.email_address.split("@").first.split(/[._-]/).map(&:capitalize).join(" ")
  end

  # Debrief summaries are groups of short notes: a "Label:" line, then "- note"
  # lines. A repeated label joins its first group and the "Actions" group comes
  # last, as a to-do list. Older entries hold one
  # "Label: text" line per section, sometimes with Markdown bullets and bold.
  # Every fragment is escaped by content_tag and safe_join.
  def debrief_summary(text)
    content_tag(:ul, class: "flight-debrief-summary") do
      safe_join(debrief_sections(text).map { |section| debrief_section(section) })
    end
  end

  # A checklist cell stays in the grid when its point was not captured.
  def debrief_checklist_value(value)
    return value if value.present?

    safe_join([ tag.span("\u2014", aria: { hidden: true }), tag.span("Not recorded", class: "sr-only") ])
  end

  private

  def debrief_sections(text)
    sections = []
    group = nil
    text.to_s.lines.each do |raw|
      line = raw.strip
      next if line.blank?

      bullet = line.match?(DEBRIEF_BULLET)
      plain = line.sub(DEBRIEF_BULLET, "").gsub(/\*\*(.+?)\*\*/, "\\1").strip
      if (heading = DEBRIEF_HEADING.match(plain))
        # A label said twice is one group: the pilot may come back to a phase later in the debrief.
        label = heading[:label].strip
        group = sections.find { |section| section[:label]&.casecmp?(label) }
        sections << (group = { label:, notes: [] }) unless group
      elsif group && (bullet || !DEBRIEF_LABEL.match?(plain))
        group[:notes] << plain
      else
        group = nil
        sections << { line: plain }
      end
    end
    sections.reject { |section| section[:notes]&.empty? }.partition { |section| !DEBRIEF_ACTIONS.match?(section[:label].to_s) }.flatten
  end

  def debrief_section(section)
    return content_tag(:li, debrief_line(section[:line])) if section[:line]

    actions = DEBRIEF_ACTIONS.match?(section[:label])
    content_tag(:li, class: ("is-actions" if actions)) do
      safe_join([
        content_tag(:strong, section[:label]),
        content_tag(:ul, class: "flight-debrief-notes") { safe_join(section[:notes].map { |note| content_tag(:li, note) }) }
      ])
    end
  end

  def debrief_line(plain)
    match = DEBRIEF_LABEL.match(plain)
    return plain unless match

    safe_join([ content_tag(:strong, match[:label].strip), match[:text] ])
  end
end
