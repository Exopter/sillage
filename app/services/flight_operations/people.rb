module FlightOperations
  # The accounts behind the names cited in campaigns, loaded once with their photo.
  class People
    # A delegated signature reads "Signer pour Pilot": the signer comes first.
    DELEGATION = " pour ".freeze

    def self.signer(name)
      name.to_s.split(DELEGATION, 2).first.to_s.squish
    end

    # A list of campaigns names its crews and teams only, not who signed what.
    def initialize(operations, signatures: true)
      @operations = Array(operations)
      @signatures = signatures
    end

    # The recorded account wins: a name can change after it was signed.
    def find(name, id: nil)
      accounts[id] || by_name[self.class.signer(name).downcase]
    end

    def accounts
      @accounts ||= User.includes(:avatar_attachment).where(id: account_ids)
        .or(User.where("lower(concat_ws(' ', first_name, last_name)) IN (?)", unlinked_names)).index_by(&:id)
    end

    private

    def crew
      @crew ||= @operations.flat_map { |operation| operation.crew_members.to_a }
    end

    def account_ids
      signed = @signatures ? @operations.flat_map { |operation| [ operation.checks, operation.procedure_approvals, operation.wing_releases ] }.flat_map { |records| records.map(&:recorded_by_id) } : []
      (crew.map(&:user_id) + @operations.flat_map { |operation| operation.team.map(&:id) } + signed).compact.uniq
    end

    # Helicopter pilots and ground operators may have no account, or share their name with another one.
    def unlinked_names
      crew.reject(&:user_id).map { |member| member.name.downcase }.uniq
    end

    # A name shared by several accounts shows nobody's photo, unless the crew settles who is meant.
    def by_name
      @by_name ||= begin
        named = accounts.values.group_by { |account| account.full_name&.downcase }.filter_map { |name, matches| [ name, matches.first ] if name && matches.one? }.to_h
        named.merge(crew.filter_map { |member| [ member.name.downcase, accounts[member.user_id] ] if accounts[member.user_id] }.to_h)
      end
    end
  end
end
