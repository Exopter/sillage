class ChecklistConfigurationsController < ApplicationController
  before_action :require_editor, if: -> { action_name == "update" || params[:item].present? }

  def show
    @version = ChecklistVersion.current
    @phase = @version.phase(params[:phase] || "phase_00")
    return if params[:item].blank? || params[:item] == "new"

    @item = @phase["items"].find { |item| item["id"] == params[:item] && item["mode"] == "manual" }
    raise ActiveRecord::RecordNotFound unless @item
  end

  def update
    return head :forbidden if params[:source].present? || params[:mode].present? && params[:mode] != "manual"

    key = params.require(:phase)
    item_id = params.require(:item)
    ChecklistVersion.transaction do
      # Serialize publication even when the baseline has no database row yet.
      ChecklistVersion.connection.execute("LOCK TABLE checklist_versions IN SHARE ROW EXCLUSIVE MODE")
      current = ChecklistVersion.current
      if params[:revision] != current.id.to_s
        return head :conflict if request.format.json?

        return redirect_to checklist_configuration_path, alert: "Configuration changed. Review the latest version before saving."
      end

      version = ChecklistVersion.new(author: Current.user, phases: current.phases.deep_dup)
      if request.format.json?
        version.move!(key, item_id, params.require(:position))
        return render json: { revision: version.id, label: version.label }
      end

      attributes = params.permit(:title, :detail, :owner, :position, :note_prompt)
      version.revise!(key, attributes, item_id:, remove: params[:remove] == "1")
      redirect_to checklist_configuration_path(phase: key), status: :see_other, notice: "#{version.label} saved for new operations."
    end
  rescue ActiveRecord::RecordInvalid => error
    show
    flash.now[:alert] = error.record.errors.full_messages.to_sentence
    render :show, status: :unprocessable_entity
  end

  private

  def require_editor
    head :forbidden unless Current.user.admin?
  end
end
