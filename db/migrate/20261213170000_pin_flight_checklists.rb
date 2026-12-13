class PinFlightChecklists < ActiveRecord::Migration[8.1]
  def change
    add_reference :flights, :checklist_version, foreign_key: true
    add_reference :flight_operation_checks, :checklist_version, foreign_key: true

    reversible do |dir|
      dir.up do
        %w[flights flight_operation_checks].each do |table|
          execute <<~SQL
            UPDATE #{table} AS records
               SET checklist_version_id = campaigns.checklist_version_id
              FROM flight_operations AS campaigns
             WHERE records.flight_operation_id = campaigns.id
               AND campaigns.checklist_version_id IS NOT NULL
               #{ "AND records.removed_at IS NULL" if table == "flight_operation_checks" }
          SQL
        end
      end
    end
  end
end
