class ChecklistConfigurationsController < ApplicationController
  def show
    @version = ChecklistVersion.current
    @phase = params[:phase] == "new" ? { "key" => "new" } : @version.phase(params[:phase] || "phase_00")
    @item = @phase.fetch("items", []).find { |item| item["id"] == params[:item] }
    raise ActiveRecord::RecordNotFound if params[:item].present? && params[:item] != "new" && !@item
  end

  def update
    ChecklistVersion.transaction do
      # Serialize publication even when the baseline has no database row yet.
      ChecklistVersion.connection.execute("LOCK TABLE checklist_versions IN SHARE ROW EXCLUSIVE MODE")
      current = ChecklistVersion.current
      if params[:revision] != current.id.to_s
        return redirect_to checklist_configuration_path, alert: "Configuration changed. Review the latest version before saving."
      end

      version = ChecklistVersion.new(author: Current.user, phases: current.phases.deep_dup)
      attributes = params.permit(:name, :number, :title, :detail, :owner, :mode, :source, :position)
      key = version.revise!(params.require(:phase), attributes, item_id: params[:item], remove: params[:remove] == "1")
      key = nil if params[:remove] == "1" && !params[:item]
      redirect_to checklist_configuration_path(phase: key), status: :see_other, notice: "#{version.label} saved for new operations."
    end
  rescue ActiveRecord::RecordInvalid => error
    show
    flash.now[:alert] = error.record.errors.full_messages.to_sentence
    render :show, status: :unprocessable_entity
  end
end
