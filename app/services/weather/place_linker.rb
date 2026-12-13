module Weather
  # Links campaigns whose location was typed before suggestions existed. A place is linked only when
  # it is the single suggestion holding every word typed: "Viuz" fits three places and stays unlinked,
  # to be picked in the campaign form.
  class PlaceLinker
    def initialize(search: PlaceSearch.new, output: ->(_line) { })
      @search, @output = search, output
    end

    def call(campaigns = FlightOperation.all)
      campaigns.where(place_name: nil).find_each do |campaign|
        place = match(campaign.location)
        # The place describes the same location: no revision, nothing for phones to merge.
        campaign.update_columns(place.slice(:place_name, :latitude, :longitude)) if place
        @output.call("#{campaign.location} -> #{place ? place[:place_name] : "not linked"}")
      rescue PlaceSearch::Error => error
        @output.call("#{campaign.location} -> #{error.message}")
      end
    end

    private

    def match(location)
      wanted = words(location)
      places = @search.call(location).select { |place| (wanted - words(place[:place_name])).empty? }
      places.first if wanted.any? && places.one?
    end

    def words(text) = I18n.transliterate(text.to_s).downcase.scan(/[[:alnum:]]+/)
  end
end
