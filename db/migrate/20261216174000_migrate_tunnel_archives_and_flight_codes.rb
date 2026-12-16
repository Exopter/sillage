class MigrateTunnelArchivesAndFlightCodes < ActiveRecord::Migration[8.1]
  class Folder < ActiveRecord::Base
    self.table_name = "flight_folders"
  end

  class Entry < ActiveRecord::Base
    self.table_name = "flights"
  end

  class Campaign < ActiveRecord::Base
    self.table_name = "flight_operations"
  end

  LEGACY_CODE = /FLT-\d{4}-\d+/

  def up
    execute "LOCK TABLE flights, flight_folders, flight_operations, flight_imports, flight_notifications, wing_returns IN SHARE ROW EXCLUSIVE MODE"
    migrate_november if Folder.exists?(name: "Tunnel testing Nov.2026")
    Folder.where(visibility: "club").update_all(visibility: "shared")
    remove_check_constraint :flight_folders, name: "flight_folder_visibility"
    add_check_constraint :flight_folders, "visibility IN ('private', 'shared', 'public')", name: "flight_folder_visibility"

    @references = {}
    migrate_references
    rewrite_dependencies
    execute "DELETE FROM identifier_sequences WHERE name LIKE 'flight_code/%'"
  end

  private

  def migrate_november
    wing = select_value("SELECT id FROM aircraft WHERE registration = 'EXOWING - SN_001' AND aircraft_type = 'Exowing' AND wing_number = 1")
    raise "Expected SN_001" unless wing

    engineering = Folder.find_by!(name: "Tunnel testing Nov.2026", visibility: "shared")
    club = Folder.find_by!(name: "Flight Club", visibility: "club")
    migrate_folder(engineering, wing, "Engineering", 1, 57, 18)
    migrate_folder(club, wing, "Flight Club", 2, 37, 17)
    reserve("campaign/tunnel/#{wing}", 2)
  end

  def migrate_folder(folder, wing, group, number, expected, last_day)
    entries = Entry.where(folder_id: folder.id)
    eligible = entries.where(environment: "tunnel", location: "Inclined Slovenia", aircraft_id: wing, flight_operation_id: nil)
    instant = "COALESCE(flown_on + flown_at, started_at AT TIME ZONE 'UTC' AT TIME ZONE 'Europe/Ljubljana')"
    rows = eligible.order(Arel.sql(instant), :id).pluck(:id, Arel.sql(instant), :user_id, :pilot_id)
    dates = rows.map { |row| row[1]&.to_date }
    unless entries.count == expected && rows.size == expected && dates.none?(&:nil?) &&
        dates.minmax == [ Date.new(2026, 11, 16), Date.new(2026, 11, last_day) ]
      raise "Review the #{group} source before migrating"
    end

    members = select_values("SELECT user_id FROM flight_folder_memberships WHERE flight_folder_id = #{folder.id}")
    members << folder.user_id
    members.concat(rows.flat_map { |row| row.last(2) }) if folder.visibility == "club"
    campaign = Campaign.create!(name: "Tunnel | Testing Nov.2026 - #{group}", environment: "tunnel",
      reference: format("E001-T%02d", number), aircraft_id: wing, location: "Inclined Slovenia",
      starts_on: dates.min, ends_on: dates.max, time_zone: "Europe/Ljubljana", closed_at: Time.current)
    members.uniq.each do |id|
      execute <<~SQL
        INSERT INTO flight_operation_followers (flight_operation_id, user_id, created_at, updated_at)
        VALUES (#{campaign.id}, #{id}, now(), now())
      SQL
    end
    # Temporarily detach inside this transaction to satisfy the composite folder key.
    entries.update_all(folder_id: nil)
    execute "DELETE FROM flight_folder_memberships WHERE flight_folder_id = #{folder.id}"
    folder.update!(flight_operation_id: campaign.id, name: campaign.name, user_id: nil, visibility: "private")
    rows.each_with_index do |(id, *_), index|
      Entry.find(id).update!(folder_id: folder.id, flight_operation_id: campaign.id, campaign_number: index + 1)
    end
    reserve("campaign_flight/#{campaign.id}", expected)
  end

  def reserve(name, value)
    execute <<~SQL
      INSERT INTO identifier_sequences (name, last_value, created_at, updated_at)
      VALUES (#{connection.quote(name)}, #{value}, now(), now())
      ON CONFLICT (name) DO UPDATE SET last_value = greatest(identifier_sequences.last_value, excluded.last_value)
    SQL
  end

  def migrate_references
    prefixes = Campaign.pluck(:id, :reference).to_h
    archives = select_values(<<~SQL).to_set
      SELECT id FROM flight_imports WHERE activity_summary ->> 'reason' = 'retained_tunnel_source_archive'
        AND activity_classification = 'technical' AND included_in_flights_at IS NULL AND target_flight_id IS NULL
    SQL
    counters = Hash.new(0)
    Entry.where("code LIKE 'FLT-%'").order(Arel.sql("COALESCE(flown_on + flown_at, started_at, flown_on::timestamp, created_at)"), :id).each do |flight|
      reference = if flight.flight_operation_id
        prefix = prefixes.fetch(flight.flight_operation_id)
        raise "Missing campaign reference" unless prefix
        format("%s-F%02d", prefix, flight.campaign_number)
      elsif archives.include?(flight.flight_import_id)
        "R-#{flight.flight_import_id}"
      else
        number = counters[[ flight.pilot_id, flight.environment ]] += 1
        format("P%d-%s%02d", flight.pilot_id, flight.environment == "tunnel" ? "T" : "S", number)
      end
      @references[flight.code] = reference
      flight.update!(code: reference)
    end
    counters.each { |(pilot, environment), count| reserve("personal_flight/#{pilot}/#{environment}", count) }
  end

  def rewrite_dependencies
    # Merged source records have been deleted. Keep their original numeric identity.
    select_rows(<<~SQL).each do |code, id|
      SELECT details -> 'signal_reconciliation' ->> 'source_flight_code',
             details -> 'signal_reconciliation' ->> 'source_flight_id'
      FROM flight_imports WHERE details -> 'signal_reconciliation' IS NOT NULL
    SQL
      @references[code] ||= "F-#{Integer(id)}" if code&.match?(LEGACY_CODE)
    end
    %w[title body].each { |column| rewrite("flight_notifications", column) }
    rewrite("flights", "notes")
    rewrite("wing_returns", "flight_code")
    rewrite("flight_imports", "source_filename")
    rewrite("flight_imports", "details", json: true)
    rewrite("active_storage_blobs", "filename")
  end

  def rewrite(table, column, json: false)
    select_rows("SELECT id, #{column}::text FROM #{table} WHERE #{column}::text ~ 'FLT-[0-9]{4}-[0-9]+'").each do |id, value|
      replacement = value.gsub(LEGACY_CODE) { |code| @references.fetch(code) }
      execute "UPDATE #{table} SET #{column} = #{connection.quote(replacement)}#{'::json' if json} WHERE id = #{id}"
    end
  end
end
