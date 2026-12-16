class FlightActivity < ApplicationRecord
  belongs_to :app_token
  belongs_to :flight

  def sync!(state)
    with_lock do
      if started_at && !update_token
        # A late registration still needs to end a cancelled activity.
        destroy! if !state && started_at < 8.hours.ago
        next
      end
      next destroy! unless state || started_at

      digest = Digest::SHA256.hexdigest(state.to_json)
      next if digest == state_digest

      event = started_at ? "update" : "start"
      event = "end" unless state
      token = update_token || app_token.activity_token
      next unless token

      result = PushNotifications::ActivityKit.send_event(token, sandbox: app_token.activity_sandbox, aps: payload(event, state))
      if result == :invalid
        AppToken.where(id: app_token_id, activity_token: token).update_all(activity_token: nil) unless started_at
        update!(update_token: nil) if started_at
      elsif state
        update!(started_at: started_at || Time.current, state_digest: digest)
      else
        destroy!
      end
    end
  end

  private

  def payload(event, state)
    now = Time.current.to_i
    state ||= { phase: "Ended", detail: "", offline: false, debrief: false }
    # Swift Codable dates use seconds since 2001. APNs timestamps use Unix seconds.
    aps = { event:, timestamp: now, "content-state": state.merge(updated: now - 978_307_200) }
    if event == "start"
      aps.merge!("attributes-type": "FlightAttributes", "input-push-token": 1,
        attributes: { campaign: flight.flight_operation_id, flight: flight.id, code: flight.code, remoteID: id },
        alert: { title: state[:campaignName], body: [ state[:location], state[:detail].presence || state[:phase] ].join(" · ") })
    elsif event == "end"
      aps[:"dismissal-date"] = now - 1
    end
    aps
  end
end
