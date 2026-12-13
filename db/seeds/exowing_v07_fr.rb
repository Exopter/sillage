# French pilot reference, 2026-12-13. Publication stays with the editor.
# https://app.notion.com/p/435e497e504f8191a157f6406a21e540
# https://app.notion.com/p/435e497e504f8167af68fec6eec79adc
raise "Local checklist import only" unless Rails.env.development? || Rails.env.test?

require_relative "exowing_checklist"
phases = ExowingChecklist.phases("v07")

ChecklistVersion.transaction do
  ChecklistVersion.connection.execute("LOCK TABLE checklist_versions IN SHARE ROW EXCLUSIVE MODE")
  current = ChecklistVersion.current
  draft = ChecklistVersion.drafts.first
  next if current.phases == phases || draft&.phases == phases

  raise "Review the existing checklist draft before importing" if draft
  unless current.label == "V0.6" && current.phases == ExowingChecklist.phases("v06")
    raise "Expected the original French V0.6 checklist"
  end

  ChecklistVersion.create!(phases:, base_label: current.label)
end
