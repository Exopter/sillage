module Api
  module App
    module V1
      # Signed recorder firmware for app OTA updates. The image download takes
      # no app token: object storage serves a pre-signed URL, and the local disk
      # service is reached through a signed, expiring Sillage URL.
      class FirmwareReleasesController < BaseController
        skip_before_action :authenticate_app_token, only: :image

        def latest
          model = params.require(:model)
          return render_error(:unprocessable_entity, "invalid_model", "Unknown recorder model.") unless FirmwareRelease::MODELS.include?(model)

          current = FirmwareRelease.parse_version(params.require(:current))
          return render_error(:unprocessable_entity, "invalid_version", "current must be major.minor.patch.") unless current

          release = FirmwareRelease.latest_for(model)
          return head(:no_content) unless release&.newer_than?(current) && release.image.attached?

          render json: release_payload(release)
        end

        def image
          release = FirmwareRelease.find_signed(params[:token], purpose: :firmware_image)
          return head(:not_found) unless release&.image&.attached?

          send_data release.image.download, filename: release.filename, type: "application/octet-stream", disposition: "attachment"
        rescue ActiveStorage::FileNotFoundError
          head :not_found
        end

        private

        def release_payload(release)
          {
            version: release.version,
            size: release.byte_size,
            sha256: release.sha256,
            signature: release.signature,
            download_url: download_url(release),
            notes: release.notes,
            released_at: release.released_at.utc.iso8601
          }
        end

        def download_url(release)
          blob = release.image.blob
          if blob.service.respond_to?(:bucket)
            blob.url(expires_in: FirmwareRelease::DOWNLOAD_TTL, disposition: :attachment, filename: release.filename)
          else
            token = release.signed_id(expires_in: FirmwareRelease::DOWNLOAD_TTL, purpose: :firmware_image)
            api_app_v1_firmware_image_url(token)
          end
        end
      end
    end
  end
end
