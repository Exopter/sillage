class CreateFirmwarePublications < ActiveRecord::Migration[8.1]
  def change
    create_table :firmware_publications do |t|
      t.string :model, null: false
      t.string :revision, null: false
      t.string :version, null: false
      t.jsonb :manifest, null: false
      t.boolean :active, default: false, null: false
      t.references :publisher, null: false, foreign_key: { to_table: :users }
      t.timestamps
      t.index [ :model, :version ], unique: true
      t.index [ :model, :revision ], unique: true, where: "active"
    end
    add_column :embedded_controllers, :firmware_update, :jsonb, null: false, default: {}
  end
end
