module FlightOperations
  # The operation as the mobile app keeps it: one document, readable and writable offline.
  # Reading builds it from the records; writing puts the differences back into them.
  class Log
    class Invalid < StandardError; end
    class Conflict < StandardError; end

    FORMAT = 1
    LISTS = { "phase0" => "phase_0", "equipment" => "equipment" }.freeze
    MAX_ENTRIES = 5_000

    def initialize(operation, viewer:)
      @operation = operation
      @viewer = viewer
    end

    def as_json(*)
      {
        "format" => FORMAT,
        "crew" => log_crew,
        "pilotSeatSetting" => @operation.pilot_seat_setting,
        "approvals" => @operation.procedure_approvals.select { |approval| @operation.documents.key?(approval.document) }.sort_by(&:id).map do |approval|
          { "document" => approval.document, "version" => approval.version, "editedAt" => approval.source_edited_on,
            "by" => approval.signer_name, "at" => stamp(approval.approved_at) }
        end,
        "phase00" => checks_payload(checks_in_force.select { |check| check.list == "phase_00" }),
        "phase0" => days_payload("phase_0"),
        "equipment" => days_payload("equipment"),
        "releases" => @operation.wing_releases.sort_by(&:released_at).map do |release|
          { "id" => release.uid, "by" => release.signer_name, "at" => stamp(release.released_at),
            "seatSetting" => release.seat_setting, "remarks" => release.remarks }
        end,
        "plannedItems" => @operation.planned_items,
        "flights" => @operation.test_flights.sort_by(&:started_at).map { |flight| flight_payload(flight) }
      }
    end

    # Writes a document built on `base_revision`. Nothing is written when someone else changed
    # the operation since, or when any part of the document is not valid.
    def write!(document, base_revision:)
      @operation.with_lock do
        raise Conflict unless @operation.revision == base_revision

        before = as_json
        apply(document, @viewer)
        @operation.reload
        @operation.update!(revision: @operation.revision + 1) unless as_json == before
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, ActiveRecord::NotNullViolation, KeyError, TypeError, NoMethodError, ArgumentError, RangeError => error
      raise Invalid, error.message
    end

    private

    def apply(document, user)
      raise Invalid, "Unsupported log format." unless document.is_a?(Hash) && document["format"] == FORMAT

      events = CampaignEvents.new(@operation, actor: user)
      previous = events.crew
      apply_crew(document.fetch("crew"))
      events.crew_changed(previous)
      @operation.crew_members.reload
      @operation.update!(pilot_seat_setting: text(document, "pilotSeatSetting"), planned_items: integers(document.fetch("plannedItems")))
      apply_approvals(list(document, "approvals"), user)
      apply_checks("phase_00", { nil => document.fetch("phase00") }, user)
      LISTS.each { |key, name| apply_checks(name, document.fetch(key).transform_keys { |day| Date.iso8601(day) }, user) }
      apply_releases(list(document, "releases"), user)
      list(document, "flights").each { |flight| apply_flight(flight, user) unless flight["isRehearsal"] }
    end

    # Format 1 has one slot per role. Show assigned operators their own name on older phones.
    def log_crew
      @operation.crew_by_role.slice(*FlightOperationCrewMember::LOG_ROLES.keys).transform_values do |members|
        (members.find { |member| member.user_id == @viewer.id } || members.first).name
      end
    end

    def apply_crew(crew)
      names = crew.slice(*FlightOperationCrewMember::LOG_ROLES.keys).transform_values { |name| name.to_s.squish }.compact_blank
      roles = FlightOperationCrewMember::LOG_ROLES.keys
      FlightOperationCrewMember::MULTIPLE.each do |role|
        next unless @operation.crew_members.where(role:).many?
        raise Conflict unless names.delete(role) == log_crew[role]

        roles -= [ role ]
      end
      @operation.crew_members.where(role: roles - names.keys).destroy_all
      names.each { |role, name| @operation.crew_members.find_or_initialize_by(role:).update!(name:) }
    end

    # Offline signatures belong to the named assignee. The uploader is recorded separately.
    def verify_signature!(role, item)
      name = item.fetch("by").to_s.squish
      unless @operation.crew_members.any? { |member| member.role == role && member.qualified? && member.user.full_name&.casecmp?(name) }
        raise Invalid, "Signature does not match the certified crew assignment."
      end
    end

    # Approvals and releases are signatures: they are added, never changed or removed.
    def apply_approvals(approvals, user)
      approvals.each do |item|
        next if item["document"] == "Emergency procedures" # Older offline logs.

        # Other phones also send previously synced approvals. Only the pilot can add one.
        identity = { document: item.fetch("document"), version: item.fetch("version"), source_edited_on: item.fetch("editedAt") }
        next if @operation.procedure_approvals.exists?(**identity, signer_name: item.fetch("by"))

        current = @operation.documents.fetch(identity[:document])
        unless current[:version] == identity[:version] && current[:edited_on] == identity[:source_edited_on]
          raise Invalid, "Approval does not match the campaign checklist."
        end
        @operation.procedure_approvals.create!(**identity, signer_name: item["by"], approved_at: time(item["at"]), recorded_by: user)
      end
    end

    def apply_releases(releases, user)
      releases.each do |item|
        @operation.wing_releases.find_or_create_by!(uid: item["id"]) do |release|
          verify_signature!("maintenance", item)
          release.assign_attributes(signer_name: item["by"], released_at: time(item["at"]), seat_setting: text(item, "seatSetting"),
            remarks: text(item, "remarks"), recorded_by: user)
        end
      end
    end

    def apply_checks(name, days, user)
      signed = @operation.checks.in_force.where(list: name).to_a
      wanted = days.flat_map { |day, checks| checks.map { |key, check| [ [ day, key ], check ] } }.to_h
      kept = signed.select { |check| (item = wanted[[ check.day, check.item_key ]]) && same_check?(check, item) }
      @operation.checks.where(id: (signed - kept).map(&:id)).update_all(removed_at: Time.current, updated_at: Time.current)
      wanted.except(*kept.map { |check| [ check.day, check.item_key ] }).each do |(day, key), item|
        phase = name == "equipment" ? "phase_0" : name
        entry = @operation.checklist.phase(phase)["items"].find { |row| row["id"] == key }
        raise Invalid, "Unknown checklist item." unless entry

        verify_signature!(FlightOperationCrewMember.owner(entry["owner"]), item)
        @operation.checks.create!(list: name, day:, item_key: key, signer_name: item["by"], signed_at: time(item["at"]),
          note: item["note"], skipped_reason: item["skippedReason"], recorded_by: user)
      end
    end

    def same_check?(check, item)
      check.signer_name == item["by"] && stamp(check.signed_at) == item["at"] && check.note == item["note"] && check.skipped_reason == item["skippedReason"]
    end

    def apply_flight(document, user)
      flight = @operation.test_flights.find_or_initialize_by(uid: document.fetch("id"))
      if flight.new_record?
        number = Integer(document.fetch("number"))
        # Two phones can start the same number offline; the second one to arrive moves on.
        number = @operation.test_flights.maximum(:number).to_i + 1 if @operation.test_flights.exists?(number:)
        flight.emergency_version = document["emergencyVersion"] if document.key?("emergencyVersion")
        flight.assign_attributes(number:, started_at: time(document["startedAt"]), checklist_version: document["checklistVersion"],
          seat_setting: text(document, "seatSetting"),
          crew: document.fetch("crew").slice(*FlightOperationCrewMember::LOG_ROLES.keys).transform_values(&:to_s), recorded_by: user)
      end
      flight.update!(items: integers(document.fetch("testItems")))
      apply_actions(flight, list(document, "actions"), user)
      apply_debrief(flight, document["debrief"]) if document["debrief"]
      flight.reload.sync_flight!(user)
    end

    def apply_actions(flight, actions, user)
      known = flight.actions.index_by(&:uid)
      actions.each do |item|
        if (action = known[item["id"]])
          action.update!(undone_at: time(item["undoneAt"])) if item["undoneAt"] && action.undone_at.nil?
        else
          kind = item.fetch("kind")
          case kind["type"]
          when "checked"
            verify_signature!("maintenance", item)
          when "validated", "skipped"
            role = kind["block"].in?(%w[1.initial-conditions 1.exowing-seat]) ? "pilot" : "flightOperator"
            verify_signature!(role, item)
          end
          flight.actions.create!(uid: item["id"], kind: kind["type"], block: kind["block"], phase: kind["phase"], emergency_code: kind["code"],
            reason: kind["reason"], signer_name: item["by"], occurred_at: time(item["at"]), undone_at: item["undoneAt"] && time(item["undoneAt"]), recorded_by: user)
        end
      end
    end

    def apply_debrief(flight, debrief)
      # A saved debrief is final: a late draft from another device cannot reopen it.
      return if flight.debriefed? && debrief["savedAt"].nil?

      flight.update!(drop_altitude: text(debrief, "dropAltitude"), exit_quality: text(debrief, "exitQuality"), feeling: text(debrief, "feeling"),
        findings: text(debrief, "findings"), debriefed_by: text(debrief, "by"), debriefed_at: debrief["savedAt"] && time(debrief["savedAt"]))
      wanted = debrief.fetch("results").transform_keys { |item| Integer(item, 10) }
      flight.results.where.not(item: wanted.keys).destroy_all
      wanted.each { |item, result| flight.results.find_or_initialize_by(item:).update!(result:) }
    end

    def checks_in_force
      @operation.checks.select { |check| check.removed_at.nil? }
    end

    def days_payload(name)
      checks_in_force.select { |check| check.list == name }.group_by { |check| check.day.iso8601 }.transform_values { |checks| checks_payload(checks) }
    end

    def checks_payload(checks)
      checks.sort_by(&:item_key).to_h do |check|
        [ check.item_key, { "by" => check.signer_name, "at" => stamp(check.signed_at), "note" => check.note, "skippedReason" => check.skipped_reason }.compact ]
      end
    end

    def flight_payload(flight)
      {
        "id" => flight.uid, "number" => flight.number, "isRehearsal" => false, "startedAt" => stamp(flight.started_at), "crew" => flight.crew,
        "checklistVersion" => flight.checklist_version, "emergencyVersion" => flight.emergency_version, "testItems" => flight.items,
        "seatSetting" => flight.seat_setting, "actions" => flight.actions.map { |action| action_payload(action) }, "debrief" => debrief_payload(flight)
      }.compact
    end

    def action_payload(action)
      kind = { "type" => action.kind, "block" => action.block, "phase" => action.phase, "code" => action.emergency_code, "reason" => action.reason }.compact
      { "id" => action.uid, "at" => stamp(action.occurred_at), "by" => action.signer_name, "kind" => kind,
        "undoneAt" => action.undone_at && stamp(action.undone_at) }.compact
    end

    def debrief_payload(flight)
      # Nothing typed yet.
      return if flight.feeling.nil?

      { "dropAltitude" => flight.drop_altitude.to_s, "exitQuality" => flight.exit_quality.to_s, "feeling" => flight.feeling, "findings" => flight.findings.to_s,
        "results" => flight.results.sort_by(&:item).to_h { |entry| [ entry.item.to_s, entry.result ] }, "by" => flight.debriefed_by.to_s,
        "savedAt" => flight.debriefed_at && stamp(flight.debriefed_at) }.compact
    end

    def stamp(time)
      (time.to_r * 1000).round
    end

    def time(milliseconds)
      raise Invalid, "A time is missing." unless milliseconds.is_a?(Numeric)

      Time.zone.at(milliseconds.round / 1000r)
    end

    def text(document, key)
      value = document[key]
      raise Invalid, "#{key} must be text." unless value.is_a?(String)

      value
    end

    def integers(values)
      values.map { |value| Integer(value) }
    end

    def list(document, key)
      values = document.fetch(key)
      raise Invalid, "#{key} must be a list." unless values.is_a?(Array) && values.size <= MAX_ENTRIES && values.all?(Hash)

      values
    end
  end
end
