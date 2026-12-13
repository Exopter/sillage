require "json"
require "net/http"

module PushNotifications
  # Expo relays to Apple and Google. The text passes through them: it never holds flight findings.
  class Expo
    class Unavailable < StandardError; end
    class Rejected < StandardError; end

    ENDPOINT = "https://exp.host/--/api/v2/push/"
    # The Android channel created by the app.
    CHANNEL = "flights"

    # Returns the push tokens by receipt, to check later.
    def deliver(notification, devices)
      return {} if devices.empty?

      tickets = post("send", devices.map { |device| message(notification, device) })
      devices.zip(tickets).each_with_object({}) do |(device, ticket), receipts|
        if ticket&.dig("status") == "ok"
          receipts[ticket["id"]] = device.token
        else
          refused(device.token, ticket)
        end
      end
    end

    def forget_unreachable(receipts)
      post("getReceipts", { ids: receipts.keys }).each do |id, receipt|
        refused(receipts[id], receipt) if receipt["status"] == "error"
      end
    end

    private

    def message(notification, device)
      # A newer version of the same notice replaces the one on the lock screen.
      topic = "campaign-#{notification.flight_operation_id}-#{notification.key}".first(64)
      { to: device.token, title: notification.title, body: notification.body, sound: "default", priority: "high",
        channelId: CHANNEL, threadId: "campaign-#{notification.flight_operation_id}", collapseId: topic, tag: topic,
        ttl: [ (notification.expires_at - Time.current).to_i, 1 ].max,
        data: { campaign: notification.flight_operation_id, path: notification.path }.compact }
    end

    def refused(token, answer)
      reason = answer&.dig("details", "error") || "unknown"
      return PushDevice.where(token:).delete_all if reason == "DeviceNotRegistered"

      Rails.error.report(Rejected.new("Push notification refused: #{reason}"), handled: true)
    end

    def post(action, payload)
      uri = URI.parse(ENDPOINT + action)
      headers = { "Content-Type" => "application/json", "Accept" => "application/json" }
      headers["Authorization"] = "Bearer #{ENV["EXPO_ACCESS_TOKEN"]}" if ENV["EXPO_ACCESS_TOKEN"].present?
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 10) do |http|
        http.post(uri.request_uri, payload.to_json, headers)
      end
      raise Unavailable, "Expo returned HTTP #{response.code}." if response.code == "429" || response.is_a?(Net::HTTPServerError)
      raise Rejected, "Expo returned HTTP #{response.code}." unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body).fetch("data")
    rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, JSON::ParserError, KeyError => error
      raise Unavailable, "Expo failed: #{error.class}"
    end
  end
end
