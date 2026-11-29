require "test_helper"
require_relative "../../support/firmware_release_files"

class Core::FirmwareReleasesControllerTest < ActionDispatch::IntegrationTest
  include FirmwareReleaseFiles

  test "non-admins cannot list, publish or withdraw firmware" do
    release = publish_firmware!("0.5.0")
    sign_in_as users(:operator)
    get core_firmware_releases_path
    assert_response :forbidden
    assert_no_difference "FirmwareRelease.count" do
      post core_firmware_releases_path, params: publication("0.6.0")
    end
    assert_response :forbidden
    delete core_firmware_release_path(release)
    assert FirmwareRelease.exists?(release.id)
  end

  test "an admin publishes a signed release that the app then offers" do
    sign_in_as users(:julien)
    get core_firmware_releases_path
    assert_response :success
    assert_match "No firmware is published", response.body
    get new_core_firmware_release_path
    assert_select "form[enctype='multipart/form-data'] input[type=file][name='firmware_release[image]']"
    assert_select "input[type=file][name='firmware_release[manifest]']"

    image = firmware_image("0.5.0", size: 70_000)
    assert_difference "FirmwareRelease.count", 1 do
      post core_firmware_releases_path, params: publication("0.5.0", image:, notes: "  Faster offload.  ")
    end
    assert_redirected_to core_firmware_releases_path
    release = FirmwareRelease.last
    assert_equal [ "lite", "0.5.0", 70_000, "Faster offload.", users(:julien) ],
      [ release.model, release.version, release.byte_size, release.notes, release.published_by ]
    assert_equal image, release.image.download
    assert_equal "exofdr-lite-0.5.0.bin", release.image.filename.to_s

    follow_redirect!
    assert_select "##{ActionView::RecordIdentifier.dom_id(release)}", text: /0\.5\.0.*Offered/m

    token = AppToken.issue!(user: users(:operator)).token
    get api_app_v1_latest_firmware_path(model: "lite", current: "0.4.0"), headers: { "Authorization" => "Bearer #{token}" }
    assert_equal "0.5.0", response.parsed_body["version"]
  end

  test "an image that does not match its signing record is refused" do
    sign_in_as users(:julien)
    image = firmware_image("0.5.0")
    refusals = {
      "is 4096 bytes, release.json declares 4097" => publication("0.5.0", image:, manifest: firmware_manifest(image, size: 4_097)),
      "SHA-256 differs" => publication("0.5.0", image:, manifest: firmware_manifest(firmware_image("0.5.1"), version: "0.5.0")),
      "Ed25519 signature" => publication("0.5.0", image:, manifest: firmware_manifest(image, signature: "c2lnbmF0dXJl")),
      "major.minor.patch" => publication("0.5.0", image:, manifest: firmware_manifest(image, version: "0.5.0-dev.1")),
      "not valid JSON" => publication("0.5.0", image:, manifest: "{"),
      "missing signature" => publication("0.5.0", image:, manifest: JSON.parse(firmware_manifest(image)).except("signature").to_json),
      "release.json is required" => publication("0.5.0", image:, manifest: ""),
      "Image is required" => publication("0.5.0", image: nil),
      "less than or equal to" => publication("4.0.0", image: firmware_image("4.0.0", size: FirmwareRelease::MAX_BYTE_SIZE + 1))
    }
    refusals.each do |message, params|
      assert_no_difference [ "FirmwareRelease.count", "ActiveStorage::Blob.count" ] do
        post core_firmware_releases_path, params:
      end
      assert_response :unprocessable_entity, message
      assert_match message, CGI.unescapeHTML(response.body), message
    end
  end

  test "a published version cannot be replaced" do
    publish_firmware!("0.5.0")
    sign_in_as users(:julien)
    assert_no_difference "FirmwareRelease.count" do
      post core_firmware_releases_path, params: publication("0.5.0", image: firmware_image("0.5.0", size: 5_000))
    end
    assert_response :unprocessable_entity
    assert_match "Lite firmware 0.5.0 is already published", response.body
  end

  test "an admin withdraws a release" do
    release = publish_firmware!("0.5.0")
    sign_in_as users(:julien)
    delete core_firmware_release_path(release)
    assert_redirected_to core_firmware_releases_path
    assert_not FirmwareRelease.exists?(release.id)
  end

  private

  def publication(version, image: firmware_image(version), manifest: image && firmware_manifest(image, version:), notes: "")
    fields = { model: "lite", notes: }
    fields[:image] = firmware_upload(image, "v2_lite.ino.bin", "application/octet-stream") if image
    fields[:manifest] = firmware_upload(manifest, "release.json", "application/json") if manifest
    { firmware_release: fields }
  end
end
