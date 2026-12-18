# Test flight operations: prepared here, flown with the mobile app, followed and debriefed here.
class FlightOperationsController < ApplicationController
  before_action :set_operation, except: %i[index new create places]
  rate_limit to: 120, within: 1.minute, only: :places, by: -> { Current.user&.id || request.remote_ip }
  before_action :require_open_operation, only: %i[edit update crew team approve release prepare]

  def index
    @operations = FlightOperation.visible_to(Current.user).includes(:aircraft, :test_flights, :crew_members, :checks, :procedure_approvals, team: :avatar_attachment).ordered
    @linked_counts = Flight.where(flight_operation_id: FlightOperation.visible_to(Current.user).select(:id)).where.missing(:test_flight).group(:flight_operation_id).count
  end

  def new
    @operation = FlightOperation.new(starts_on: Date.current, ends_on: Date.current + 4, aircraft: (Aircraft.active.with_exowing.first if Aircraft.active.with_exowing.one?))
  end

  # Suggestions for the campaign location.
  def places
    render json: { places: Weather::PlaceSearch.new.call(params[:q]) }
  rescue Weather::PlaceSearch::Error => error
    Rails.logger.warn(error.message)
    render json: { places: [] }, status: :bad_gateway
  end

  def create
    @operation = FlightOperation.new(operation_params.merge(created_by: Current.user))
    @operation.team << Current.user
    if @operation.save
      redirect_to flight_operation_path(@operation), notice: "Campaign created. Assign the crew to start the checklists."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def show
    if Current.user.admin? && !@operation.closed?
      latest = ChecklistVersion.published.first
      @available_checklist = latest if latest && latest.id != @operation.checklist_version_id
    end
    @operation.request_forecast
    no_store
  end

  def prepare
    attributes = params.require(:flight).permit(:pilot_id, :flown_on, :flown_at, :description, :initial_comment)
    flight = Current.user.flights.new(attributes.merge(status: "preparation", environment: @operation.environment))
    @operation.record do
      flight.flight_operation = @operation
      flight.campaign_event_actor = Current.user
      flight.save!
      flight.capture_configuration!
    end
    redirect_to flight_operation_path(@operation, anchor: "flights"), status: :see_other, notice: "#{flight.campaign_label} prepared."
  rescue ActiveRecord::RecordInvalid => error
    message = error.record.errors.full_messages.to_sentence
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: turbo_stream.update("prepare-flight-errors", helpers.tag.div(message, class: "workspace-errors")),
          status: :unprocessable_entity
      end
      format.html { redirect_to_operation(alert: message) }
    end
  end

  def checklist
    return head :not_found if @operation.tunnel?
    @flight = @operation.flights_followed_by(Current.user).find(params[:flight_id])
    no_store
  end

  def edit; end

  def update
    @operation.record do
      @operation.update!(operation_params)
      FlightOperations::CampaignEvents.new(@operation, actor: Current.user).program_changed(@operation.saved_changes)
    end
    redirect_to flight_operation_path(@operation), notice: "Campaign updated."
  rescue ActiveRecord::RecordInvalid
    render :edit, status: :unprocessable_entity
  end

  # What open pages compare to know that someone else changed the operation.
  def state
    no_store
    @operation.request_forecast
    render json: { revision: @operation.revision, day: @operation.today.iso8601, wing: @operation.wing_revision, weather: @operation.forecast.version }
  end

  def procedures; end

  def crew
    names = params.require(:crew).permit(*FlightOperationCrewMember::ROLES.keys, flightOperator: [], pilot: []).to_h
    @operation.record do
      events = FlightOperations::CampaignEvents.new(@operation, actor: Current.user)
      previous = events.crew
      FlightOperationCrewMember::MULTIPLE.each do |role|
        next unless names.key?(role)

        requested = names.delete(role)
        if !requested.is_a?(Array) && @operation.crew_members.where(role:).many?
          @operation.errors.add(:base, "Reload the crew before changing assignments.")
          raise ActiveRecord::RecordInvalid, @operation
        end
        @operation.replace_crew_role!(role, Array(requested))
      end
      names.each do |role, name|
        name = name.squish
        # A role left empty must not be built: the operation would fail to save with it.
        next @operation.crew_members.where(role:).destroy_all if name.empty?

        member = @operation.crew_members.find_or_initialize_by(role:)
        member.update!(name:)
        if FlightOperationCrewMember::CERTIFIED.key?(role) && !member.qualified?
          member.errors.add(:base, "Reassign the #{FlightOperationCrewMember::CERTIFIED.fetch(role)} role.")
          raise ActiveRecord::RecordInvalid, member
        end
      end
      events.crew_changed(previous)
    end
    if params[:return_to_plan] == "1" && request.format.turbo_stream?
      pilots = @operation.reload.pilots
      return render turbo_stream: [
        turbo_stream.replace("crew", partial: "flight_operations/crew", locals: { operation: @operation, editable: true }),
        turbo_stream.update("pilot-choices", partial: "flight_operations/pilot_choices", locals: { pilots:, selected: params[:selected] }),
        turbo_stream.replace("prepare-submit", helpers.submit_tag("Prepare flight", id: "prepare-submit",
          disabled: pilots.empty?, class: "button-primary exds-btn exds-btn--primary")),
        turbo_stream.update("prepare-flight-errors", "")
      ]
    end
    redirect_to_operation(notice: "Crew saved.")
  rescue ActiveRecord::RecordInvalid => error
    redirect_to_operation(alert: error.record.errors.full_messages.to_sentence)
  end

  def team
    ids = Array(params[:member_ids]).map(&:to_s).reject(&:blank?).uniq
    people = team_candidates.or(User.where(id: @operation.team_ids)).where(id: ids)
    raise ActiveRecord::RecordNotFound unless people.ids.map(&:to_s).sort == ids.sort

    @operation.record do
      previous = @operation.team.to_a
      @operation.team = people
      FlightOperations::CampaignEvents.new(@operation, actor: Current.user).team_added(previous)
    end
    redirect_to_operation(notice: "Team saved.")
  end

  def team_search
    query = params[:q].to_s.squish.downcase.first(100)
    return render json: { members: [], has_more: false } if query.length < 2

    matches = team_candidates.where.not(id: Array(params[:exclude_ids]).first(1000))
      .where("LOWER(concat_ws(' ', first_name, last_name, email_address)) LIKE ?", "%#{User.sanitize_sql_like(query)}%")
      .includes(:avatar_attachment).order(:first_name, :last_name, :email_address).limit(9).to_a
    render json: { has_more: matches.length > 8,
      members: matches.first(8).map { |person| { id: person.id, email: person.email_address, name: person.full_name, avatar: helpers.person_avatar_data(person) } } }
  end

  def update_checklist
    return head :forbidden unless Current.user.admin?

    @operation.adopt_checklist!(params.require(:version_id).to_s, params.require(:revision).to_s, actor: Current.user)
    redirect_to_operation(notice: "Checklist upgraded to #{@operation.checklist.label}. Pilot approval required.")
  rescue ActiveRecord::RecordInvalid => error
    redirect_to_operation(alert: error.record.errors.full_messages.to_sentence)
  end

  def approve
    document = params.require(:document)
    @operation.record do
      return head :forbidden unless @operation.signer?("pilot", Current.user)
      return redirect_to_operation(alert: "The checklist changed. Review it again.") unless params[:version_id].to_s == @operation.checklist_version_id.to_s

      current = @operation.documents.fetch(document) { raise ActiveRecord::RecordNotFound }

      unless @operation.approval_of(document)
        @operation.procedure_approvals.create!(document:, version: current[:version], source_edited_on: current[:edited_on],
          signer_name: helpers.signature_name, approved_at: Time.current, recorded_by: Current.user)
      end
    end
    redirect_to_operation
  end

  def release
    @operation.record do
      return head :forbidden unless @operation.signer?("maintenance", Current.user)
      wing = @operation.wing
      return redirect_to_operation(alert: "The installed Exowing changed. Review it in Hangar.") unless wing && wing.id.to_s == params[:aircraft_id].to_s

      wing.with_lock do
        unless wing.releasable? && @operation.wing == wing && !@operation.closed? && !@operation.wing_in_use?
          return redirect_to_operation(alert: "This wing cannot be released right now.")
        end
        return redirect_to_operation(alert: "Review the latest wing status before signing.") unless params[:wing_revision] == @operation.wing_revision
        return redirect_to_operation if @operation.current_release
        if (blockers = wing.release_blockers).any?
          return redirect_to_operation(alert: "Not serviceable yet: #{blockers.map(&:display_name).to_sentence}.")
        end

        @operation.wing_releases.create!(reviewed_revision: params[:wing_revision], uid: SecureRandom.uuid, signer_name: helpers.signature_name, released_at: Time.current,
          seat_setting: params[:seat_setting].to_s.squish, remarks: params[:remarks].to_s.strip, recorded_by: Current.user)
      end
    end
    redirect_to_operation(notice: "Exowing released for service.")
  rescue ActiveRecord::RecordInvalid => error
    redirect_to_operation(alert: error.record.errors.full_messages.to_sentence)
  end

  def close
    @operation.record do
      if @operation.active_flight
        return redirect_to_operation(alert: "Debrief the flight in progress before closing the campaign.")
      end
      if (flight = @operation.outstanding_debrief)
        return redirect_to_operation(alert: "Submit the debrief for #{flight.code} before closing the campaign.")
      end

      @operation.closed_at = Time.current
    end
    redirect_to flight_operations_path, notice: "#{@operation.name} is closed."
  end

  def reopen
    return head :forbidden if @operation.tunnel?
    @operation.record { @operation.closed_at = nil }
    redirect_to_operation
  end

  private

  def set_operation
    @operation = FlightOperation.visible_to(Current.user).includes(:aircraft, :checks, :team, :procedure_approvals, :wing_releases, crew_members: { user: :active_certifications }, test_flights: %i[actions results]).find(params[:id])
  end

  def team_candidates
    User.available_for_sharing
  end

  def require_open_operation
    redirect_to_operation(alert: "This campaign is closed.") if @operation.closed?
  end

  def redirect_to_operation(**flash)
    redirect_to flight_operation_path(@operation), status: :see_other, **flash
  end

  def operation_params
    params.require(:flight_operation).permit(:name, :starts_on, :ends_on, :location, :place_name, :latitude, :longitude, :time_zone, :aircraft_id, :mothership)
  end
end
