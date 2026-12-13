class RecordWingReturns < ActiveRecord::Migration[8.1]
  def change
    create_table :wing_returns do |t|
      t.references :assembly, null: false, foreign_key: true
      t.references :flight, index: { unique: true }, foreign_key: { on_delete: :nullify }
      t.string :flight_code, null: false
      t.datetime :returned_at, null: false
      t.timestamps
    end
    add_index :wing_returns, [ :assembly_id, :returned_at ]
    add_index :wing_releases, [ :assembly_id, :released_at ]
  end
end
