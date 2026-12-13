class CreateFlightNotifications < ActiveRecord::Migration[8.1]
  def change
    create_table :push_devices do |t|
      t.references :app_token, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :token, null: false, index: { unique: true }
      t.string :platform, null: false
      t.timestamps
    end

    create_table :flight_notifications do |t|
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :flight_operation, null: false, foreign_key: { on_delete: :cascade }
      t.string :key, null: false
      t.string :title, null: false
      t.string :body, null: false
      t.string :path
      t.datetime :expires_at, null: false
      t.datetime :sent_at
      t.timestamps
      t.index %i[user_id flight_operation_id key], unique: true, name: "index_flight_notifications_once"
    end
  end
end
