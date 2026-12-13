# Whoever is cited is shown with their photo, or their initials until they add one.
module PeopleHelper
  # Someone cited by name, with the account behind that name when there is one.
  Person = Data.define(:name, :account)

  def person_for(account, name = nil)
    Person.new(name.presence || account.full_name || account.email_address, account)
  end

  def campaign_person(operation, name, id: nil)
    @campaign_people ||= {}
    people = @campaign_people[operation.id] ||= FlightOperations::People.new(operation)
    Person.new(name, people.find(name, id:))
  end

  # Photo and name. The text beside the photo already names the person.
  def person_tag(person, text = person.name, prefix: nil)
    tag.span(class: "sillage-person") do
      safe_join([ prefix, person_avatar(person, small: true, labelled: false), tag.span(text) ].compact)
    end
  end

  # Photo alone, for summaries: the name shows on hover and is read aloud.
  def people_stack(people, limit: 5)
    people = people.uniq { |person| person.account || person.name.downcase }
    shown = people.size > limit ? people.first(limit - 1) : people
    rest = people.drop(shown.size)
    tag.span(class: "sillage-avatars") do
      safe_join([ *shown.map { |person| person_avatar(person, small: true) },
        (tag.span("+#{rest.size}", class: "sillage-avatar sillage-avatar--small is-unlinked", role: "img", title: rest.map(&:name).join(", "),
          aria: { label: rest.map(&:name).join(", ") }) if rest.any?) ].compact)
    end
  end

  def person_avatar(person, small: false, labelled: true)
    render "shared/user_avatar", user: person.account, name: person.name, small:, labelled:
  end

  # What the member search needs to draw the same avatar.
  def person_avatar_data(user)
    { initials: user.initials, tone: user.avatar_tone, photo: (attachment_path(user.avatar_attachment) if user.avatar_attachment) }
  end
end
