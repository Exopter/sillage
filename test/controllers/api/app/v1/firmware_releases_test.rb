require "test_helper"

module Api
  module App
    module V1
      class FirmwareReleasesTest < ActionDispatch::IntegrationTest
        setup do
          @dir = Dir.mktmpdir
          @previous = Rails.configuration.x.firmware_directory
          Rails.configuration.x.firmware_directory = @dir
          @bearer = { "Authorization" => "Bearer #{AppToken.issue!(user: users(:operator)).token}" }
        end

        teardown do
          Rails.configuration.x.firmware_directory = @previous
          FileUtils.remove_entry(@dir)
        end

        test "an authenticated lookup returns only the newest release for its model and a temporary download" do
          bytes = "signed test image"
          digest = Digest::SHA256.hexdigest(bytes)
          dir = Pathname(@dir).join("v2-seat")
          dir.mkpath
          dir.join("#{digest}.bin").binwrite(bytes)
          %w[0.1.2 0.1.10].each do |version|
            metadata = { version:, sha256: digest, signature: "A" * 86, size: bytes.bytesize, notes: "", released_at: Time.current.iso8601 }
            dir.join("#{version}.json").write(metadata.to_json)
          end
          latest = api_app_v1_latest_firmware_path(model: "v2-seat", current: "0.1.1")
          get latest
          assert_response :unauthorized
          get latest, headers: @bearer
          assert_response :success
          assert_equal "0.1.10", response.parsed_body.fetch("version")
          url = response.parsed_body.fetch("download_url")
          get url
          assert_response :success
          assert_equal bytes, response.body
          dir.join("#{digest}.bin").binwrite("x" * bytes.bytesize)
          get url
          assert_response :not_found
          dir.join("#{digest}.bin").binwrite(bytes)
          travel 16.minutes do
            get url
            assert_response :not_found
          end
          get api_app_v1_latest_firmware_path(model: "v2-seat", current: "0.1.10"), headers: @bearer
          assert_response :no_content
          get api_app_v1_latest_firmware_path(model: "v2-display", current: "0.1.0"), headers: @bearer
          assert_response :no_content
          get api_app_v1_latest_firmware_path(model: "../", current: "0.1.0"), headers: @bearer
          assert_response :bad_request
        end
      end
    end
  end
end
