# Signs, or takes back, one line of a preparation list.
class FlightOperationChecksController < ApplicationController
  before_action :set_operation

  def create
    list = params.require(:list)
    item = FlightProcedures::LISTS.fetch(list) { raise ActiveRecord::RecordNotFound }.find { |entry| entry["id"] == params.require(:item_key) }
    raise ActiveRecord::RecordNotFound unless item

    # The day shown on the page is the one signed, even past midnight.
    day = Date.iso8601(params[:day]) if list != "phase_00"
    @operation.record do
      unless @operation.checks.in_force.exists?(list:, day:, item_key: item["id"])
        @operation.checks.create!(list:, day:, item_key: item["id"], note: params[:note].to_s.strip.presence,
          signer_name: helpers.signature_name, signed_at: Time.current, recorded_by: Current.user)
      end
    end
    back
  end

  def destroy
    check = @operation.checks.in_force.find(params[:id])
    @operation.record { check.update!(removed_at: Time.current) }
    back
  end

  private

  def set_operation
    @operation = FlightOperation.find(params[:flight_operation_id])
    redirect_to flight_operation_path(@operation), status: :see_other, alert: "This operation is closed." if @operation.closed?
  end

  def back
    redirect_to flight_operation_path(@operation), status: :see_other
  end
end
