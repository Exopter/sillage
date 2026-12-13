class AddDisplayPasses < ActiveRecord::Migration[8.1]
  def up
    change_table :embedded_controllers, bulk: true do |t|
      t.bigint :display_pass_generation, null: false, default: 1
      t.jsonb :display_pass_holders, null: false, default: []
    end

    # Optional roles now follow the account with the same name, as the certified ones do.
    execute <<~SQL.squish
      UPDATE flight_operation_crew_members AS member SET user_id = matches.id
      FROM (
        SELECT lower(concat_ws(' ', first_name, last_name)) AS name, min(id) AS id FROM users
        WHERE disabled_at IS NULL AND (invitation_accepted_at IS NOT NULL OR invitation_sent_at IS NOT NULL)
        GROUP BY 1 HAVING count(*) = 1
      ) AS matches
      WHERE member.user_id IS NULL AND member.role IN ('heliPilot', 'groundOperator') AND lower(member.name) = matches.name
    SQL
  end

  def down
    change_table :embedded_controllers, bulk: true do |t|
      t.remove :display_pass_generation, :display_pass_holders
    end
  end
end
