module PushNotifications
  class ActivityKit
    PROVIDER_TOKENS = ActiveSupport::Cache::MemoryStore.new

    def self.configured?
      return false unless ENV["FLIGHT_LIVE_ACTIVITIES_ENABLED"] == "true"

      %w[APNS_TEAM_ID APNS_KEY_ID APNS_PRIVATE_KEY_BASE64].all? { |key| ENV[key].present? }
    end

    def self.send_event(token, sandbox:, aps:)
      raise "Campaign Live Activities disabled" unless configured?

      host = sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
      headers = {
        "authorization" => "bearer #{provider_token}",
        "apns-topic" => "com.exopter.mobile.push-type.liveactivity",
        "apns-push-type" => "liveactivity",
        "apns-priority" => aps[:event] == "update" ? "5" : "10",
        "apns-expiration" => (Time.current.to_i + 120).to_s
      }
      response = HTTPX.with(timeout: { connect_timeout: 3, request_timeout: 6 })
        .post("https://#{host}/3/device/#{token}", headers:, json: { aps: })
      raise "APNs transport failed" if response.is_a?(HTTPX::ErrorResponse)
      return :accepted if response.status == 200
      return :invalid if response.status == 410 || response.json["reason"] == "BadDeviceToken"

      raise "APNs rejected activity (#{response.status}, #{response.json["reason"]})"
    end

    def self.provider_token
      PROVIDER_TOKENS.fetch("apns/provider/#{ENV.fetch("APNS_KEY_ID")}", expires_in: 45.minutes) do
        key = OpenSSL::PKey.read(Base64.strict_decode64(ENV.fetch("APNS_PRIVATE_KEY_BASE64")))
        JWT.encode({ iss: ENV.fetch("APNS_TEAM_ID"), iat: Time.current.to_i }, key, "ES256", kid: ENV.fetch("APNS_KEY_ID"))
      end
    end
  end
end
