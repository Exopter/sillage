module FlightOperations
  # Operational data for the assigned crew, read-only for the team that follows the campaign. No access to private flight files or comments.
  class FieldCampaign
    class Conflict < StandardError; end
    class Forbidden < StandardError; end

    PHASES = %w[phase_00 phase_0 flight_1 flight_2 flight_3 flight_7].freeze
    DELEGATED = %w[flight_1 flight_2 flight_3 flight_7].freeze

    def initialize(operation, user)
      @operation, @user = operation, user
    end

    def roles
      @roles ||= @operation.crew_members.select { |member| member.user_id == @user.id && member.active_holder? }.map(&:role)
        .sort_by { |role| FlightOperationCrewMember::ROLES.keys.index(role) }
    end

    def readable?
      roles.any? || @operation.followed_by?(@user)
    end

    def summary
      { id: @operation.id, name: @operation.name, location: @operation.location,
        starts: @operation.starts_on, ends: @operation.ends_on }
    end

    def snapshot
      raise Forbidden unless readable?

      version = @operation.checklist
      wing = @operation.wing
      release = @operation.current_release
      blockers = wing && !release ? wing.release_blockers.map(&:display_name) : []
      debrief_links = pilot_log_flight_ids
      pilots = @operation.pilots
      summary.merge(
        roles:, actor: @user.full_name, crew: @operation.crew_names, operators: @operation.crew_by_role.fetch("flightOperator", []).map(&:name),
        team: team_names, people: people_payload, pilotId: pilots.one? ? pilots.first.id : nil,
        pilots: pilots.map { |user| { id: user.id, name: user.full_name } },
        pilotOptions: pilot_options, actorId: @user.id, pilotRequiredForAccess: pilot_required_for_access?,
        revision: @operation.revision, version: version.label, day: @operation.today, zone: @operation.time_zone,
        aircraft: @operation.aircraft&.registration, mothership: @operation.mothership, gates: @operation.gates,
        displayPass: DisplayAccess.new(@operation, @user).id,
        approval: @operation.approval_of("Check-list")&.signer_name,
        wing: wing && { name: wing.display_name, revision: @operation.wing_revision, release: release&.signer_name,
          expires: release&.expires_at, blockers:,
          available: !release && blockers.empty? && wing.releasable? && !@operation.wing_in_use? },
        phases: version.phases.select { |phase| PHASES.include?(phase["key"]) }.map { |phase| phase_payload(phase) },
        marks: marks_for(nil),
        flights: flights.includes(:pilot, :saved_debrief, :draft_debrief, :test_flight, :checklist_version).logbook_order.map do |flight|
          progress = flight.operational_status
          { id: flight.id, pilotId: flight.pilot_id, pilot: flight.display_pilot,
            pilotSigner: signer({ "owner" => "pilot" }, "flight_1", flight), code: flight.code, campaignNumber: flight.campaign_number, date: flight.flown_on, time: flight.flown_at&.strftime("%H:%M"),
            status: progress.humanize, debriefRequired: flight.debrief_required?, debriefStatus: flight.debrief_status(progress), version: @operation.checklist_for(flight).label,
            debriefSaved: !!flight.debrief_saved?, debriefAvailable: debrief_links.include?(flight.id),
            marks: marks_for(flight) }
        end
      )
    end

    # Fetched apart from the campaign: the phone keeps this one in its secure storage.
    def display_pass
      raise Forbidden unless readable?

      DisplayAccess.new(@operation, @user).pass
    end

    # The photo of someone this campaign cites, and of no one else.
    def avatar(id)
      raise Forbidden unless readable?

      cited.accounts.values.filter_map(&:avatar_attachment).find { |attachment| attachment.id.to_s == id.to_s } || raise(ActiveRecord::RecordNotFound)
    end

    # An offline submission is bound to the exact flight, pilot and checklist. Unrelated
    # changes to the campaign revision must not invalidate an already recorded debrief.
    def submit_debrief!(params)
      uuid = params.require(:submissionId).to_s
      raise Conflict unless uuid.match?(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)

      @operation.with_lock do
        raise Forbidden unless roles.include?("pilot") && params.require(:pilotId).to_s == @user.id.to_s
        flight = locked_flight(params)
        raise Forbidden unless flight.pilot == @user
        prior = flight.flight_debriefs.find_by(uuid:, user: @user)
        if prior
          raise Conflict unless prior.flight_comment_id && prior.status != "recording"
        else
          raise Conflict if @operation.closed? ||
            params.require(:version) != @operation.checklist_for(flight).label ||
            params.require(:version) != @operation.checklist.label

          debrief!(params, uuid:, flight:)
          @operation.update!(revision: @operation.revision + 1)
        end
      end
      { receipt: uuid, flightId: params[:flightId].to_i }
    end

    def apply!(params)
      @operation.record do
        @roles = nil
        raise Forbidden if roles.empty?
        raise Conflict if @operation.closed? || params.require(:version) != @operation.checklist.label ||
          params[:pilotId].to_s != @operation.pilot&.id.to_s

        if params[:kind] == "checks"
          changes = params.require(:changes)
          raise Conflict unless changes.is_a?(Array) && changes.size.between?(1, 200)
          changes.each { |change| sign!(change) }
        else
          raise Conflict unless params.require(:revision).to_s == @operation.revision.to_s
          case params.require(:kind)
          when "approve" then approve!
          when "release" then release!(params)
          when "prepare" then prepare!(params)
          when "pilots" then assign_pilots!(params)
          when "debrief" then debrief!(params)
          else raise Forbidden
          end
        end
      end
    end

    private

    def cited
      @cited ||= People.new(@operation)
    end

    # How to draw whoever the campaign names. Names without an account are left out: the app shows their initials.
    def people_payload
      release = @operation.current_release
      records = [ *@operation.checks, @operation.approval_of("Check-list"), release ].compact
      names = records.to_h { |record| [ People.signer(record.signer_name), record.recorded_by_id ] }
      accounts = [ *@operation.crew_members.map(&:name), *team_names, @user.full_name ].compact_blank.index_with(nil).merge(names)
        .filter_map { |name, id| (account = cited.find(name, id:)) && [ name, account ] }.to_h
      accounts.transform_values { |account| { initials: account.initials, tone: account.avatar_tone, photo: account.avatar_attachment&.id } }
    end

    def team_names
      @operation.team.map { |person| person.full_name || person.email_address }.sort_by(&:downcase)
    end

    def pilot_log_flight_ids
      visible = flights.visible_to(@user)
      published = FlightDebrief.available.where(flight_id: visible.select(:id))
      recoverable = FlightDebrief.where(user: @user, status: "failed", flight_id: visible.where(pilot_id: @user.id).select(:id))
        .where.not(flight_comment_id: nil)
      published.or(recoverable).distinct.pluck(:flight_id).to_set
    end

    def flights
      @operation.flights.where.missing(:test_flight)
    end

    def phase_payload(phase)
      groups = ChecklistLayout.new(phase).groups
      items = groups.flat_map.with_index do |(group, rows), index|
        rows.map do |item|
          item.slice("owner", "id", "title", "detail", "mode", "notePrompt").merge(group:, block: index,
            suggestion: @operation.suggested_value(item), signer: signer(item, phase["key"]))
        end
      end
      # Indexed by the items' block. The app forwards the triggers to the onboard Display.
      phase.slice("number", "name", "key").merge(items:, sections: groups.map { |title, _, trigger| { title:, trigger: } })
    end

    def signer(item, key, flight = nil)
      if DELEGATED.include?(key) && item["owner"] == "pilot"
        pilot = flight ? flight.pilot : @operation.pilot
        return unless pilot && @operation.signer?("pilot", pilot)
        return @user.full_name if pilot == @user
        return "#{@user.full_name} pour #{pilot.full_name}" if roles.include?("flightOperator")

        return
      end
      @user.full_name if @operation.owns_item?(item, @user, flight:)
    end

    def marks_for(flight)
      @operation.checks.filter_map do |check|
        next if check.removed_at || check.flight_id != flight&.id || !PHASES.include?(check.list)
        next if check.list == "phase_0" && check.day != @operation.today

        [ check.item_key, { by: check.signer_name, time: check.signed_at.utc.iso8601(3), reason: check.skipped_reason,
          note: check.note, id: check.id, mine: check.recorded_by_id == @user.id } ]
      end.to_h
    end

    def locked_flight(params)
      id = params.require(:flightId)
      raise Conflict unless id.to_s.match?(/\A[1-9]\d*\z/)

      flights.lock("FOR UPDATE OF flights").find(id)
    end

    def sign!(change)
      raise Conflict unless change.is_a?(ActionController::Parameters)
      key = change.require(:phase)
      raise Forbidden unless PHASES.include?(key)
      if DELEGATED.include?(key)
        flight = locked_flight(change)
        raise Conflict if flight.cancelled? || flight.checklist_version_id != @operation.checklist_version_id
      elsif change[:flightId].present?
        raise Conflict
      end
      day = flight ? flight.flown_on || @operation.starts_on : @operation.day_for(key)
      raise Conflict if key == "phase_0" && change[:day] != day.iso8601

      item = @operation.checklist.phase(key)["items"].find { |entry| entry["id"] == change[:item] }
      raise Conflict unless item
      name = signer(item, key, flight)
      raise Forbidden unless name
      raise Conflict unless name == change[:by]

      reason = change[:reason].to_s.strip.presence
      raise Forbidden if reason && !flight
      note = change[:note].to_s.strip.presence
      if item["mode"] == "supervised" && !reason && change[:remove] != true
        raise Conflict unless note && note == @operation.suggested_value(item)
      end
      time = Time.iso8601(change.require(:time).to_s)
      raise Conflict if time > 5.minutes.from_now || time < @operation.created_at - 5.minutes

      identity = { list: key, item_key: item["id"], flight: }
      identity[:day] = day unless flight
      existing = @operation.checks.in_force.find_by(identity)
      return unsign!(existing, identity, change) if change[:remove] == true
      # A resent batch replays signatures that were replaced or removed since.
      return if withdrawn?(identity, time.utc.iso8601(3))

      if existing
        return if existing.recorded_by == @user && existing.signed_at.utc.iso8601(3) == time.utc.iso8601(3) &&
          existing.skipped_reason == reason && existing.note == note
        raise Conflict unless !reason && existing.skipped_reason && change[:previousTime] == existing.signed_at.utc.iso8601(3)
        existing.update!(removed_at: Time.current)
      elsif change[:previousTime].present?
        raise Conflict
      end
      @operation.checks.create!(**identity.merge(day:), recorded_by: @user, signer_name: name,
        signed_at: time, note:, skipped_reason: reason)
    end

    # Only the signer withdraws a signature. The record stays, marked as removed.
    def unsign!(existing, identity, change)
      signed_at = change.require(:previousTime)
      unless existing && existing.signed_at.utc.iso8601(3) == signed_at
        raise Conflict unless withdrawn?(identity, signed_at)
        return
      end
      raise Forbidden unless existing.recorded_by_id == @user.id

      existing.update!(removed_at: Time.current)
    end

    def withdrawn?(identity, signed_at)
      @operation.checks.where(identity).where.not(removed_at: nil).where(recorded_by: @user)
        .any? { |check| check.signed_at.utc.iso8601(3) == signed_at }
    end

    def approve!
      raise Forbidden unless roles.include?("pilot")
      return if @operation.approval_of("Check-list")

      document = @operation.documents.fetch("Check-list")
      @operation.procedure_approvals.create!(document: "Check-list", version: document[:version],
        source_edited_on: document[:edited_on], signer_name: @user.full_name, approved_at: Time.current, recorded_by: @user)
    end

    def release!(params)
      raise Forbidden unless roles.include?("maintenance")
      wing = @operation.wing
      raise Conflict unless wing
      wing.with_lock do
        raise Conflict unless @operation.wing_revision == params.require(:wingRevision) && wing.releasable? &&
          !@operation.wing_in_use? && !@operation.current_release && wing.release_blockers.empty?
        @operation.wing_releases.create!(reviewed_revision: params[:wingRevision], uid: SecureRandom.uuid, signer_name: @user.full_name,
          released_at: Time.current, recorded_by: @user, seat_setting: params[:seat].to_s.squish, remarks: params[:remarks].to_s.strip)
      end
    end

    def pilot_options
      return unless @user.operations_access? && roles.intersect?(%w[pilot flightOperator])

      FlightOperationCrewMember.eligible_pilot_options
    end

    def pilot_required_for_access?
      roles == [ "pilot" ] && !@operation.followed_by?(@user)
    end

    def assign_pilots!(params)
      options = pilot_options
      raise Forbidden unless options

      ids = params[:pilotIds]
      raise Conflict unless ids.is_a?(Array) && ids.uniq == ids && (ids - options.pluck(:id)).empty?
      raise Conflict unless params[:previousIds] == @operation.pilots.map(&:id)
      raise Conflict if pilot_required_for_access? && !ids.include?(@user.id)

      events = CampaignEvents.new(@operation, actor: @user)
      previous = events.crew
      @operation.replace_crew_role!("pilot", options.filter_map { |option| option[:name] if ids.include?(option[:id]) })
      events.crew_changed(previous)
    end

    def prepare!(params)
      raise Forbidden unless roles.intersect?(%w[pilot flightOperator]) && @operation.qualified_member("pilot")
      pilot = @operation.pilots.find { |person| person.id.to_s == params[:flightPilotId].to_s }
      pilot ||= @operation.pilot unless params.key?(:flightPilotId)
      raise Conflict unless pilot

      flight = @user.flights.new(flight_operation: @operation, status: "preparation", environment: @operation.environment,
        pilot:, initial_comment: params[:comment].to_s.strip,
        flown_on: params[:date].presence, flown_at: params[:time].presence, description: params[:description].to_s.strip)
      flight.campaign_event_actor = @user
      flight.save!
      flight.capture_configuration!
    end

    def valid_debrief_audio?(audio)
      type = Marcel::MimeType.for(audio.tempfile)
      return true if type.in?(%w[audio/webm audio/mp4 audio/ogg video/webm video/mp4])
      return false unless type.in?(%w[audio/x-wav audio/wav])

      # The mobile stream writes a 44-byte PCM header and updates it after each buffer.
      audio.rewind
      riff, size, wave, fmt, length, codec, channels, rate, bytes, align, bits, data, payload =
        audio.read(44).unpack("a4Va4a4VvvVVvva4V")
      [ riff, wave, fmt, data ] == [ "RIFF", "WAVE", "fmt ", "data" ] && size == audio.size - 8 &&
        length == 16 && codec == 1 && channels == 1 && rate.in?([ 16_000, 24_000, 44_100, 48_000 ]) &&
        bytes == rate * 2 && align == 2 && bits == 16 && payload == audio.size - 44 && payload.positive? && payload.even?
    end

    def debrief!(params, uuid: SecureRandom.uuid, flight: nil)
      raise Forbidden unless roles.include?("pilot")
      flight ||= locked_flight(params)
      raise Conflict unless flight.operational_status == "completed" && flight.pilot == @user
      raise Conflict if flight.live? || flight.debrief_saved?
      raise Conflict if flight.flight_debriefs.exists?(status: "recording")

      audio = params[:audio]
      if audio
        raise Conflict unless audio.is_a?(ActionDispatch::Http::UploadedFile) && audio.size.between?(1, 100.megabytes) &&
          valid_debrief_audio?(audio)
        audio.tempfile.rewind
      end
      summary = params[:summary].to_s.strip.presence
      raise Conflict unless audio || summary
      debrief = flight.flight_debriefs.create!(user: @user, uuid:, status: audio ? "uploaded" : "published", summary:)
      debrief.audio.attach(audio) if audio
      debrief.publish_entry!(@user)
      FlightDebriefJob.perform_later(debrief.id) if audio
    end
  end
end
