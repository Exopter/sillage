module Forge
  class FdrsController < BaseController
    include Pagination

    before_action :set_fdr, only: %i[show update parts files connectivity activity calibration]
    before_action :load_fdr_context, only: %i[show parts files connectivity activity calibration]

    def index
      @assemblies = Assembly.not_retired.connectable_fdrs.includes(:fdr_functional_configuration, :parent,
        active_fdr_board_installation: { embedded_controller: [ :signal_presence, :recorder_connections ] }).ordered
      @fdrs = EmbeddedController.includes(:part, :signal_presence, :recorder_connections, active_fdr_board_installation: :assembly).ordered.reject { |fdr| fdr.part&.state == "retired" || fdr.assembly&.serviceability_state == "retired" }
      @unassigned_fdrs = @fdrs.reject { |fdr| fdr.assembly || fdr.fdr_board_installations.exists? }
      live_fdrs = @fdrs.select { |fdr| fdr.assembly && fdr.signal_presence&.fresh? }
      @default_wifi_configuration_fdr = live_fdrs.one? ? live_fdrs.first : (@fdrs.one? ? @fdrs.first : nil)
      # Modules of one distributed system are read together; standalone recorders follow.
      @module_groups = @assemblies.group_by { |assembly| assembly.parent if assembly.parent&.fdr_system? }
        .sort_by { |system, _modules| system ? [ 0, system.serial_number ] : [ 1, "" ] }
    end

    def show
      if @fdr
        @update_report = @fdr.firmware_update
        model = @update_report["model"] || @fdr.last_seen_firmware.to_s.split("/").first&.tr("_", "-")
        if (revision = FirmwarePublication::REVISIONS[model])
          @firmware_model = model
          @published_firmware = FirmwarePublication.find_by(model:, revision:, active: true)
        end
      end
      load_setup_options
    end

    def update
      EmbeddedController.transaction do
        if @assembly
          incoming = EmbeddedController.find(params.require(:board_id))
          FdrIdentity::BindBoard.new(assembly: @assembly, controller: incoming, actor: Current.user,
            replace: params[:replace_board] == "1").call
        else
          @assembly = if params[:assembly_id].present?
            Assembly.find(params[:assembly_id])
          else
            Assembly.create!(assembly_type: "ExoFDR", fdr_functional_configuration_id: params.require(:configuration_id),
              assembly_method: params[:assembly_method], fdr_component_type: params[:fdr_component_type])
          end
          FdrIdentity::BindBoard.new(assembly: @assembly, controller: @fdr, actor: Current.user).call
        end
      end
      redirect_to forge_fdr_path(@assembly.serial_number), notice: "FDR identity saved. Its name will be applied when connected."
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      redirect_to forge_fdr_path(@assembly&.serial_number || @fdr.id), alert: error.message
    end

    def files
      @default_wifi_configuration_fdr = @fdr
    end

    def parts
      return redirect_to forge_fdr_path(@fdr) unless @assembly
      redirect_to forge_fdr_path(@assembly.serial_number, anchor: "components")
    end

    def calibration
      @checks = historical_records(ImuCheck, :created_at).includes(:user, :flight).recent.limit(25)
    end

    def connectivity
      return redirect_to forge_fdr_path(@assembly.serial_number) unless @fdr
      @wifi_profiles = @fdr.fdr_wifi_profiles.includes(:wifi_credential).ordered
      @known_wifi_credentials = WifiCredential.where.not(id: @wifi_profiles.map(&:wifi_credential_id)).ordered
      @preview_wifi = (Rails.env.local? || Rails.env.test?) && params[:preview] == "wifi"
    end

    def activity
      @activities = paginate(historical_records(DeviceActivity, :occurred_at).includes(actor: :avatar_attachment).recent)
    end

    private

    def set_fdr
      if params[:id].to_s.start_with?("EXOFDR-")
        @assembly = Assembly.not_retired.find_by(serial_number: params[:id]) ||
          Assembly.not_retired.find_by("legacy_identity ->> 'previous_serial_number' = :serial OR legacy_identity -> 'former_serial_numbers' ? :serial", serial: params[:id])
        raise ActiveRecord::RecordNotFound unless @assembly
        return redirect_to hangar_assembly_path(@assembly) if @assembly.fdr_system?
        @fdr = @assembly.embedded_controller
      else
        @fdr = EmbeddedController.find(params[:id])
        @assembly = @fdr.assembly
        raise ActiveRecord::RecordNotFound if @assembly&.serviceability_state == "retired" || @fdr.part&.state == "retired"
        # Existing numeric links render the same FDR; new links use its serial.
      end
    end

    def load_fdr_context
      @aircraft = @fdr&.aircraft
      @controller_part = @fdr&.part
    end

    def load_setup_options
      @available_boards = EmbeddedController.where.not(id: FdrBoardInstallation.active.select(:embedded_controller_id)).ordered
      @available_fdrs = Assembly.not_retired.connectable_fdrs.where.not(id: FdrBoardInstallation.active.select(:assembly_id)).ordered
      @functional_configurations = FdrFunctionalConfiguration.ordered
    end

    def historical_records(model, timestamp)
      return model.where(embedded_controller_id: @fdr.id) unless @assembly

      bindings = FdrBoardInstallation.arel_table
      records = model.arel_table
      period = bindings[:installed_at].lteq(records[timestamp])
        .and(bindings[:removed_at].eq(nil).or(bindings[:removed_at].gt(records[timestamp])))
      matching = bindings.project(Arel.sql("1")).where(
        bindings[:assembly_id].eq(@assembly.id)
          .and(bindings[:embedded_controller_id].eq(records[:embedded_controller_id]))
          .and(period)
      )
      model.where(matching.exists)
    end
  end
end
