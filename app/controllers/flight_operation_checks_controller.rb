class FlightOperationChecksController < ApplicationController
  before_action :set_operation

  def create
    list = params.require(:list)
    if ChecklistVersion::PREPARATION.key?(list)
      if list == "phase_0"
        day = @operation.today
        return back(alert: "The local day changed. Review today's checklist.") unless params[:day] == day.iso8601
      end
    else
      @flight = @operation.flights_followed_by(Current.user).find(params.require(:flight_id))
      day = @flight.flown_on || @operation.starts_on
    end

    @operation.record do
      @flight&.reload
      return head :forbidden if read_only_flight?
      return back(alert: "The checklist changed. Review it again.") unless params[:version_id].to_s == @operation.checklist_version_id.to_s

      phase = @operation.checklist.phase(list)
      item = phase["items"].find { |entry| entry["id"] == params.require(:item_key) }
      raise ActiveRecord::RecordNotFound unless item
      return head :forbidden if @operation.closed? || !@operation.owns_item?(item, Current.user, flight: @flight)

      note = params[:note].to_s.strip.presence
      return back(alert: "Notes must be 1,000 characters or fewer.") if note && note.length > 1_000
      if item["mode"] == "supervised"
        suggested = @operation.suggested_value(item).presence
        return back(alert: "The source is missing or changed. Review the value again.") unless suggested && note == suggested
      end
      identity = { list:, item_key: item["id"], flight: @flight }
      identity[:day] = day unless @flight
      unless @operation.checks.in_force.exists?(identity)
        @operation.checks.create!(**identity.merge(day:), note:, signer_name: helpers.signature_name, signed_at: Time.current, recorded_by: Current.user)
      end
    end
    back
  end

  def destroy
    @operation.record do
      check = @operation.checks.in_force.find(params[:id])
      @flight = @operation.flights_followed_by(Current.user).find(check.flight_id) if check.flight_id
      return head :forbidden if read_only_flight?
      return head :forbidden if @operation.closed? || check.recorded_by_id != Current.user.id

      check.update!(removed_at: Time.current)
    end
    back
  end

  private

  def read_only_flight?
    @flight && (@flight.cancelled? || @flight.checklist_version_id != @operation.checklist_version_id)
  end

  def set_operation
    @operation = FlightOperation.find(params[:flight_operation_id])
    back(alert: "This operation is closed.") if @operation.closed?
  end

  def back(**flash)
    path = @flight ? checklist_flight_operation_path(@operation, flight_id: @flight.id) : flight_operation_path(@operation)
    redirect_to path, status: :see_other, **flash
  end
end
