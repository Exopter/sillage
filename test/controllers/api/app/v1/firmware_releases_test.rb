require "test_helper"
require_relative "../../../../support/firmware_release_files"

module Api
  module App
    module V1
      class FirmwareReleasesTest < ActionDispatch::IntegrationTest
        include FirmwareReleaseFiles

        setup { @token = AppToken.issue!(user: users(:operator)).token }

        test "the latest release requires an app token" do
          get api_app_v1_latest_firmware_path(model: "lite", current: "0.4.0")
          assert_response :unauthorized
        end

        test "no published release reports the running version as the latest" do
          get api_app_v1_latest_firmware_path(model: "lite", current: "0.4.0"), headers: bearer
          assert_response :no_content
          assert_empty response.body
        end

        test "an older recorder receives the newest release and downloads it without the app token" do
          image = firmware_image("0.5.0")
          release = publish_firmware!("0.5.0", image:, notes: "Faster offload.", released_at: Time.utc(2026, 11, 29, 18, 30, 15.25))
          publish_firmware!("0.4.1")

          get api_app_v1_latest_firmware_path(model: "lite", current: "0.4.0"), headers: bearer
          assert_response :success
          assert_equal "no-store", response.headers["Cache-Control"]
          body = response.parsed_body
          assert_equal %w[download_url notes released_at sha256 signature size version], body.keys.sort
          assert_equal "0.5.0", body["version"]
          assert_equal image.bytesize, body["size"]
          assert_equal Digest::SHA256.hexdigest(image), body["sha256"]
          assert_equal release.signature, body["signature"]
          assert_equal 64, Base64.urlsafe_decode64(body["signature"]).bytesize
          assert_equal "Faster offload.", body["notes"]
          # The app decodes ISO 8601 without fractional seconds.
          assert_equal "2026-11-29T18:30:15Z", body["released_at"]

          get body["download_url"]
          assert_response :success
          assert_equal image, response.body
          assert_equal "application/octet-stream", response.media_type
          assert_match "exofdr-lite-0.5.0.bin", response.headers["Content-Disposition"]
        end

        test "blank notes are an empty string" do
          publish_firmware!("0.5.0")
          get api_app_v1_latest_firmware_path(model: "lite", current: "0.4.0"), headers: bearer
          assert_equal "", response.parsed_body["notes"]
        end

        test "versions compare numerically and a current or newer recorder is up to date" do
          publish_firmware!("0.9.0")
          publish_firmware!("0.10.0")

          get api_app_v1_latest_firmware_path(model: "lite", current: "0.9.5"), headers: bearer
          assert_equal "0.10.0", response.parsed_body["version"]
          %w[0.10.0 0.10.1 1.0.0].each do |current|
            get api_app_v1_latest_firmware_path(model: "lite", current:), headers: bearer
            assert_response :no_content, current
          end
        end

        test "withdrawing the newest release offers the previous one" do
          publish_firmware!("0.5.0")
          publish_firmware!("0.6.0").destroy!

          get api_app_v1_latest_firmware_path(model: "lite", current: "0.4.0"), headers: bearer
          assert_equal "0.5.0", response.parsed_body["version"]
        end

        test "malformed queries are refused" do
          get api_app_v1_latest_firmware_path(model: "pro", current: "0.4.0"), headers: bearer
          assert_response :unprocessable_entity
          assert_equal "invalid_model", response.parsed_body["error"]
          [ "0.4", "0.3.0-dev.1", "1.256.0", "v1.0.0" ].each do |current|
            get api_app_v1_latest_firmware_path(model: "lite", current:), headers: bearer
            assert_response :unprocessable_entity, current
            assert_equal "invalid_version", response.parsed_body["error"]
          end
          get api_app_v1_latest_firmware_path(model: "lite"), headers: bearer
          assert_response :bad_request
        end

        test "download links expire and cannot be forged" do
          publish_firmware!("0.5.0")
          get api_app_v1_latest_firmware_path(model: "lite", current: "0.4.0"), headers: bearer
          url = response.parsed_body["download_url"]

          get api_app_v1_firmware_image_path("not-a-token")
          assert_response :not_found
          travel FirmwareRelease::DOWNLOAD_TTL + 1.second do
            get url
            assert_response :not_found
          end
        end

        test "object storage images are served through a pre-signed URL" do
          release = publish_firmware!("0.5.0")
          image = release.image.download
          blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(image), filename: release.filename,
            content_type: "application/octet-stream", identify: false, service_name: "test_direct")
          release.image.attach(blob)

          get api_app_v1_latest_firmware_path(model: "lite", current: "0.4.0"), headers: bearer
          url = URI(response.parsed_body["download_url"])
          assert_equal "https", url.scheme
          assert_match %r{/flight-videos/#{blob.key}\z}, url.path
          assert_match "X-Amz-Signature=", url.query
          assert_match "X-Amz-Expires=#{FirmwareRelease::DOWNLOAD_TTL.to_i}", url.query
        end

        private

        def bearer(token = @token)
          { "Authorization" => "Bearer #{token}" }
        end
      end
    end
  end
end
