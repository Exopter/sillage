require "test_helper"
require Rails.root.join("db/seeds/exowing_checklist")

class FlightOperations::NoticesTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @zone = ActiveSupport::TimeZone["Africa/Casablanca"]
    travel_to at(14, 12)
    @previous_cache, Rails.cache = Rails.cache, ActiveSupport::Cache::MemoryStore.new
    @pilot, @operator, @follower = users(:julien), users(:operator), users(:member)
    @engineer = User.create!(email_address: "engineer@example.com", password: "password123456", role: "operator",
      first_name: "Eli", last_name: "Engineer", invitation_accepted_at: Time.current)
    @pilot.update!(first_name: "Field", last_name: "Pilot")
    @operator.update!(role: "operator", first_name: "Field", last_name: "Operator")
    { @pilot => %w[test_pilot], @operator => %w[operator], @engineer => %w[exowing_engineer exowing_verificator] }.each do |user, codes|
      codes.each { |code| user.user_certifications.create!(code:, granted_by: @pilot) }
    end
    @wing = Assembly.create!(name: "Wing", serviceability_state: "serviceable")
    campaign_aircraft.installations.create!(installable: @wing, installed_at: 1.day.ago)
    version = ChecklistVersion.create!(phases: ExowingChecklist.phases("v07"), version_label: "V0.7", published_at: Time.current)
    @campaign = FlightOperation.create!(name: "First flights", location: "Beni Mellal", time_zone: "Africa/Casablanca", aircraft: aircraft(:exowing),
      starts_on: "2026-12-14", ends_on: "2026-12-20", mothership: "Carrier", created_by: @pilot, checklist_version: version)
    { "pilot" => @pilot, "flightOperator" => @operator, "maintenance" => @engineer }.each { |role, user| @campaign.crew_members.create!(role:, name: user.full_name) }
    @campaign.team << @follower
  end

  teardown { Rails.cache = @previous_cache }

  test "both operators receive the evening reminder" do
    @follower.update!(role: "operator")
    @follower.user_certifications.create!(code: "operator", granted_by: @pilot)
    @campaign.crew_members.create!(role: "flightOperator", name: @follower.full_name)
    plan(15, "09:20")
    recipients = due(at(14, 18)).select { |notice| notice.key.start_with?("eve/") }.map(&:user)
    assert_equal [ @pilot, @operator, @follower, @engineer ].to_set, recipients.to_set
  end

  test "the evening before names the flight, its weather and what is left" do
    plan(15, "09:20")
    plan(15, "14:00")
    step = { at: at(15, 9).utc, hours: 1, symbol: "clearsky_day", temperature: 12.0, wind: 12.2, wind_from: 45, cloud: 0, rain: 0 }
    @campaign.forecast.refresh!(places: Struct.new(:place) { def find(_) = place }.new(Weather::PlaceFinder::Place.new(name: "Beni Mellal", latitude: 32.3, longitude: -6.3)),
      provider: Struct.new(:step) { def fetch(**) = { updated_at: Time.current, steps: [ step ] } }.new(step), freezing: Struct.new(:levels) { def fetch(**) = levels }.new({}))
    assert_empty titles(at(14, 17, 59), only: "eve/")

    notices = due(at(14, 18)).select { |notice| notice.key.start_with?("eve/") }
    assert_equal [ @pilot, @operator, @engineer ].to_set, notices.map(&:user).to_set
    mine = notices.find { |notice| notice.user == @pilot }
    count = @campaign.checklist.phase("phase_00")["items"].size
    assert_equal "Tomorrow, 09:20 · Beni Mellal", mine.title
    assert_equal "2 flights planned. Clear sky, wind 12 km/h NE (MET Norway). #{count} Pre-ops checks left for you.", mine.body
    assert_equal "/ops/phase/phase_00", mine.path
    theirs = notices.find { |notice| notice.user == @engineer }
    assert_equal "2 flights planned. Clear sky, wind 12 km/h NE (MET Norway).", theirs.body
    assert_nil theirs.path
  end

  test "everyone is reminded of what is theirs, at any hour" do
    plan(15, "04:30")
    assert_empty titles(at(15, 1, 29), except: "approval")
    notices = due(at(15, 1, 31))
    assert_equal [ [ @pilot, "Checklist V0.7 is yours to approve" ], [ @pilot, "#{@campaign.checklist.phase("phase_0")["items"].size} Daily checks are yours" ],
      [ @engineer, "The wing is waiting for you" ] ], notices.map { |notice| [ notice.user, notice.title ] }
    assert_equal "Review it before the 04:30 flight.", notices.first.body
    assert_equal "The 04:30 flight needs your release.", notices.last.body
  end

  test "all met is told to the others once the last signature is in, and never says ready" do
    flight = plan(15, "09:20")
    travel_to at(15, 8)
    prepare_everything
    notices = due(Time.current)
    assert_equal [ @pilot, @operator ], notices.map(&:user)
    assert_equal "09:20 flight: 5 of 5 prerequisites met", notices.first.title
    assert_equal "/ops/flight/#{flight.id}", notices.first.path
    assert notices.none? { |notice| "#{notice.title} #{notice.body}".match?(/ready|clear to|\bgo\b/i) }
  end

  test "a release that ends before the flight is told in time" do
    travel_to at(14, 14)
    prepare_everything
    plan(15, "16:20")
    assert_empty titles(at(15, 11, 59), only: "expiry")
    notice = due(at(15, 12, 1)).find { |entry| entry.key.start_with?("expiry") }
    assert_equal @engineer, notice.user
    assert_equal "Wing release expires at 14:00", notice.title
    assert_equal "The 16:20 flight needs a new one, which you can sign from 14:00.", notice.body
  end

  test "nothing is sent from boarding to the end of Taxi, then each one gets what follows" do
    flight = plan(15, "09:20")
    plan(15, "12:00")
    travel_to at(15, 9)
    prepare_everything
    park = @campaign.checklist.phase("flight_1")["items"]
    boarding = ChecklistLayout.new(@campaign.checklist.phase("flight_1")).groups.last[1]
    sign("flight_1", park - boarding, flight:)
    assert_not quiet?
    sign("flight_1", boarding.first(1), flight:)
    assert_predicate self, :quiet?
    assert_empty due(Time.current)
    sign("flight_1", boarding.drop(1), flight:)
    sign("flight_2", @campaign.checklist.phase("flight_2")["items"], flight:)
    travel_to at(15, 10)
    taxi = @campaign.checklist.phase("flight_7")["items"]
    sign("flight_7", taxi.drop(1), flight:)
    assert_empty due(Time.current)
    sign("flight_7", taxi.first(1), flight:)

    wing = due(Time.current).sole
    assert_equal [ @engineer, "The wing is back with you", "#{flight.code} is down. The 12:00 flight needs your release." ], [ wing.user, wing.title, wing.body ]
    assert_empty titles(Time.current + 4.minutes, only: "return/")
    back = due(Time.current + 5.minutes).find { |notice| notice.key.start_with?("return/") }
    assert_equal [ @pilot, "Welcome back", "/ops/action/debrief?flight=#{flight.id}" ], [ back.user, back.title, back.path ]
    flight.flight_debriefs.create!(user: @pilot, uuid: SecureRandom.uuid, status: "recording")
    assert_empty titles(Time.current + 5.minutes, only: "return/")
  end

  test "a reminder progresses from Taxi to follow-up and the next local morning" do
    flight = fly(plan(14, "12:00"))

    assert_equal "Welcome back", titles(at(14, 12, 5), only: "return/").sole
    assert_empty titles(at(14, 13, 29), only: "debrief-follow-up/")
    assert_equal "Debrief still pending for #{flight.code}", titles(at(14, 13, 30), only: "debrief-follow-up/").sole
    assert_empty titles(at(14, 13, 30), only: "return/")
    assert_empty titles(at(15, 8, 59), only: "debrief-recap/")

    recap = due(at(15, 9)).find { |notice| notice.key.start_with?("debrief-recap/") }
    assert_equal @pilot, recap.user
    assert_equal "1 debrief still pending for First flights", recap.title
    assert_nil recap.path
    assert_empty titles(at(16, 9), only: "debrief-")
  end

  test "a same-day flight moves a follow-up earlier without crowding the first reminder" do
    flight = fly(plan(14, "12:00"))
    plan(14, "12:45")
    plan(14, "13:15")
    FlightNotification.create!(flight_operation: @campaign, user: @pilot, key: "return/#{flight.id}",
      title: "Welcome back", body: "Record your debrief.", sent_at: at(14, 12, 20), expires_at: at(14, 13, 20))

    assert_empty titles(at(14, 12, 44), only: "debrief-follow-up/")
    assert_empty titles(at(14, 12, 45), only: "debrief-follow-up/")
    assert_equal "Debrief still pending for #{flight.code}", titles(at(14, 12, 50), only: "debrief-follow-up/").sole
  end

  test "reminder wording follows the actionable debrief state" do
    flight = fly(plan(14, "12:00"))
    entry = flight.flight_debriefs.create!(user: @pilot, uuid: SecureRandom.uuid, status: "recording")
    assert_empty titles(at(14, 12, 5), only: "return/")
    assert_equal "Resume your debrief for #{flight.code}", titles(at(14, 12, 11), only: "return/").sole

    %w[uploaded processing].each do |status|
      entry.update!(status:)
      assert_empty titles(at(14, 13, 30), only: "debrief-follow-up/")
      assert_empty titles(at(15, 9), only: "debrief-recap/")
      assert_empty titles(at(14, 15), only: "day/")
    end

    entry.update!(status: "ready")
    assert_equal "Review your debrief for #{flight.code}", titles(at(14, 13, 30), only: "debrief-follow-up/").sole
    entry.update!(status: "failed")
    assert_equal "Retry your debrief for #{flight.code}", titles(at(14, 13, 30), only: "debrief-follow-up/").sole
    entry.update!(status: "published")
    assert_empty titles(at(14, 13, 30), only: "debrief-follow-up/")
    assert_empty titles(at(15, 9), only: "debrief-recap/")
  end

  test "the morning recap is grouped and rechecks its copy when the push is sent" do
    missing = fly(plan(14, "12:00"))
    failed = fly(plan(14, "12:00"))
    failed.flight_debriefs.create!(user: @pilot, uuid: SecureRandom.uuid, status: "failed")
    phone(@pilot)
    travel_to at(15, 9)
    notices(Time.current).publish!
    recap = FlightNotification.find_by!(key: "debrief-recap/2026-12-15")
    assert_equal "2 debriefs still pending for First flights", recap.title
    assert_includes recap.body, "1 to record and 1 to retry"
    debrief(missing)

    sent = []
    expo_answers(->(_action, messages) { sent.concat(messages) && [ { "status" => "ok", "id" => "receipt-1" } ] }) do
      PushNotificationJob.perform_now(recap)
      notices(Time.current + 45.minutes).publish!
      PushNotificationJob.perform_now(recap)
    end
    assert_equal "1 debrief still pending for First flights", sent.sole[:title]
    assert_includes sent.sole[:body], "1 to retry"
    assert_equal 1, FlightNotification.where(key: "debrief-recap/2026-12-15").count
  end

  test "a reminder overtaken by another flight catches up at the current stage after Taxi" do
    first = fly(plan(14, "12:00"))
    second = plan(14, "13:00")
    travel_to at(14, 12, 1)
    sign("flight_2", @campaign.checklist.phase("flight_2")["items"], flight: second)
    assert_empty titles(at(14, 13, 30), only: "debrief-follow-up/")

    travel_to at(14, 14)
    sign("flight_7", @campaign.checklist.phase("flight_7")["items"], flight: second)
    reminders = due(at(14, 14, 5)).select { |notice| notice.key.start_with?("return/", "debrief-follow-up/") }
    assert_equal "debrief-follow-up/#{first.id}", reminders.sole.key
  end

  test "a skipped Taxi check ends the silence but sends no greeting and no summary" do
    flight = fly(plan(14, "12:00"), skip: true)
    assert_not quiet?
    assert_empty titles(Time.current + 10.minutes, only: "return/")
    debrief(flight)
    assert_empty titles(Time.current + 3.hours, only: "day/")
  end

  test "an unfinished Taxi list does not silence the campaign for good" do
    flight = plan(14, "12:00")
    plan(14, "19:00")
    sign("flight_2", @campaign.checklist.phase("flight_2")["items"], flight:)
    assert_predicate self, :quiet?
    travel 6.hours
    assert_not quiet?
    assert_empty titles(Time.current, only: "wing/")
  end

  test "the day is told to the crew and the team once nothing more was planned" do
    debrief(fly(plan(14, "12:00")))
    assert_empty titles(Time.current + 119.minutes, only: "day/")
    plan(16, "08:00")
    notices = due(Time.current + 121.minutes).select { |notice| notice.key.start_with?("day/") }
    assert_equal [ @pilot, @operator, @engineer, @follower ].to_set, notices.map(&:user).to_set
    assert_equal [ "Day 1 complete · 1 flight" ], notices.map(&:title).uniq
    assert_equal "The debrief is in. Next flight Wed 16 Dec, 08:00.", notices.first.body
    plan(14, "18:00")
    assert_empty titles(Time.current + 121.minutes, only: "day/")
  end

  test "a notice is sent once, to people with a phone, and dropped when it no longer holds" do
    flight = plan(15, "09:20")
    travel_to at(15, 8)
    assert_no_difference("FlightNotification.count") { CampaignNoticesJob.perform_now }
    phone(@engineer)
    assert_enqueued_jobs(1, only: PushNotificationJob) { 2.times { CampaignNoticesJob.perform_now } }
    notification = FlightNotification.sole
    assert_equal @engineer, notification.user
    flight.update!(status: "cancelled")
    PushNotificationJob.perform_now(notification)
    assert_equal 0, FlightNotification.count
  end

  test "the push carries its campaign and page, and an unreachable phone is forgotten" do
    plan(15, "09:20")
    travel_to at(15, 8)
    [ phone(@engineer, "one"), phone(@engineer, "two") ]
    CampaignNoticesJob.perform_now
    sent = nil
    answer = [ { "status" => "ok", "id" => "receipt-1" }, { "status" => "error", "details" => { "error" => "DeviceNotRegistered" } } ]
    expo_answers(->(action, payload) { (sent = payload) && answer }) { PushNotificationJob.perform_now(FlightNotification.sole) }
    assert_equal 2, sent.size
    assert_equal({ campaign: @campaign.id, path: "/ops/action/release" }, sent.first[:data])
    assert_operator sent.first[:ttl], :<=, 30.minutes.to_i
    assert_predicate FlightNotification.sole.sent_at, :present?
    assert_equal 1, PushDevice.count
    expo_answers(->(_action, _payload) { { "receipt-1" => { "status" => "error", "details" => { "error" => "DeviceNotRegistered" } } } }) do
      PushReceiptsJob.perform_now({ "receipt-1" => PushDevice.sole.token })
    end
    assert_equal 0, PushDevice.count
  end

  test "a refused push is reported, not counted as sent, and not repeated" do
    plan(15, "09:20")
    travel_to at(15, 8)
    phone(@engineer)
    CampaignNoticesJob.perform_now
    assert_error_reported(PushNotifications::Expo::Rejected) do
      expo_answers(->(_action, _payload) { [ { "status" => "error", "details" => { "error" => "InvalidCredentials" } } ] }) { PushNotificationJob.perform_now(FlightNotification.sole) }
    end
    assert_nil FlightNotification.sole.sent_at
    assert_equal 1, PushDevice.count
    assert_no_enqueued_jobs(only: PushNotificationJob) { CampaignNoticesJob.perform_now }
  end

  test "flight changes use the actor and discard superseded schedules before delivery" do
    phone(@engineer)
    flight = @pilot.flights.create!(flight_operation: @campaign, status: "preparation", flown_on: @campaign.today,
      flown_at: "15:00", campaign_event_actor: @operator)
    flight.update!(flown_at: "16:00")
    flight.update!(status: "cancelled")
    changes = FlightNotification.where(user: @engineer).order(:id).to_a

    assert_equal [
      "Field Operator scheduled #{flight.code} for 14 Dec at 15:00.",
      "Field Operator moved #{flight.code} from 14 Dec at 15:00 to 14 Dec at 16:00.",
      "Field Operator cancelled #{flight.code}."
    ], changes.map(&:title)
    assert_empty FlightNotification.where(user: [ @follower, @operator ])
    travel 1.minute
    sent = []
    expo_answers(->(_action, messages) { sent.concat(messages) && [ { "status" => "ok", "id" => "receipt-1" } ] }) do
      assert_enqueued_jobs(3, only: PushNotificationJob) { 2.times { CampaignNoticesJob.perform_now } }
      changes.each { |notice| PushNotificationJob.perform_now(notice) }
      PushNotificationJob.perform_now(changes.last)
    end
    assert_equal [ changes.last.title ], sent.pluck(:title)
  end

  test "an assigned campaign owner is told who another operator assigned" do
    @follower.update!(role: "operator")
    @follower.user_certifications.create!(code: "operator", granted_by: @pilot)
    events = FlightOperations::CampaignEvents.new(@campaign, actor: @operator)
    @campaign.record do
      previous = events.crew
      @campaign.crew_members.create!(role: "flightOperator", name: @follower.full_name)
      events.crew_changed(previous)
    end

    owner_notice = FlightNotification.find_by!(user: @pilot)
    assert_equal "Field Operator assigned #{@follower.full_name} the Operator role on First flights.", owner_notice.title
    assert events.current?(owner_notice)
    @campaign.crew_members.find_by!(user: @follower).destroy!
    assert_not events.current?(owner_notice)
  end

  test "campaign logistics reach both crew and team" do
    events = FlightOperations::CampaignEvents.new(@campaign, actor: @operator)
    @campaign.record do
      @campaign.update!(location: "New site", ends_on: @campaign.ends_on + 1.day)
      events.program_changed(@campaign.saved_changes)
    end
    assert_equal [ @pilot.id, @engineer.id, @follower.id ].sort, FlightNotification.pluck(:user_id).sort
    notice = FlightNotification.find_by!(user: @follower)
    assert_includes notice.title, "Field Operator rescheduled First flights"
    assert_includes notice.body, "Site: New site."
    assert events.current?(notice)
  end

  test "event delivery waits through Taxi and rechecks the recipient after" do
    phone(@follower)
    flight = plan(14, "12:00")
    sign("flight_2", @campaign.checklist.phase("flight_2")["items"], flight:)
    FlightOperations::CampaignEvents.new(@campaign, actor: @operator).team_added([])
    notice = FlightNotification.sole
    travel 1.minute
    CampaignNoticesJob.perform_now
    expo_answers(->(*) { flunk "No push during Taxi" }) { PushNotificationJob.perform_now(notice) }
    assert_nil notice.reload.sent_at

    taxi = @campaign.checklist.phase("flight_7")["items"]
    sign("flight_7", taxi, flight:)
    @campaign.team.delete(@follower)
    travel 1.minute
    expo_answers(->(*) { flunk "No push after access is removed" }) { PushNotificationJob.perform_now(notice) }
    assert_nil notice.reload.dispatch_at
  end

  test "an unresolved maintenance blocker is only raised for the pilot and maintenance" do
    flight = plan(14, "14:00")
    @wing.update!(serviceability_state: "quarantined")
    blocked = due(Time.current).select { |notice| notice.key.start_with?("blocked/") }
    assert_equal [ @pilot, @engineer ], blocked.map(&:user)
    assert_equal [ "Wing release blocked for #{flight.code}" ], blocked.map(&:title).uniq
    assert_empty titles(Time.current, only: "wing/")

    @wing.update!(serviceability_state: "serviceable")
    assert_empty titles(Time.current, only: "blocked/")
  end

  test "forecasts are refreshed with no page open, for flights close enough" do
    plan(14, "15:00")
    assert_enqueued_jobs(1, only: WeatherForecastJob) { CampaignForecastsJob.perform_now }
    @campaign.update!(closed_at: Time.current)
    Rails.cache.clear
    assert_no_enqueued_jobs(only: WeatherForecastJob) { CampaignForecastsJob.perform_now }
  end

  test "activities start once per linked phone at local H-30 including across midnight" do
    flight = plan(15, "00:15")
    @campaign.team << @operator
    phones = [ @pilot, @operator, @follower, @engineer, @pilot ].map { |user| activity_phone(user) }
    activity_phone(users(:invited))
    activity_phone(User.create!(email_address: "other@example.com", password: "password123456", invitation_accepted_at: Time.current))
    activity_pushes do |sent|
      travel_to at(14, 23, 44)
      FlightActivitiesJob.perform_now(flight.id)
      assert_empty sent
      travel_to at(14, 23, 45)
      perform_enqueued_jobs { FlightActivitiesJob.perform_now }
      FlightActivitiesJob.perform_now(flight.id)
      assert_equal phones.map(&:activity_token).sort, sent.map(&:first).sort
      payload = sent.first.last
      assert_equal "start", payload[:event]
      assert_equal flight.id, payload[:attributes][:flight]
      assert_equal "First flights", payload[:"content-state"][:campaignName]
      assert_equal "Beni Mellal", payload[:"content-state"][:location]
      assert_equal at(15, 0, 15).to_i - 978_307_200, payload[:"content-state"][:departure]
      assert_equal "Planned 00:15", payload[:"content-state"][:detail]
      assert_equal Time.current.to_i - 978_307_200, payload[:"content-state"][:updated]
    end
  end

  test "untimed flight waits for its own first mark, updates and ends on cancellation" do
    flight = legacy_flight
    other = legacy_flight
    activity_phone(@follower)
    activity_pushes do |sent|
      sign("phase_0", @campaign.checklist.phase("phase_0")["items"].first(1))
      FlightActivitiesJob.perform_now(flight.id)
      assert_empty sent
      items = @campaign.checklist.phase("flight_1")["items"]
      perform_enqueued_jobs(only: FlightActivitiesJob) { sign("flight_1", items.first(1), flight:) }
      FlightActivitiesJob.perform_now(other.id)
      assert_equal 1, sent.size
      assert_nil sent.first.last[:"content-state"][:departure]
      assert_equal "Park", sent.first.last[:"content-state"][:phase]
      FlightActivity.sole.update!(update_token: "ab" * 32)
      perform_enqueued_jobs(only: FlightActivitiesJob) do
        sign("flight_1", [ items.second ], flight:)
        assert_equal 1, sent.size
        sign("flight_2", @campaign.checklist.phase("flight_2")["items"].first(1), flight:)
        assert_equal "Ascent", sent.last.last[:"content-state"][:phase]
        assert_equal Time.current.to_i - 978_307_200, sent.last.last[:"content-state"][:start]
        sign("flight_3", @campaign.checklist.phase("flight_3")["items"].first(1), flight:)
        assert_equal "Exit", sent.last.last[:"content-state"][:phase]
        flight.update!(exit_at: Time.current)
        assert_equal "Flight", sent.last.last[:"content-state"][:phase]
        flight.update!(opening_at: Time.current)
        assert_equal "Canopy", sent.last.last[:"content-state"][:phase]
        flight.update!(status: "cancelled")
      end
      assert_equal %w[start update update update update end], sent.map { |_, aps| aps[:event] }
      assert_equal "ab" * 32, sent.last.first
      assert_empty FlightActivity.all
    end
  end

  test "recording data triggers untimed flights only and removed followers stop receiving updates" do
    flight = legacy_flight
    later = plan(14, "14:00")
    activity_phone(@follower)
    activity_pushes do |sent|
      perform_enqueued_jobs(only: FlightActivitiesJob) do
        later.update!(remote_start_requested_at: Time.current)
        flight.update!(sensor_sample_count: 1)
      end
      assert_equal [ flight.id ], sent.map { |_, aps| aps[:attributes][:flight] }
      FlightActivity.sole.update!(update_token: "ab" * 32)
      @campaign.team.delete(@follower)
      FlightActivitiesJob.perform_now(flight.id)
      assert_equal "end", sent.last.last[:event]
    end
  end

  test "a reschedule ends the old activity and a delayed update token catches up" do
    flight = plan(14, "12:20")
    activity_phone(@pilot)
    activity_pushes do |sent|
      FlightActivitiesJob.perform_now(flight.id)
      flight.update!(flown_at: "15:00")
      FlightActivitiesJob.perform_now(flight.id)
      assert_equal 1, sent.size
      FlightActivity.sole.update!(update_token: "cd" * 32)
      FlightActivitiesJob.perform_now(flight.id)
      travel_to at(14, 14, 30)
      FlightActivitiesJob.perform_now(flight.id)
      assert_equal %w[start end start], sent.map { |_, aps| aps[:event] }
      assert_not_equal sent.first.last[:attributes][:remoteID], sent.last.last[:attributes][:remoteID]
      assert_equal "Planned 15:00", sent.last.last[:"content-state"][:detail]
    end
  end

  test "an undated flight starts on a remote request and no start is sent after landing" do
    flight = legacy_flight(undated: true)
    activity_phone(@operator)
    activity_pushes do |sent|
      perform_enqueued_jobs(only: FlightActivitiesJob) { flight.update!(remote_start_requested_at: Time.current) }
      assert_equal 1, sent.size
      FlightActivity.sole.update!(update_token: "ef" * 32)
      flight.update!(landing_at: Time.current)
      activity_phone(@follower)
      FlightActivitiesJob.perform_now(flight.id)
      assert_equal %w[start end], sent.map { |_, aps| aps[:event] }
    end
  end

  private

  def activity_phone(user)
    AppToken.issue!(user:).tap { |session| session.update!(activity_token: SecureRandom.hex(32)) }
  end

  def activity_pushes
    provider = PushNotifications::ActivityKit
    configured, send_event = provider.method(:configured?), provider.method(:send_event)
    sent = []
    provider.define_singleton_method(:configured?) { true }
    provider.define_singleton_method(:send_event) do |token, sandbox:, aps:|
      sent << [ token, aps ]
      :accepted
    end
    yield sent
  ensure
    provider.define_singleton_method(:configured?, configured)
    provider.define_singleton_method(:send_event, send_event)
  end

  def at(day, hour, minute = 0) = @zone.local(2026, 12, day, hour, minute)
  def notices(now) = FlightOperations::Notices.new(FlightOperation.find(@campaign.id), now:)
  def due(now) = notices(now).due
  def quiet? = notices(Time.current).quiet?

  def titles(now, only: "", except: nil)
    due(now).select { |notice| notice.key.start_with?(only) && !(except && notice.key.start_with?(except)) }.map(&:title)
  end

  # Reproduce records created before campaign schedules became mandatory.
  def legacy_flight(undated: false)
    flight = plan(14, "12:00")
    flight.update_columns(flown_at: nil, flown_on: undated ? nil : flight.flown_on)
    flight
  end

  def plan(day, time)
    @pilot.flights.create!(flight_operation: @campaign, status: "preparation", flown_on: "2026-12-#{day}", flown_at: time)
  end

  def sign(list, items, flight: nil, by: @pilot, reason: nil)
    day = flight ? flight.flown_on : @campaign.day_for(list)
    items.each do |item|
      @campaign.checks.create!(list:, day:, item_key: item["id"], signer_name: by.full_name, recorded_by: by, flight:, signed_at: Time.current, skipped_reason: reason)
    end
  end

  # The engineer signs last.
  def prepare_everything
    document = @campaign.documents.fetch("Check-list")
    @campaign.procedure_approvals.create!(document: "Check-list", version: document[:version], source_edited_on: document[:edited_on],
      signer_name: @pilot.full_name, approved_at: 2.minutes.ago, recorded_by: @pilot)
    travel(-1.minute) { %w[phase_00 phase_0].each { |list| sign(list, @campaign.checklist.phase(list)["items"]) } }
    @campaign.wing_releases.create!(uid: SecureRandom.uuid, signer_name: @engineer.full_name, released_at: Time.current, recorded_by: @engineer)
  end

  def fly(flight, skip: false)
    sign("flight_2", @campaign.checklist.phase("flight_2")["items"], flight:)
    taxi = @campaign.checklist.phase("flight_7")["items"]
    sign("flight_7", taxi.drop(1), flight:)
    sign("flight_7", taxi.first(1), flight:, reason: ("Damaged cover" if skip))
    flight
  end

  def debrief(flight)
    flight.flight_debriefs.create!(user: @pilot, uuid: SecureRandom.uuid, status: "published", summary: "Good")
  end

  def phone(user, name = "phone")
    PushDevice.register!(app_token: AppToken.issue!(user:), token: "ExponentPushToken[#{name}]", platform: "ios")
  end

  def expo_answers(answer)
    original = PushNotifications::Expo.instance_method(:post)
    PushNotifications::Expo.define_method(:post) { |action, payload| answer.call(action, payload) }
    yield
  ensure
    PushNotifications::Expo.define_method(:post, original)
    PushNotifications::Expo.send(:private, :post)
  end
end
