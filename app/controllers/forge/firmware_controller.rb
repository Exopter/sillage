module Forge
  class FirmwareController < BaseController
    before_action only: %i[create destroy] do
      deny_role_access("Administrator access is required to publish firmware.") unless Current.user.admin?
    end

    def index
      @publications = FirmwarePublication.includes(:publisher).order(created_at: :desc)
    end

    def create
      manifest = params[:manifest]
      image = params[:image]
      raise FirmwareCatalog::InvalidRelease unless manifest.respond_to?(:read) && image.respond_to?(:read)
      FirmwarePublication.publish!(model: params[:model], manifest: manifest.read(16.kilobytes + 1),
        image: image.read(FirmwareCatalog::MAX_IMAGE_SIZE + 1), publisher: Current.user)
      redirect_to forge_firmware_index_path, notice: "Firmware published."
    rescue FirmwareCatalog::InvalidRelease
      redirect_to forge_firmware_index_path, alert: "Publication refused. Check the model, manifest, image and configured release public key."
    end

    def destroy
      FirmwarePublication.find(params[:id]).update!(active: false)
      redirect_to forge_firmware_index_path, notice: "Distribution suspended."
    end
  end
end
