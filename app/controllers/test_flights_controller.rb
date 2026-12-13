# One flight of an operation: followed while the phone runs it, then debriefed.
class TestFlightsController < ApplicationController
  before_action :set_flight

  def show
    no_store
  end

  def update
    return redirect_to_flight(alert: "The flight is still in progress.") unless @test_flight.state.ended?
    return redirect_to_flight(alert: "This debrief is already saved.") if @test_flight.debriefed?

    @operation.record do
      @test_flight.update!(debrief_params.to_h.transform_values { |value| value.to_s.strip }.merge(debriefed_by: helpers.signature_name))
      results = params.fetch(:results, {}).permit(*@test_flight.items.map(&:to_s)).to_h.select { |_, result| TestFlightResult::RESULTS.key?(result) }
      results.each { |item, result| @test_flight.results.find_or_initialize_by(item: item.to_i).update!(result:) }
      @test_flight.results.reload
      @missing = @test_flight.missing_in_debrief
      @test_flight.update!(debriefed_at: Time.current) if params[:finish].present? && @missing.nil?
    end
    return redirect_to_flight(alert: "Draft saved. #{@missing} before the debrief can be finished.") if params[:finish].present? && @missing

    redirect_to_flight(notice: @test_flight.debriefed? ? "Debrief saved." : "Draft saved.")
  end

  private

  def set_flight
    @operation = FlightOperation.visible_to(Current.user).includes(:aircraft, crew_members: :user).find(params[:flight_operation_id])
    @test_flight = @operation.test_flights.includes(:actions, :results, :flight).find(params[:id])
  end

  def debrief_params
    params.require(:test_flight).permit(:drop_altitude, :exit_quality, :feeling, :findings)
  end

  def redirect_to_flight(**flash)
    redirect_to flight_operation_test_flight_path(@operation, @test_flight), status: :see_other, **flash
  end
end
