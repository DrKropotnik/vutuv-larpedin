defmodule VutuvWeb.CV.JsonResumeThemeTest do
  use ExUnit.Case, async: true

  alias VutuvWeb.CV.JsonResumeTheme

  defp cv do
    %{
      name: "Ada Lovelace",
      headline: "Analytical engineer",
      email: "ada@example.com",
      phone: nil,
      profile_url: "https://example.com/ada",
      username: "ada",
      address_lines: ["London"],
      links: [],
      social_media: [],
      sections: [],
      skills: [%{name: "Maths"}],
      qualifications: [],
      languages: [%{name: "English", fluency: "Native"}],
      publications: [],
      work_groups: [
        {"employment",
         [%{title: "Engineer", organization: "Acme", description: nil, start: "1840", end: nil}]}
      ],
      educations: [],
      lie: :strip
    }
  end

  test "the professional theme renders the name and a section" do
    html = JsonResumeTheme.render(cv())

    assert html =~ "Ada Lovelace"
    assert html =~ "Experience"
    assert html =~ "Engineer"
    assert html =~ "Acme"
    assert html =~ "Maths"
  end

  test "user values are escaped" do
    cv = %{cv() | name: "<script>alert(1)</script>"}
    html = JsonResumeTheme.render(cv)

    refute html =~ "<script>"
    assert html =~ "&lt;script&gt;"
  end

  test "contact details are clickable mailto, tel and profile links" do
    cv = %{cv() | phone: "+49 (30) 123456"}
    html = JsonResumeTheme.render(cv)

    assert html =~ ~s(href="mailto:ada@example.com")
    assert html =~ ~s(href="tel:+4930123456")
    assert html =~ ~s(href="https://example.com/ada")
  end

  test "contact details honour the CV anti-scrape display modes" do
    encoded =
      cv()
      |> Map.put(:emails, [%{id: "e1", value: "ada@example.com", mode: "encoded"}])
      |> JsonResumeTheme.render()

    refute encoded =~ "ada@example.com"
    assert encoded =~ "&#97;&#100;&#97;"

    javascript =
      cv()
      |> Map.put(:phones, [%{id: "p1", value: "+49 (30) 123456", mode: "javascript"}])
      |> JsonResumeTheme.render()

    refute javascript =~ "+49 (30) 123456"
    assert javascript =~ ~s(class="cv-js-contact")
    assert javascript =~ "<script>"
  end

  test "education categories render as their own h2 sections" do
    cv =
      Map.put(cv(), :sections, [
        %{
          key: "university",
          heading: "Higher Education",
          source: :educations,
          entries: [
            %{
              title: "BSc, Computer Science",
              period: "1830 – 1835",
              faculty: "Faculty of Mathematics, Acme University",
              description: "Studied analytical engines"
            }
          ]
        },
        %{
          key: "school",
          heading: "School Education",
          source: :educations,
          entries: [
            %{
              title: "Abitur",
              period: "1826 – 1830",
              faculty: "Gymnasium",
              description: nil
            }
          ]
        }
      ])

    html = JsonResumeTheme.render(cv)

    assert html =~ ~s(<h2 class="section-title">Higher Education</h2>)
    assert html =~ ~s(<h2 class="section-title">School Education</h2>)
    refute html =~ ~s(<h2 class="section-title">Education</h2>)
    assert html =~ ~s(<span class="entry-title">BSc, Computer Science</span>)
    # The school now rides inside the faculty line ("Faculty, School"), so a long
    # institution still wraps on the whole page measure (the wrapping fix holds)
    # and there is no separate org line that would print the school twice.
    assert html =~
             ~s(<div class="entry-faculty">Faculty of Mathematics, Acme University</div>)

    assert html =~ ~s(<span class="entry-dates">1830 – 1835</span>)
    assert html =~ "Studied analytical engines"
    refute html =~ ~s(<div class="entry-org">Acme University</div>)
  end

  test "work categories render as their own h2 sections instead of a generic Experience wrapper" do
    cv =
      Map.put(cv(), :sections, [
        %{
          key: "internship",
          heading: "Internships",
          source: :work_experiences,
          entries: [
            %{
              title: "Werkstudent",
              organization: "Acme",
              period: "2020 – 2021",
              description: "Helped out"
            }
          ]
        },
        %{
          key: "volunteer",
          heading: "Volunteering",
          source: :work_experiences,
          entries: [
            %{
              title: "Mentor",
              organization: "Code Club",
              period: "2022",
              description: nil
            }
          ]
        }
      ])

    html = JsonResumeTheme.render(cv)

    assert html =~ ~s(<h2 class="section-title">Internships</h2>)
    assert html =~ ~s(<h2 class="section-title">Volunteering</h2>)
    refute html =~ ~s(<h2 class="section-title">Experience</h2>)
    assert html =~ "Werkstudent"
    assert html =~ "Mentor"
  end

  test "the entry timespan is its own right-hand grid column" do
    html = JsonResumeTheme.render(cv())

    assert html =~ "grid-template-columns: minmax(0, 1fr) max-content"
    assert html =~ "grid-column: 2"
  end

  test "work entries put the organization below the title only when chosen" do
    entry = %{
      title: "Engineer",
      organization: "Acme",
      role: "Engineer, Acme",
      period: "1840",
      description: nil
    }

    joined =
      Map.put(cv(), :sections, [
        %{
          key: "employment",
          heading: "Experience",
          source: :work_experiences,
          entries: [entry]
        }
      ])

    html = JsonResumeTheme.render(joined)
    assert html =~ ~s(<span class="entry-title">Engineer, Acme</span>)
    refute html =~ ~s(<div class="entry-org">Acme</div>)

    below =
      Map.put(joined, :sections, [
        %{
          key: "employment",
          heading: "Experience",
          source: :work_experiences,
          entries: [
            Map.merge(entry, %{role: "Engineer", workplace_below_title?: true})
          ]
        }
      ])

    html = JsonResumeTheme.render(below)
    assert html =~ ~s(<span class="entry-title">Engineer</span>)
    assert html =~ ~s(<div class="entry-org">Acme</div>)
  end

  test "the no-sections fallback honours the workplace-below-title layout" do
    base = Map.put(cv(), :sections, [])

    joined = JsonResumeTheme.render(base)
    assert joined =~ ~s(<span class="entry-title">Engineer, Acme</span>)
    refute joined =~ ~s(<div class="entry-org">Acme</div>)

    below = JsonResumeTheme.render(Map.put(base, :workplace_below_title?, true))
    assert below =~ ~s(<span class="entry-title">Engineer</span>)
    assert below =~ ~s(<div class="entry-org">Acme</div>)
  end

  test "the registry lists the bundled professional theme" do
    assert Enum.any?(JsonResumeTheme.themes(), &(&1.id == "professional"))
  end

  test "the organization and faculty sub-lines are bold like the title" do
    html = JsonResumeTheme.render(cv())

    # Batch-5: bold sub-lines on every CV surface — the professional theme's
    # org/faculty lines carry font-weight: 700 in the theme CSS.
    assert html =~ ~r/\.entry-org \{[^}]*font-weight: 700/
    assert html =~ ~r/\.entry-faculty \{[^}]*font-weight: 700/
  end
end
