module Core
  # Publishes recorder firmware signed by tools/sign_firmware.py. A release is
  # offered to the mobile app as soon as it is published.
  class FirmwareReleasesController < BaseController
    def index
      @releases = FirmwareRelease.includes(:published_by).with_attached_image.order(:model).newest_first
    end

    def new
      @release = FirmwareRelease.new(model: FirmwareRelease::MODELS.first)
    end

    def create
      fields = params.require(:firmware_release).permit(:model, :manifest, :image, :notes)
      @release = FirmwareRelease.from_manifest(manifest: fields[:manifest], image: fields[:image], model: fields[:model],
        notes: fields[:notes], published_by: Current.user)
      if @release.publish
        redirect_to core_firmware_releases_path, notice: "Firmware #{@release.version} published for #{@release.model.titleize}."
      else
        flash.now[:alert] = @release.errors.full_messages.to_sentence
        render :new, status: :unprocessable_entity
      end
    end

    def destroy
      release = FirmwareRelease.find(params[:id])
      release.destroy!
      redirect_to core_firmware_releases_path, notice: "Firmware #{release.version} withdrawn. The app no longer offers it.", status: :see_other
    end
  end
end
