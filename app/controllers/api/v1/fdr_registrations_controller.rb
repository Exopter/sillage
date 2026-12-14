module Api
  module V1
    class FdrRegistrationsController < ApplicationController
      def show
        resolution = FdrIdentity::Resolve.new(device_id).call
        response.headers["Cache-Control"] = "no-store, max-age=0"

        if resolution.recorder
          render json: registration_payload(resolution, created: false)
        else
          render json: { registered: false, device_id: device_id }
        end
      end

      def create
        recorder, created = find_or_register_recorder
        update_observed_identity(recorder)
        resolution = FdrIdentity::Resolve.new(recorder.device_id).call

        prevent_response_caching
        render json: registration_payload(resolution, created: created), status: created ? :created : :ok
      rescue ActiveRecord::RecordInvalid => error
        render json: { error: error.record.errors.full_messages.to_sentence }, status: :unprocessable_entity
      end

      def update
        recorder = EmbeddedController.find_by!(device_id: device_id)
        installation = recorder.fdr_board_installations.active.first
        return head :conflict unless installation

        installation.with_lock do
          expected = FdrIdentity::NameProvisioning.payload(recorder)
          return head :conflict unless installation.removed_at.nil? && expected && expected[:command] == params.require(:observed_identity)

          installation.update!(confirmed_name: installation.assembly.serial_number) unless installation.confirmed_name == installation.assembly.serial_number
        end
        head :no_content
      end

      private

      def device_id
        value = FdrIdentity::DeviceId.normalize(params.require(:device_id))
        raise ActionController::ParameterMissing, :device_id if value.blank?

        @device_id ||= value
      end

      def observed_identity
        params.permit(:model, :firmware, :mavlink_system_id, :mavlink_component_id)
      end

      def find_or_register_recorder
        recorder = EmbeddedController.find_by(device_id: device_id)
        return [ recorder, false ] if recorder

        recorder = EmbeddedController.create!(device_id: device_id)
        recorder.record_activity!("registered", source: "forge", actor: Current.user, details: { device_id: })
        [ recorder, true ]
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        recorder = EmbeddedController.find_by(device_id: device_id)
        raise unless recorder

        [ recorder, false ]
      end

      def update_observed_identity(recorder)
        recorder.device_model = observed_identity[:model] if observed_identity[:model].present?
        recorder.last_seen_firmware = observed_identity[:firmware] if observed_identity[:firmware].present?
        recorder.last_identified_at = Time.current
        recorder.mavlink_system_id ||= observed_identity[:mavlink_system_id].presence
        recorder.mavlink_component_id ||= observed_identity[:mavlink_component_id].presence
        recorder.save!
      end

      def registration_payload(resolution, created:)
        recorder = resolution.recorder
        installation = resolution.installation
        aircraft = resolution.aircraft

        {
          registered: true,
          created: created,
          recorder: recorder.recorder_identity.merge(
            id: recorder.id,
            assembly_id: recorder.assembly&.id,
            acquisition_allowed: Signal::RecorderAccess.allowed?(recorder) == true,
            # A distributed Seat changes mode only on a command signed with its key.
            flight_control: recorder.flight_command_key.present?,
            mode_control: recorder.initialized? && recorder.assembly&.fdr_component_type == "SEAT",
            internal_number: recorder.assembly&.internal_number,
            serial_number: recorder.assembly&.serial_number,
            functional_configuration: recorder.assembly&.functional_configuration,
            assembly_method: recorder.assembly&.assembly_method,
            identity_provisioning: FdrIdentity::NameProvisioning.payload(recorder),
            name: recorder.display_name,
            device_id: recorder.device_id,
            model: recorder.device_model,
            firmware: recorder.last_seen_firmware,
            connectivity_url: recorder.assembly ? connectivity_forge_fdr_path(recorder.forge_identifier) : forge_fdr_path(recorder),
            wifi_provisioning_url: api_v1_fdr_wifi_provisioning_path(recorder),
            initialization_url: api_v1_fdr_initialization_path(recorder),
            access_restoration_url: api_v1_fdr_access_restoration_path(recorder),
            initialization_confirmed: recorder.initialized?
          ),
          aircraft: aircraft && {
            id: aircraft.id,
            registration: aircraft.registration,
            name: aircraft.name,
            display_name: aircraft.display_name,
            installed_at: installation.installed_at.iso8601
          }
        }
      end

      def prevent_response_caching
        response.headers["Cache-Control"] = "no-store, max-age=0"
        response.headers["Pragma"] = "no-cache"
      end
    end
  end
end
