class ConfigureFlightOperations < ActiveRecord::Migration[8.1]
  def up
    create_table :checklist_versions do |t|
      t.jsonb :phases, null: false
      t.references :author, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
    end
    add_reference :flight_operations, :checklist_version, foreign_key: true
    add_column :flight_operations, :mothership, :string
    add_reference :flights, :flight_operation, foreign_key: true
    execute <<~SQL
      UPDATE flights SET flight_operation_id = test_flights.flight_operation_id
      FROM test_flights WHERE test_flights.flight_id = flights.id
    SQL
    add_reference :flight_operation_checks, :flight, foreign_key: { on_delete: :cascade }
    remove_index :flight_operation_checks, name: "index_operation_checks_in_force"
    add_index :flight_operation_checks, %i[flight_operation_id flight_id list day item_key],
      unique: true, where: "removed_at IS NULL", nulls_not_distinct: true, name: "index_operation_checks_in_force"
  end

  def down
    remove_index :flight_operation_checks, name: "index_operation_checks_in_force"
    raise ActiveRecord::IrreversibleMigration if select_value("SELECT 1 FROM flight_operation_checks WHERE flight_id IS NOT NULL LIMIT 1")
    remove_reference :flight_operation_checks, :flight, foreign_key: true
    add_index :flight_operation_checks, %i[flight_operation_id list day item_key],
      unique: true, where: "removed_at IS NULL", nulls_not_distinct: true, name: "index_operation_checks_in_force"
    remove_reference :flights, :flight_operation, foreign_key: true
    remove_column :flight_operations, :mothership
    remove_reference :flight_operations, :checklist_version, foreign_key: true
    drop_table :checklist_versions
  end
end
