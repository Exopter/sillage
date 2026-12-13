class ScopeChecklistApprovalsToPilot < ActiveRecord::Migration[8.1]
  def change
    remove_index :flight_procedure_approvals, %i[flight_operation_id document version source_edited_on],
      name: "index_procedure_approvals_on_version", unique: true
    add_index :flight_procedure_approvals, %i[flight_operation_id document version source_edited_on recorded_by_id],
      name: "index_procedure_approvals_on_version_and_pilot", unique: true
  end
end
