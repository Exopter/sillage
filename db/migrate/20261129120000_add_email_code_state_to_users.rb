class AddEmailCodeStateToUsers < ActiveRecord::Migration[8.1]
  def change
    change_table :users, bulk: true do |table|
      table.datetime :email_code_issued_at
      table.integer :email_code_failures, default: 0, null: false
    end
  end
end
