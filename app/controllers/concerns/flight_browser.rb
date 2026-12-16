module FlightBrowser
  extend ActiveSupport::Concern

  private

  def load_browser_context
    @query = params[:q].to_s.strip
    @filter = params[:filter].presence_in(Flights::Logbook::FILTERS) || (@flight_import&.set_aside? ? "set_aside" : "flights")
    @visibility = (params[:visibility] == "team" ? "public" : params[:visibility]).presence_in(Flight::EFFECTIVE_VISIBILITIES) || "all"
    @folder_filter = requested_folder
    @environment = params[:environment].presence_in(Flight::ENVIRONMENTS)
    @page = [ params[:page].to_i, 1 ].max
  end

  def load_browser(panel: nil, focus: nil)
    load_browser_context
    @browser_workspace = true
    @browser_panel = panel
    folders = FlightFolder.visible_to(Current.user)
    @folders = folders.personal.includes(:memberships).ordered
    @campaigns, @archives = FlightOperation.with_team_member(Current.user).ordered.includes(:flight_folder).partition { |campaign| !campaign.closed? }
    @destination_folders = FlightFolder.contributable_to(Current.user).ordered
    @folder_filter ||= focus.folder_id.to_s if focus&.folder&.visible_to?(Current.user)
    if @folder_filter && @folder_filter != "unfiled"
      @folder = folders.preload(flight_operation: { team: :avatar_attachment, crew_members: { user: :avatar_attachment } }).find(@folder_filter)
    end
    @campaign = @folder&.flight_operation
    logbook = Flights::Logbook.new(user: Current.user, filter: @filter, query: @query, visibility: @visibility, folder: @folder_filter, environment: @environment)
    entries = logbook.page(@page)
    @next_page = @page + 1 if entries.size > Flights::Logbook::PER_PAGE
    @total_pages = [ (logbook.count.to_f / Flights::Logbook::PER_PAGE).ceil, 1 ].max if @next_page || @page > 1
    @flight_total = logbook.flight_count if @next_page || @page > 1
    @flights = entries.first(Flights::Logbook::PER_PAGE)
    # One grouped query for the whole page: which flights have tunnel cameras ready.
    @camera_counts = TunnelVideo.ready.where(flight_id: @flights.grep(Flight).map(&:id)).group(:flight_id).distinct.count(:camera)
    # Likewise for the flight time of the tunnel flights on the page.
    @tunnel_flying_durations = Flights::TunnelFlyingDuration.for(@flights.grep(Flight).select(&:tunnel?).map(&:id))
    visible = Flight.visible_to(Current.user)
    @folder_counts = visible.in_logbook.group(:folder_id).count
    @unfiled_count = @folder_counts.fetch(nil, 0)
    @browser_title = @campaign&.name || @folder&.name || (@folder_filter == "unfiled" ? "Unfiled" : @filter == "set_aside" ? "Excluded recordings" : @filter == "mine" ? "My flights" : "All flights")
    @selected_entry = if panel == "recording"
      @flight_import
    elsif panel
      @flights.find { |entry| entry == focus }
    else
      @flights.find { |entry| "#{entry.is_a?(FlightImport) ? 'import' : 'flight'}:#{entry.id}" == params[:selected] } || @flights.first
    end
    @preview_points = panel ? [] : Flights::RoutePreview.call(@selected_entry)
  end

  def requested_folder
    value = params[:folder].presence
    return if value.nil?
    return value if value.is_a?(String) && (value == "unfiled" || value.match?(/\A[1-9][0-9]*\z/))

    raise ActiveRecord::RecordNotFound
  end

  def browser_return_parameters
    params.permit(:folder, :filter, :q, :visibility, :environment, :page).to_h
  end
end
