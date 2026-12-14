class FlightWeathersController < ApplicationController
  before_action { response.headers["Cache-Control"] = "no-store" }
  before_action :load_weather

  def show
    render_weather
  end

  def edit
    render_weather(editing: true)
  end

  def update
    input = params.require(:weather).permit(*FlightWeather::FIELDS.keys).to_h
    raise ActiveRecord::StaleObjectError unless params[:version] == @weather.cache_key_with_version

    if @weather.revise(input, Current.user)
      redirect_to flight_weather_path(@flight), status: :see_other
    else
      render_weather(editing: true, input:, status: :unprocessable_entity)
    end
  rescue ActiveRecord::StaleObjectError, ActiveRecord::RecordNotUnique
    @weather = @flight.reload.flight_weather
    @weather.errors.add(:base, "The weather changed. Review the latest values before saving.")
    render_weather(editing: true, status: :conflict)
  end

  private

  def load_weather
    @flight = Flight.visible_to(Current.user).find(params[:flight_id])
    return head :forbidden unless can_manage_flight?(@flight) && Weather::Archive.new(@flight).eligible?

    @weather = @flight.flight_weather || @flight.build_flight_weather
  end

  def render_weather(editing: false, input: @weather.values, status: :ok)
    render partial: "flight_weathers/panel", locals: { flight: @flight, weather: @weather, editing:, input: }, status:
  end
end
