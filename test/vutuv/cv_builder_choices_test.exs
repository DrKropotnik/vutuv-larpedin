defmodule Vutuv.CvBuilderChoicesTest do
  @moduledoc """
  The CV builder's saved choices beyond include/exclude (todo #14/#15): which
  contact row each kind exports, season-style dates, and the order of whole
  sections. `VutuvWeb.CV.build/2` reads the pointers; `Vutuv.CvSelection`
  writes them on the builder's explicit save.
  """
  use Vutuv.DataCase

  alias Vutuv.Accounts.User
  alias Vutuv.CvSelection
  alias Vutuv.Repo
  alias VutuvWeb.CV

  defp set_user!(user, attrs), do: Repo.update!(Ecto.Changeset.change(user, attrs))

  defp work(user, title, kind, start_month, start_year, end_month, end_year) do
    insert(:work_experience,
      user: user,
      title: title,
      organization: "#{title} Org",
      kind: kind,
      start_month: start_month,
      start_year: start_year,
      end_month: end_month,
      end_year: end_year
    )
  end

  describe "primary contacts" do
    test "the saved email/phone/address pointers choose the exported contact" do
      user = insert(:user)

      first_email = insert(:email, user: user, value: "first@example.com")
      second_email = insert(:email, user: user, value: "second@example.com")
      _first_phone = insert(:phone_number, user: user, value: "+49 30 111111")
      second_phone = insert(:phone_number, user: user, value: "+49 30 222222")
      _first_address = insert(:address, user: user, city: "Berlin")
      second_address = insert(:address, user: user, city: "Lisbon")

      user =
        set_user!(user, %{
          cv_primary_email_id: second_email.id,
          cv_primary_phone_id: second_phone.id,
          cv_primary_address_id: second_address.id
        })

      cv = CV.build(Repo.preload(user, [:emails, :phone_numbers, :addresses]))

      assert cv.email == "second@example.com"
      assert cv.phone == "+49 (30) 222222"
      assert cv.address_lines == ["Lisbon"]
      # HTML still carries every visible contact; the pointer only chooses the
      # single-value line and the first HTML entry.
      assert length(cv.emails) == 2
      assert hd(cv.emails).id == first_email.id
    end

    test "a pointer to a contact hidden for the viewer falls back to the first visible one" do
      user = insert(:user)

      _first = insert(:email, user: user, value: "first@example.com")

      hidden =
        insert(:email, user: user, value: "hidden@example.com", cv_anonymous_display: "hidden")

      user = set_user!(user, %{cv_primary_email_id: hidden.id})
      cv = CV.build(Repo.preload(user, :emails))

      assert cv.email == "first@example.com"
      refute Enum.any?(cv.emails, &(&1.value == "hidden@example.com"))
    end

    test "a foreign pointer is ignored" do
      user = insert(:user)
      insert(:email, user: user, value: "first@example.com")
      other = insert(:user)
      foreign = insert(:email, user: other, value: "foreign@example.com")

      user = set_user!(user, %{cv_primary_email_id: foreign.id})

      assert CV.build(Repo.preload(user, :emails)).email == "first@example.com"
    end

    test "an explicit multi-contact selection replaces the automatic list" do
      user = insert(:user)
      first_email = insert(:email, user: user, value: "first@example.com")
      second_email = insert(:email, user: user, value: "second@example.com")
      first_phone = insert(:phone_number, user: user, value: "+49 30 111111")
      second_phone = insert(:phone_number, user: user, value: "+49 30 222222")
      _first_address = insert(:address, user: user, city: "Berlin")
      second_address = insert(:address, user: user, city: "Lisbon")

      user =
        set_user!(user, %{
          cv_email_ids: [second_email.id],
          cv_phone_ids: [first_phone.id, second_phone.id],
          cv_address_ids: [second_address.id]
        })

      cv = CV.build(Repo.preload(user, [:emails, :phone_numbers, :addresses]))

      assert Enum.map(cv.emails, & &1.value) == ["second@example.com"]
      assert cv.email == "second@example.com"
      assert length(cv.phones) == 2
      assert Enum.map(cv.addresses, & &1.lines) == [["Lisbon"]]
      assert cv.address_lines == ["Lisbon"]
      assert first_email.id != hd(cv.emails).id
    end

    test "an explicit empty selection exports no contact of that kind" do
      user = insert(:user)
      insert(:email, user: user, value: "first@example.com")
      insert(:phone_number, user: user, value: "+49 30 111111")
      insert(:address, user: user, city: "Berlin")

      user = set_user!(user, %{cv_email_ids: [], cv_phone_ids: [], cv_address_ids: []})
      cv = CV.build(Repo.preload(user, [:emails, :phone_numbers, :addresses]))

      assert cv.emails == []
      assert cv.phones == []
      assert cv.addresses == []
      assert cv.email == nil
      assert cv.phone == nil
      assert cv.address_lines == []
    end
  end

  describe "workplace below title" do
    test "defaults to the comma-joined role line and can be staged per build" do
      user = insert(:user)
      work(user, "Developer", "employment", 1, 2020, nil, nil)

      default = CV.build(user)
      [entry] = hd(default.sections).entries
      assert default.workplace_below_title? == false
      assert entry.role == "Developer, Developer Org"
      refute entry.workplace_below_title?

      below = CV.build(user, workplace_below_title: true)
      [entry] = hd(below.sections).entries
      assert below.workplace_below_title? == true
      assert entry.role == "Developer"
      assert entry.organization == "Developer Org"
      assert entry.workplace_below_title?
    end

    test "reads the persisted setting and an explicit opt overrides it" do
      user = insert(:user)
      work(user, "Developer", "employment", 1, 2020, nil, nil)
      user = set_user!(user, %{cv_workplace_below_title?: true})

      [entry] = hd(CV.build(user).sections).entries
      assert entry.role == "Developer"
      assert entry.workplace_below_title?

      [entry] = hd(CV.build(user, workplace_below_title: false).sections).entries
      assert entry.role == "Developer, Developer Org"
      refute entry.workplace_below_title?
    end

    test "an entry without an organization keeps the title-only line" do
      user = insert(:user)

      insert(:work_experience,
        user: user,
        title: "Independent Consultant",
        organization: nil,
        kind: "employment",
        start_year: 2020
      )

      [entry] = hd(CV.build(user, workplace_below_title: true).sections).entries
      assert entry.role == "Independent Consultant"
      refute entry.workplace_below_title?
    end
  end

  describe "education entries" do
    test "multiple degrees in one field stay a single line above the faculty line" do
      user = insert(:user)

      insert(:education,
        user: user,
        degree: "B.Sc., M.Sc.",
        field_of_study: "Computer Science",
        school: "Universität Bremen",
        faculty: "Faculty of Mathematics"
      )

      cv = CV.build(user)
      [section] = cv.sections
      assert [entry] = section.entries
      assert entry.role == "B.Sc., M.Sc., Computer Science"
      assert entry.faculty == "Faculty of Mathematics, Universität Bremen"
    end
  end

  describe "season dates" do
    test "period: :seasons writes meteorological seasons instead of month ranges" do
      user = insert(:user)
      work(user, "Spring job", "employment", 3, 2018, 8, 2020)

      months = CV.build(user)
      seasons = CV.build(user, period: :seasons)

      assert hd(months.sections) |> Map.fetch!(:entries) |> hd() |> Map.fetch!(:period) ==
               "3/2018 - 8/2020"

      assert hd(seasons.sections) |> Map.fetch!(:entries) |> hd() |> Map.fetch!(:period) ==
               "Spring 2018 - Summer 2020"
    end

    test "an open end stays Present and a year-only endpoint stays a year" do
      user = insert(:user)
      work(user, "Open job", "employment", 12, 2019, nil, nil)
      work(user, "Year job", "internship", nil, 2015, nil, 2017)

      periods =
        user
        |> CV.build(period: :seasons)
        |> Map.fetch!(:sections)
        |> Enum.flat_map(& &1.entries)
        |> Enum.map(& &1.period)
        |> Enum.sort()

      assert "Winter 2019 - Present" in periods
      assert "2015 - 2017" in periods
    end

    test "identical season endpoints collapse to one" do
      user = insert(:user)
      work(user, "Same season", "employment", 1, 2026, 1, 2026)
      work(user, "Different seasons", "internship", 3, 2026, 8, 2026)

      periods =
        user
        |> CV.build(period: :seasons)
        |> Map.fetch!(:sections)
        |> Enum.flat_map(& &1.entries)
        |> Enum.map(& &1.period)
        |> Enum.sort()

      assert "Winter 2026" in periods
      assert "Spring 2026 - Summer 2026" in periods
    end

    test "a per-entry override wins over the CV-wide choice" do
      user = insert(:user)
      seasons = work(user, "Seasons", "employment", 3, 2018, 8, 2020)
      months = work(user, "Months", "internship", 3, 2018, 8, 2020)

      seasons = Repo.update!(Ecto.Changeset.change(seasons, %{cv_period_mode: "seasons"}))
      months = Repo.update!(Ecto.Changeset.change(months, %{cv_period_mode: "months"}))

      periods =
        user
        |> CV.build(period: :months)
        |> Map.fetch!(:sections)
        |> Enum.flat_map(& &1.entries)
        |> Enum.map(& &1.period)
        |> Enum.sort()

      assert "Spring 2018 - Summer 2020" in periods
      assert "3/2018 - 8/2020" in periods

      staged =
        CV.build(user,
          period: :months,
          entry_periods: %{seasons.id => "months", months.id => "seasons"}
        )
        |> Map.fetch!(:sections)
        |> Enum.flat_map(& &1.entries)
        |> Enum.map(& &1.period)
        |> Enum.sort()

      assert "3/2018 - 8/2020" in staged
      assert "Spring 2018 - Summer 2020" in staged
    end

    test "the CV-wide choice is persisted and a per-entry choice still wins" do
      user = insert(:user)
      pinned = work(user, "Pinned", "employment", 3, 2018, 8, 2020)
      _default = work(user, "Default", "internship", 3, 2018, 8, 2020)

      user =
        user
        |> Ecto.Changeset.change(%{cv_period_mode: "seasons"})
        |> Repo.update!()

      pinned =
        pinned
        |> Ecto.Changeset.change(%{cv_period_mode: "months"})
        |> Repo.update!()

      periods =
        user
        |> CV.build()
        |> Map.fetch!(:sections)
        |> Enum.flat_map(& &1.entries)
        |> Enum.map(& &1.period)
        |> Enum.sort()

      assert "Spring 2018 - Summer 2020" in periods
      assert "3/2018 - 8/2020" in periods
      assert pinned.cv_period_mode == "months"
    end
  end

  describe "section order" do
    test "the saved order moves whole sections across scopes" do
      user = insert(:user)
      work(user, "Developer", "employment", 1, 2020, nil, nil)
      work(user, "Intern", "internship", 1, 2018, nil, nil)
      user = set_user!(user, %{cv_section_order: ["internship", "employment"]})
      cv = CV.build(user)

      assert Enum.map(cv.sections, & &1.key) == ["internship", "employment"]
    end

    test "unknown keys are ignored and unlisted sections keep their relative order" do
      user = insert(:user)
      work(user, "Developer", "employment", 1, 2020, nil, nil)
      work(user, "Intern", "internship", 1, 2018, nil, nil)
      work(user, "Volunteer", "volunteer", 1, 2016, nil, nil)
      user = set_user!(user, %{cv_section_order: ["volunteer", "deleted-category"]})
      cv = CV.build(user)

      assert Enum.map(cv.sections, & &1.key) == ["volunteer", "employment", "internship"]
    end
  end

  describe "persist/4" do
    test "saves the chosen contacts and the section order" do
      user = insert(:user)
      email = insert(:email, user: user, value: "chosen@example.com")
      work(user, "Developer", "employment", 1, 2020, nil, nil)
      work(user, "Intern", "internship", 1, 2018, nil, nil)
      cv = CV.build(user)

      assert {:ok, _user} =
               CvSelection.persist(user, cv, MapSet.new(),
                 primary_contacts: %{"email" => email.id},
                 section_order: ["internship", "employment"]
               )

      reloaded = Repo.get!(User, user.id)
      assert reloaded.cv_primary_email_id == email.id
      assert reloaded.cv_section_order == ["internship", "employment"]
    end

    test "a foreign contact id is ignored rather than failing the save" do
      user = insert(:user)
      other = insert(:user)
      foreign = insert(:email, user: other, value: "foreign@example.com")
      cv = CV.build(user)

      assert {:ok, _user} =
               CvSelection.persist(user, cv, MapSet.new(),
                 primary_contacts: %{"email" => foreign.id}
               )

      assert Repo.get!(User, user.id).cv_primary_email_id == nil
    end

    test "an order matching the current sections writes nothing" do
      user = insert(:user)
      work(user, "Developer", "employment", 1, 2020, nil, nil)
      cv = CV.build(user)

      assert {:ok, _user} =
               CvSelection.persist(user, cv, MapSet.new(),
                 section_order: Enum.map(cv.sections, & &1.key)
               )

      assert Repo.get!(User, user.id).cv_section_order == nil
    end

    test "saves multi-contact selections and per-entry date modes" do
      user = insert(:user)
      first_email = insert(:email, user: user, value: "first@example.com")
      second_email = insert(:email, user: user, value: "second@example.com")
      job = work(user, "Developer", "employment", 1, 2020, nil, nil)
      cv = CV.build(user)

      assert {:ok, _user} =
               CvSelection.persist(user, cv, MapSet.new(),
                 contact_selections: %{
                   "email" => [second_email.id, first_email.id, first_email.id]
                 },
                 entry_periods: %{job.id => "seasons"}
               )

      reloaded = Repo.get!(User, user.id)
      assert reloaded.cv_email_ids == [second_email.id, first_email.id]
      assert reloaded.cv_primary_email_id == second_email.id

      assert Repo.get!(Vutuv.Profiles.WorkExperience, job.id).cv_period_mode == "seasons"
    end

    test "per-entry date modes can be cleared again" do
      user = insert(:user)
      job = work(user, "Developer", "employment", 1, 2020, nil, nil)
      Repo.update!(Ecto.Changeset.change(job, %{cv_period_mode: "seasons"}))
      cv = CV.build(user)

      assert {:ok, _user} =
               CvSelection.persist(user, cv, MapSet.new(), entry_periods: %{job.id => nil})

      assert Repo.get!(Vutuv.Profiles.WorkExperience, job.id).cv_period_mode == nil
    end

    test "saves the CV-wide date-display default" do
      user = insert(:user)
      work(user, "Developer", "employment", 1, 2020, nil, nil)
      cv = CV.build(user)

      assert {:ok, _user} =
               CvSelection.persist(user, cv, MapSet.new(), period_mode: :seasons)

      assert Repo.get!(User, user.id).cv_period_mode == "seasons"
    end

    test "saves the workplace-below-title choice only when explicitly given" do
      user = insert(:user)
      work(user, "Developer", "employment", 1, 2020, nil, nil)
      cv = CV.build(user)

      assert {:ok, _user} =
               CvSelection.persist(user, cv, MapSet.new(), workplace_below_title: true)

      assert Repo.get!(User, user.id).cv_workplace_below_title? == true

      assert {:ok, _user} = CvSelection.persist(user, cv, MapSet.new())
      assert Repo.get!(User, user.id).cv_workplace_below_title? == true

      assert {:ok, _user} =
               CvSelection.persist(user, cv, MapSet.new(), workplace_below_title: false)

      assert Repo.get!(User, user.id).cv_workplace_below_title? == false
    end
  end
end
