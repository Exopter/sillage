class ChecklistConfigurationsController < ApplicationController
  before_action :require_editor, unless: -> { action_name == "show" && params[:item].blank? && params[:section].blank? && params[:version] != "draft" }
  around_action :with_draft, only: %i[update publish discard]

  def show
    load_version
    @layout = ChecklistLayout.new(@phase)
    return if params[:item].blank? && params[:section].blank?
    return redirect_to checklist_configuration_path(phase: @phase["key"]), alert: "Open a draft to edit checklist items." unless @editable
    if params[:section].present?
      @section = @layout.heading(params[:section]) unless params[:section] == "new"
      return
    end
    return if params[:item] == "new"

    @item = @phase["items"].find { |item| item["id"] == params[:item] && item["mode"] == "manual" }
    raise ActiveRecord::RecordNotFound unless @item
  end

  def publish
    @version.publish!(params[:number], Current.user)
    redirect_to checklist_configuration_path(phase: @phase["key"]), notice: "#{@version.label} published for new campaigns.", status: :see_other
  rescue ActiveRecord::RecordInvalid => error
    redirect_to draft_path, alert: error.record.errors.full_messages.to_sentence, status: :see_other
  end

  def discard
    @version.destroy!
    redirect_to checklist_configuration_path(phase: @phase["key"]), notice: "Draft discarded.", status: :see_other
  end

  def update
    return head :forbidden if params[:source].present? || params[:mode].present? && params[:mode] != "manual"

    first_edit = @version.new_record?
    key = @phase["key"]
    if params[:section].present?
      @version.revise_section!(key, params[:section], title: params[:title], position: params[:position].to_i,
        trigger: params.key?(:trigger_type) ? { type: params[:trigger_type], value: params[:trigger_value] } : nil, remove: params[:remove] == "1")
    elsif request.format.json?
      @version.move!(key, params.require(:item), params.require(:position), with_headings: params[:with_headings] == true)
      return render json: { revision: @version.revision, draft_url: (draft_path if first_edit && @version.persisted?) }
    else
      attributes = params.permit(:title, :detail, :owner, :position, :row_position, :note_prompt)
      @version.revise!(key, attributes, item_id: params.require(:item), remove: params[:remove] == "1")
    end
    return redirect_to checklist_configuration_path(phase: key), status: :see_other unless @version.persisted?

    redirect_to draft_path, status: :see_other, notice: "Draft saved."
  rescue ActiveRecord::RecordInvalid => error
    params[:version] = @version.persisted? ? "draft" : "latest"
    show
    flash.now[:alert] = error.record.errors.full_messages.to_sentence
    render :show, status: :unprocessable_entity
  end

  private

  def load_version
    @releases = ChecklistVersion.published.pluck(:id, :version_label)
    @releases << [ "baseline", FlightProcedures::CONTENT.fetch("checklistVersion") ]
    @draft = ChecklistVersion.drafts.first if Current.user.admin?
    @selection = params[:version].presence || "latest"
    @version = @selection == "draft" ? @draft : ChecklistVersion.release(@selection)
    raise ActiveRecord::RecordNotFound unless @version

    @editable = Current.user.admin? && (@version.draft? || (@selection == "latest" && !@draft))
    # A bookmark or a version switch may refer to a phase omitted from this release.
    key = params[:phase] || "phase_00"
    @phase = @version.phases.find { |phase| phase["key"] == key }
    if !@phase && action_name == "show" && params[:item].blank? && params[:section].blank? && ChecklistVersion.baseline.phases.any? { |phase| phase["key"] == key }
      @phase = @version.phases.first
    end
    raise ActiveRecord::RecordNotFound unless @phase
  end

  def with_draft
    ChecklistVersion.transaction do
      # Serialize the first edit too, when there is no draft row to lock yet.
      ChecklistVersion.connection.execute("LOCK TABLE checklist_versions IN SHARE ROW EXCLUSIVE MODE")
      current = ChecklistVersion.drafts.first || ChecklistVersion.current
      if current.revision == params[:revision] && (current.draft? || action_name == "update")
        @version = current.draft? ? current : ChecklistVersion.new(phases: current.phases.deep_dup, author: Current.user, base_label: current.label)
        @phase = @version.phase(params.require(:phase))
        yield
      elsif request.format.json?
        head :conflict
      else
        redirect_to checklist_configuration_path, alert: "The draft changed. Review it before saving.", status: :see_other
      end
    end
  end

  def draft_path
    checklist_configuration_path(phase: params[:phase], version: "draft")
  end

  def require_editor
    head :forbidden unless Current.user.admin?
  end
end
