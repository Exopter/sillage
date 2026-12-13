# Local web release from the French pilot checklists dated 2026-12-13.
# https://app.notion.com/p/435e497e504f8191a157f6406a21e540
# https://app.notion.com/p/435e497e504f8167af68fec6eec79adc
raise "Local checklist installation only" unless Rails.env.development? || Rails.env.test?

phases = JSON.parse(Rails.root.join("config/checklists/exowing_v06_fr.json").read)
phases.each do |phase|
  number = phase.fetch("number")
  phase["key"] = %w[00 0].include?(number) ? "phase_#{number}" : "flight_#{number}"
  phase["locale"] = "fr"
  phase["items"] = phase.fetch("items").each_with_index.map do |(title, detail, group), index|
    { "id" => "v06.#{number}.#{index + 1}", "title" => title, "detail" => detail,
      "group" => group, "owner" => "pilot", "mode" => "manual" }.compact
  end
end

ChecklistVersion.transaction do
  ChecklistVersion.connection.execute("LOCK TABLE checklist_versions IN SHARE ROW EXCLUSIVE MODE")
  next if ChecklistVersion.current.label == "V0.6" && ChecklistVersion.current.phases == phases

  raise "Review existing releases or drafts before installing V0.6" if ChecklistVersion.exists?

  release = ChecklistVersion.create!(phases:, version_label: "V0.6", published_at: Time.current)
  FlightOperation.where(checklist_version_id: nil).find_each do |campaign|
    campaign.with_lock do
      # Preserve the signature history without counting old checks against the new list.
      campaign.checks.in_force.update_all(removed_at: Time.current)
      campaign.update_columns(checklist_version_id: release.id, revision: campaign.revision + 1, updated_at: Time.current)
    end
  end
end
