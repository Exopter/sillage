module ExowingChecklist
  def self.phases(version)
    phases = JSON.parse(Rails.root.join("config/checklists/exowing_#{version}_fr.json").read)
    phases.each do |phase|
      number = phase.fetch("number")
      phase["key"] = %w[00 0].include?(number) ? "phase_#{number}" : "flight_#{number}"
      phase["locale"] = "fr"
      phase["items"] = phase.fetch("items").each_with_index.map do |(title, detail, group), index|
        { "id" => "#{version}.#{number}.#{index + 1}", "title" => title, "detail" => detail,
          "group" => group, "owner" => "pilot", "mode" => "manual" }.compact
      end
    end
  end
end
