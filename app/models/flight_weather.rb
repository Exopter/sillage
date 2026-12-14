class FlightWeather < ApplicationRecord
  belongs_to :flight

  FIELDS = {
    "sky" => [ "Sky", nil ], "wind" => [ "Wind", "km/h" ], "direction" => [ "Wind from", "°" ],
    "gusts" => [ "Gusts", "km/h" ], "temperature" => [ "Temperature", "°C" ],
    "visibility" => [ "Visibility", "km" ], "qnh" => [ "QNH", "hPa" ], "rain" => [ "Rain (6 min)", "mm" ], "note" => [ "Field note", nil ]
  }.freeze
  LIMITS = { "rain" => 0..500, "wind" => 0..500, "direction" => 0..360, "gusts" => 0..500,
    "temperature" => -100..70, "visibility" => 0..500, "qnh" => 800..1100 }.freeze

  def values
    observation.fetch("values", {}).merge(revisions.last&.fetch("changes") || {})
  end

  def revise(input, author)
    changes = values.merge(input.transform_values { |v| v.to_s.strip.presence })
    changes.each do |key, value|
      next unless value
      if LIMITS.key?(key) && value.length > 12
        errors.add(key, "is too long")
        next
      end
      next if key == "direction" && value == "VRB"
      next if key == "visibility" && value.match?(/\A\d+(\.\d+)?\+\z/) && value.to_f <= 500

      if (range = LIMITS[key])
        number = Float(value, exception: false)
        errors.add(key, "must be between #{range.min} and #{range.max}") unless number && range.cover?(number)
      elsif value.length > (key == "note" ? 500 : 60)
        errors.add(key, "is too long")
      end
    end
    errors.add(:base, "Enter at least one weather value.") if changes.except("note").compact.empty?
    return false if errors.any?

    changes.delete_if { |key, value| observation.dig("values", key) == value }
    return true if changes == (revisions.last&.fetch("changes") || {})

    revisions << { "author_id" => author.id, "at" => Time.current.iso8601, "changes" => changes }
    save!
  end
end
