module Core::UsersHelper
  def account_state(user)
    return "Disabled" if user.disabled?
    return "Invited" if user.invitation_pending?

    "Active"
  end

  def account_state_tag(state)
    tone = { "Active" => "is-ready", "Invited" => "is-caution", "Disabled" => "is-unknown" }.fetch(state)
    tag.span(tag.span + state, class: "status-dot #{tone}")
  end

  def account_two_factor(user)
    return "Not required" unless user.totp_required?

    user.totp_configured? ? "Enabled" : "Setup required"
  end

  def account_two_factor_tag(status)
    icon = { "Enabled" => "shield", "Setup required" => "triangle-alert" }[status]
    tag.span(class: "core-security", data: { status: status }) do
      icon ? sillage_icon(icon, size: 16) + status : status
    end
  end
end
