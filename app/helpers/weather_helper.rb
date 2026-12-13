module WeatherHelper
  # Planned in a campaign, dated, and still on the ground.
  def forecastable?(flight)
    operation = flight.flight_operation
    operation.present? && !operation.closed? && flight.preparation? && !flight.started_at && flight.flown_on.present? &&
      flight.flown_on >= operation.today && flight.operational_status.in?(%w[planned preparation ready])
  end

  # The first day the flight enters the forecast, while it is still too far ahead.
  def forecast_opens_on(flight)
    day = flight.flown_on - Weather::Forecast::HORIZON_DAYS
    day if day > flight.flight_operation.today
  end

  def weather_temperature(outlook)
    "#{outlook.temperatures.map { |value| value.to_s.sub("-", "−") }.join(" to ")} °C"
  end

  def weather_freezing_level(outlook)
    "#{outlook.freezing_levels.map { |value| number_with_delimiter(value) }.join(" to ")} m"
  end

  def weather_rain(outlook)
    "#{number_with_precision(outlook.rain, precision: 1, strip_insignificant_zeros: true)} mm"
  end
end
