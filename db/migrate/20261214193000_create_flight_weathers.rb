class CreateFlightWeathers < ActiveRecord::Migration[8.1]
  def change
    create_table :flight_weathers do |t|
      t.references :flight, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.jsonb :observation, null: false, default: {}
      t.jsonb :revisions, null: false, default: []
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
  end
end
