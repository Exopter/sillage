# Signed recorder firmware images offered to the mobile app for OTA updates.
class CreateFirmwareReleases < ActiveRecord::Migration[8.1]
  def change
    create_table :firmware_releases do |t|
      t.string :model, null: false
      t.integer :major, null: false
      t.integer :minor, null: false
      t.integer :patch, null: false
      t.bigint :byte_size, null: false
      t.string :sha256, null: false
      t.string :signature, null: false
      t.text :notes, null: false, default: ""
      # Kept when the publishing admin deletes their account.
      t.references :published_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :released_at, null: false
      t.timestamps
    end
    add_index :firmware_releases, %i[model major minor patch], unique: true, name: "one_firmware_release_per_version"
  end
end
