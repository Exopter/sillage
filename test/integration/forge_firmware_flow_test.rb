require "test_helper"

class ForgeFirmwareFlowTest < ActionDispatch::IntegrationTest
  setup do
    @directory = Dir.mktmpdir
    @original_directory = Rails.configuration.x.firmware_directory
    Rails.configuration.x.firmware_directory = @directory
    @original_key = ENV["FDR_OTA_PUBLIC_KEY"]
    signing_key = OpenSSL::PKey.generate_key("ED25519")
    raw = signing_key.public_to_der.byteslice(-32, 32)
    ENV["FDR_OTA_PUBLIC_KEY"] = Base64.urlsafe_encode64(raw, padding: false)
    identity = "EXOFWID1" + [ "v2-seat" ].pack("a12") + [ 0, 2, 1, 0, 0, 0, 0, 0 ].pack("C*")
    hash = identity.each_byte.reduce(2166136261) { |h, b| ((h ^ b) * 16777619) & 0xffffffff }
    @image = raw + identity + [ hash ].pack("V")
    digest = Digest::SHA256.digest(@image)
    @manifest = { version: "0.2.1", notes: "Seat firmware", released_at: Time.current.iso8601, size: @image.bytesize,
      sha256: digest.unpack1("H*"), signature: Base64.urlsafe_encode64(signing_key.sign(nil, digest), padding: false) }.to_json
    @ecu = create_embedded_controller(device_id: "ECU-AABB00112233")
    @key = @ecu.ensure_fdr_auth_key!
  end

  teardown do
    ENV["FDR_OTA_PUBLIC_KEY"] = @original_key
    Rails.configuration.x.firmware_directory = @original_directory
    FileUtils.remove_entry(@directory)
  end

  test "publish, resume a signed download, confirm a reboot and suspend existing tickets" do
    sign_in_as_admin(users(:julien))
    get forge_firmware_index_path
    assert_response :success
    assert_select "form[action='#{forge_firmware_index_path}'] input[type=file]", count: 2
    publish
    assert_redirected_to forge_firmware_index_path
    release = FirmwarePublication.sole
    publish
    assert release.reload.active?
    check_in
    assert_response :accepted
    ticket = response.headers.fetch("X-FDR-OTA-Image")
    check_in(powered: false, transport: "wifi")
    assert_nil response.headers["X-FDR-OTA-Image"]
    check_in(transport: "wifi")
    assert response.headers["X-FDR-OTA-Image"]
    assert_equal "wifi", @ecu.reload.firmware_update.fetch("transport")
    assert_equal 104, [ response.headers.fetch("X-FDR-OTA-Begin") ].pack("H*").bytesize
    get ticket, headers: { "Range" => "bytes=17-" }
    assert_response :partial_content
    assert_equal @image.byteslice(17..), response.body.b
    check_in(state: "pending", version: "0.2.1", target: "0.2.1")
    assert_empty @ecu.device_activities.where(event_type: "firmware_confirmed")
    2.times { check_in(state: "confirmed", version: "0.2.1", target: "0.2.1") }
    assert_equal 1, @ecu.device_activities.where(event_type: "firmware_confirmed").count
    check_in(state: "rollback", target: "0.2.1")
    assert_nil response.headers["X-FDR-OTA-Image"]
    delete forge_firmware_path(release)
    get ticket
    assert_response :gone
    check_in
    assert_nil response.headers["X-FDR-OTA-Image"]
  end

  test "refuses an altered upload, the wrong model or revision, and a forged report" do
    sign_in_as_admin(users(:julien))
    publish(image: @image.reverse)
    assert_empty FirmwarePublication.all
    publish(model: "v2-display")
    assert_empty FirmwarePublication.all
    publish
    check_in(revision: "E1")
    assert_response :unprocessable_entity
    check_in(key: "wrong")
    assert_response :unauthorized
    assert_empty @ecu.reload.firmware_update
  end

  test "operators can inspect the catalog but only administrators publish" do
    users(:operator).update!(role: "operator")
    sign_in_as(users(:operator))
    get forge_firmware_index_path
    assert_response :success
    assert_select "form[action='#{forge_firmware_index_path}'] input[type=file]", count: 0
    publish
    assert_response :forbidden
  end

  private

  def publish(image: @image, model: "v2-seat")
    blob = Rack::Test::UploadedFile.new(StringIO.new(image), "application/octet-stream", true, original_filename: "application.bin")
    json = Rack::Test::UploadedFile.new(StringIO.new(@manifest), "application/json", true, original_filename: "release.json")
    post forge_firmware_index_path, params: { model:, image: blob, manifest: json }
  end

  def check_in(version: "0.2.0", state: "ready", target: "", revision: "E2", key: @key, powered: true, transport: "usb")
    body = { version: 1, device_id: @ecu.device_id, model: "v2-seat", firmware: version, sent_at: Time.current.to_i,
      ota: { state:, powered:, transport:, revision:, target: } }.to_json
    signature = OpenSSL::HMAC.hexdigest("SHA256", key, "exopter/fdr/sillage-heartbeat/v1\0".b + body)
    post api_v1_fdr_sillage_heartbeat_path, params: body, headers: { "Content-Type" => "application/json", "X-FDR-Signature" => signature }
  end
end
