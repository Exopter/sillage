# Test flight campaigns: preparation, crew and check-lists around ordinary flights.
class CreateFlightOperations < ActiveRecord::Migration[8.1]
  def change
    create_table :flight_operations do |t|
      t.string :name, null: false
      t.date :starts_on, null: false
      t.date :ends_on, null: false
      t.string :location, null: false
      t.string :time_zone, null: false, default: "Europe/Paris"
      t.references :aircraft, foreign_key: true
      t.string :pilot_seat_setting, null: false, default: ""
      t.integer :planned_items, array: true, null: false, default: []
      # Counts every change, so a phone knows what it has not seen.
      t.integer :revision, null: false, default: 0
      t.datetime :closed_at
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
      t.check_constraint "ends_on >= starts_on", name: "flight_operations_dates"
    end

    create_table :flight_operation_crew_members do |t|
      t.references :flight_operation, null: false, foreign_key: true, index: false
      t.string :role, null: false
      t.string :name, null: false
      t.references :user, foreign_key: { on_delete: :nullify }
      t.timestamps
      t.index [ :flight_operation_id, :role ], unique: true, name: "index_operation_crew_on_role"
    end

    create_table :flight_operation_checks do |t|
      t.references :flight_operation, null: false, foreign_key: true, index: false
      t.string :list, null: false
      t.date :day
      t.string :item_key, null: false
      t.string :signer_name, null: false
      t.datetime :signed_at, null: false
      t.string :note
      t.string :skipped_reason
      t.references :recorded_by, foreign_key: { to_table: :users, on_delete: :nullify }
      # A signature taken back stays on record.
      t.datetime :removed_at
      t.timestamps
      t.index [ :flight_operation_id, :list, :day, :item_key ], unique: true, nulls_not_distinct: true,
        where: "removed_at IS NULL", name: "index_operation_checks_in_force"
      t.check_constraint "(list = 'phase_00') = (day IS NULL)", name: "flight_operation_checks_day"
    end

    create_table :flight_procedure_approvals do |t|
      t.references :flight_operation, null: false, foreign_key: true, index: false
      t.string :document, null: false
      t.string :version, null: false
      t.string :source_edited_on, null: false
      t.string :signer_name, null: false
      t.datetime :approved_at, null: false
      t.references :recorded_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
      t.index [ :flight_operation_id, :document, :version, :source_edited_on ], unique: true, name: "index_procedure_approvals_on_version"
    end

    create_table :wing_releases do |t|
      t.references :flight_operation, null: false, foreign_key: true
      t.references :assembly, foreign_key: true
      t.string :uid, null: false
      t.string :signer_name, null: false
      t.datetime :released_at, null: false
      t.string :seat_setting, null: false, default: ""
      t.text :remarks, null: false, default: ""
      t.references :recorded_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
      t.index [ :flight_operation_id, :uid ], unique: true
    end

    create_table :test_flights do |t|
      t.references :flight_operation, null: false, foreign_key: true, index: false
      # The operational record outlives its recording.
      t.references :flight, foreign_key: { on_delete: :nullify }, index: { unique: true }
      t.string :uid, null: false
      t.integer :number, null: false
      t.datetime :started_at, null: false
      t.string :checklist_version, null: false
      t.string :emergency_version, null: false
      t.string :seat_setting, null: false, default: ""
      t.jsonb :crew, null: false, default: {}
      t.integer :items, array: true, null: false, default: []
      t.string :drop_altitude
      t.text :exit_quality
      t.text :feeling
      t.text :findings
      t.string :debriefed_by
      t.datetime :debriefed_at
      t.references :recorded_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
      t.index [ :flight_operation_id, :uid ], unique: true
      t.index [ :flight_operation_id, :number ], unique: true
    end

    create_table :test_flight_actions do |t|
      t.references :test_flight, null: false, foreign_key: true, index: false
      t.string :uid, null: false
      t.string :kind, null: false
      t.string :block
      t.integer :phase
      t.string :emergency_code
      t.text :reason
      t.string :signer_name, null: false
      t.datetime :occurred_at, null: false
      t.datetime :undone_at
      t.references :recorded_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
      t.index [ :test_flight_id, :uid ], unique: true
    end

    create_table :test_flight_results do |t|
      t.references :test_flight, null: false, foreign_key: true, index: false
      t.integer :item, null: false
      t.string :result, null: false
      t.timestamps
      t.index [ :test_flight_id, :item ], unique: true
    end
  end
end
