module Api
  module App
    module V1
      # Wing zeros set from a phone on the onboard Display, sent once the phone is online.
      class ImuZerosController < BaseController
        rescue_from Imu::DisplayZeros::Forbidden, ActiveRecord::RecordNotFound do
          render_error :forbidden, "forbidden", "This Display is not linked to you or to your campaign."
        end

        rescue_from Imu::DisplayZeros::Invalid do |error|
          render_error :unprocessable_entity, "invalid", error.message
        end

        def create
          display = EmbeddedController.find_by!(device_id: params.require(:device_id).to_s)
          results = Imu::DisplayZeros.new(display, current_user, measured_at:).call(modules)
          render json: { modules: results }, status: :created
        end

        private

        def measured_at
          Time.iso8601(params.require(:measured_at).to_s)
        rescue ArgumentError
          raise Imu::DisplayZeros::Invalid, "Invalid measurement time."
        end

        def modules
          values = params.require(:modules).as_json
          valid = values.is_a?(Hash) && values.values.all?(Hash)
          raise Imu::DisplayZeros::Invalid, "Invalid modules." unless valid

          values
        end
      end
    end
  end
end
