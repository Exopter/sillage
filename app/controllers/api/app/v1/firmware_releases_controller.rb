module Api
  module App
    module V1
      class FirmwareReleasesController < BaseController
        skip_before_action :authenticate_app_token, only: :download

        def latest
          model = params[:model]
          current = FirmwareCatalog.version(params[:current])
          unless FirmwareCatalog::MODELS.include?(model) && current
            return render_error :bad_request, "invalid_firmware_query", "Provide a supported model and firmware version."
          end
          release = FirmwareCatalog.new.latest(model, current)
          return head :no_content unless release

          ticket = verifier.generate([ model, release.fetch("sha256") ], purpose: :image, expires_in: 15.minutes)
          render json: release.merge(download_url: api_app_v1_firmware_image_url(token: ticket))
        rescue FirmwareCatalog::InvalidRelease
          render_error :service_unavailable, "invalid_release", "Firmware is temporarily unavailable."
        end

        def download
          claim = verifier.verified(params[:token].to_s, purpose: :image)
          return head :not_found unless claim.is_a?(Array) && claim.size == 2
          model, digest = claim
          if FirmwarePublication.exists?(model:) &&
              FirmwarePublication.find_by(model:, active: true)&.manifest&.fetch("sha256") != digest
            return head :gone
          end
          bytes = FirmwareCatalog.new.download(model, digest)
          return head :not_found unless bytes

          response.headers["Cache-Control"] = "private, no-store"
          response.headers["Accept-Ranges"] = "bytes"
          if (range = request.headers["Range"])
            match = /\Abytes=(\d+)-\z/.match(range)
            return head :range_not_satisfiable unless match && (offset = match[1].to_i) < bytes.bytesize
            response.headers["Content-Range"] = "bytes #{offset}-#{bytes.bytesize - 1}/#{bytes.bytesize}"
            return send_data bytes.byteslice(offset..), type: "application/octet-stream", status: :partial_content
          end
          send_data bytes, type: "application/octet-stream", filename: "firmware.bin", disposition: "attachment"
        end

        private

        def verifier
          Rails.application.message_verifier(:firmware_download)
        end
      end
    end
  end
end
