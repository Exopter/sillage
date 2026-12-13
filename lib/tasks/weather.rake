namespace :weather do
  desc "Link campaigns without a place to the matching suggestion"
  task link_places: :environment do
    Weather::PlaceLinker.new(output: ->(line) { puts line }).call
  end
end
