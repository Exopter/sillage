# Test flight operations: prepared here, flown with the mobile app, followed and debriefed here.
class FlightOperationsController < ApplicationController
  before_action :set_operation, except: %i[index new create]
  before_action :require_open_operation, only: %i[edit update crew approve release plan]

  def index
    @operations = FlightOperation.includes(:aircraft, :test_flights).ordered
    @linked_counts = Flight.visible_to(Current.user).where.not(flight_operation_id: nil).where.missing(:test_flight).group(:flight_operation_id).count
  end

  def new
    @operation = FlightOperation.new(starts_on: Date.current, ends_on: Date.current + 4, aircraft: (Aircraft.active.with_exowing.first if Aircraft.active.with_exowing.one?))
  end

  def create
    @operation = FlightOperation.new(operation_params.merge(created_by: Current.user))
    if @operation.save
      redirect_to flight_operation_path(@operation), notice: "Operation created. Assign the crew to start the checklists."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def show
    no_store
  end

  def checklist
    @flight = @operation.flights.visible_to(Current.user).find(params[:flight_id])
    no_store
  end

  def edit; end

  def update
    if @operation.update(operation_params)
      redirect_to flight_operation_path(@operation), notice: "Operation updated."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  # What open pages compare to know that someone else changed the operation.
  def state
    no_store
    render json: { revision: @operation.revision, day: @operation.today.iso8601 }
  end

  def procedures; end

  def crew
    names = params.require(:crew).permit(*FlightOperationCrewMember::ROLES.keys).to_h.transform_values(&:squish)
    @operation.record do
      names.each do |role, name|
        # A role left empty must not be built: the operation would fail to save with it.
        next @operation.crew_members.where(role:).destroy_all if name.empty?

        @operation.crew_members.find_or_initialize_by(role:).update!(name:)
      end
      @operation.pilot_seat_setting = params[:pilot_seat_setting].to_s if params.key?(:pilot_seat_setting)
    end
    redirect_to_operation
  end

  def approve
    document = params.require(:document)
    current = @operation.documents.fetch(document) { raise ActiveRecord::RecordNotFound }
    unless @operation.chief_pilot?(Current.user)
      return redirect_to_operation(alert: "Only the chief pilot of this operation approves the procedures.")
    end

    unless @operation.approval_of(document)
      @operation.record do
        @operation.procedure_approvals.create!(document:, version: current[:version], source_edited_on: current[:edited_on],
          signer_name: helpers.signature_name, approved_at: Time.current, recorded_by: Current.user)
      end
    end
    redirect_to_operation
  end

  def release
    if @operation.active_flight
      return redirect_to_operation(alert: "The wing is released again after the flight in progress.")
    end

    @operation.record do
      @operation.wing_releases.create!(uid: SecureRandom.uuid, signer_name: helpers.signature_name, released_at: Time.current,
        seat_setting: params[:seat_setting].to_s.squish, remarks: params[:remarks].to_s.strip, recorded_by: Current.user)
    end
    redirect_to_operation
  end

  def plan
    @operation.record { @operation.planned_items = Array(params[:items]).map(&:to_i).uniq.sort & FlightProcedures::PROGRAM.keys }
    redirect_to_operation
  end

  def close
    if @operation.active_flight
      redirect_to_operation(alert: "Debrief the flight in progress before closing the operation.")
    else
      @operation.record { @operation.closed_at = Time.current }
      redirect_to flight_operations_path, notice: "#{@operation.name} is closed."
    end
  end

  def reopen
    @operation.record { @operation.closed_at = nil }
    redirect_to_operation
  end

  private

  def set_operation
    @operation = FlightOperation.includes(:aircraft, :checks, :procedure_approvals, :wing_releases, crew_members: :user, test_flights: %i[actions results]).find(params[:id])
  end

  def require_open_operation
    redirect_to_operation(alert: "This operation is closed.") if @operation.closed?
  end

  def redirect_to_operation(**flash)
    redirect_to flight_operation_path(@operation), status: :see_other, **flash
  end

  def operation_params
    params.require(:flight_operation).permit(:name, :starts_on, :ends_on, :location, :time_zone, :aircraft_id, :mothership)
  end
end
