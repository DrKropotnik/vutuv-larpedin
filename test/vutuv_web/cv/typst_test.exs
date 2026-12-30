defmodule VutuvWeb.CV.TypstTest do
  use ExUnit.Case, async: true

  alias VutuvWeb.CV.Typst

  defp cv(overrides \\ %{}) do
    Map.merge(
      %{
        name: "Erika Beispiel",
        headline: nil,
        email: nil,
        phone: nil,
        profile_url: nil,
        address_lines: [],
        birthdate: nil,
        # The compact density preserves the tight spacing the layout pins
        # document; the standard default is covered separately below.
        density: :compact,
        sections: [
          %{
            heading: "Experience",
            source: :work_experiences,
            entries: [
              %{
                role: "Engineer",
                period: "2020 - 2021",
                description: nil
              }
            ]
          }
        ],
        skills: [],
        qualifications: [],
        languages: [],
        publications: [],
        links: [],
        social_media: [],
        lie: :strip
      },
      overrides
    )
  end

  describe "escape/1" do
    test "escapes Typst markup syntax, content-block brackets and quotes" do
      assert Typst.escape("\\ # $ * _ ` < > @ = + - / ~ ^ [ ] \" '") ==
               ~S|\\ \# \$ \* \_ \` \< \> \@ \= \+ \- \/ \~ \^ \[ \] \" \'|
    end

    test "leaves ordinary text and non-ASCII letters untouched" do
      assert Typst.escape("Erika Beispiel, Université de Montréal – 25 %") ==
               "Erika Beispiel, Université de Montréal – 25 %"
    end
  end

  describe "render/1" do
    test "sets the PDF document metadata with Typst string literals" do
      source = Typst.render(cv())

      assert source =~ ~S|#set document(|
      assert source =~ ~S|title: "CV: Erika Beispiel"|
      assert source =~ ~S|author: "Erika Beispiel"|

      escaped = Typst.render(cv(%{name: ~s|Erika "E" \\ Beispiel|}))
      assert escaped =~ ~S|title: "CV: Erika \"E\" \\ Beispiel"|
    end

    test "uses real Typst headings, a rule and a justified masthead only" do
      source = Typst.render(cv())

      assert source =~ "#set page(paper: \"a4\", margin: 22mm)"
      assert source =~ "#set par(justify: false"
      assert source =~ "#show heading.where(level: 1)"
      assert source =~ "#line(length: 100%, stroke: 0.4pt)"
      assert source =~ "= Experience"
      assert source =~ "#block(width: 100%)[\n  #set par(justify: true)"
      assert source =~ "#set text(hyphenate: true)"
      # Only the masthead turns justification on.
      assert length(String.split(source, "#set par(justify: true)")) == 2
    end

    test "sizes the entry headings at body size and keeps the rule tight" do
      source = Typst.render(cv())

      # Batch-5 finding B: the level-2 heading show rule must reset the size
      # to the body size (Typst's default 1.2em made every role ~13.2pt),
      # and the rule's own block spacing must be zeroed so the gap under a
      # section heading matches the LaTeX engine instead of adding a stray
      # blank line.
      assert source =~ "#show heading.where(level: 2): it => block(above: 0pt, below: 0pt)["
      assert source =~ ~S|  #set text(size: 11pt, weight: "bold")|
      assert source =~ "#show line: set block(above: 0pt, below: 0pt)"
      assert source =~ "block(above: 10pt, below: 6pt, width: 100%)"
      assert source =~ "#v(6pt)"
    end

    test "renders the raw-code mono font that exists on the build box" do
      source = Typst.render(cv())

      # Batch-5 finding B: "New Computer Modern Mono" is not installed —
      # the show rule silently fell back with a warning.
      assert source =~ ~S|#show raw: set text(font: "DejaVu Sans Mono")|
      refute source =~ "New Computer Modern Mono"
    end

    test "keeps the contact and address masthead lines at body size" do
      source =
        Typst.render(
          cv(%{email: "erika@example.com", address_lines: ["Musterstraße 1", "10115 Berlin"]})
        )

      # Batch-5 finding C (git archaeology): the contact/address lines were
      # body size before the fork shrank them; the 10pt wrapper is gone.
      assert source =~ ~S|#align(center)[#link("mailto:erika@example.com")[erika\@example.com]]|
      assert source =~ ~S|#align(center)[Musterstraße 1, 10115 Berlin]|
      refute source =~ ~S|#align(center)[#text(size: 10pt)[#link]|
    end

    test "uses bold role headings, a right-aligned grid date and a bold faculty" do
      sections = [
        %{
          heading: "Education",
          source: :educations,
          entries: [
            %{
              role: "BSc, Informatik",
              period: "2014 - 2018",
              faculty: "Faculty 0",
              description: nil
            }
          ]
        }
      ]

      source = Typst.render(cv(%{sections: sections}))

      assert source =~ "#grid(columns: (1fr, auto), column-gutter: 16pt,"
      assert source =~ ~S|#heading(level: 2)[BSc, Informatik]|
      assert source =~ "#text(size: 10pt)[2014 – 2018]"
      refute source =~ ~S|rgb("#64748b")|
      # Batch-5: the faculty line is bold like the role title, not plain.
      assert source =~ ~s|\n#text(weight: "bold")[Faculty 0]|
    end

    test "escapes user text and keeps link targets in Typst string literals" do
      sections = [
        %{
          heading: "R&D",
          entries: [
            %{
              role: "Lead [Platform] #1",
              period: nil,
              description: "- Fixed *bugs* [fast]\n\nSecond paragraph"
            }
          ]
        }
      ]

      source =
        Typst.render(
          cv(%{
            sections: sections,
            email: "erika@example.com",
            profile_url: "https://example.com/erika?a=1&b=2"
          })
        )

      assert source =~ "= R&D"
      assert source =~ ~S|Lead \[Platform\] \#1|
      # MarkdownBlocks flattens the description's inline markers before the
      # block renderers see them — the LaTeX engine strips them the same way
      # (issue #920), so the Typst list carries the plain words.
      assert source =~ ~S|Fixed bugs \[fast\]|
      assert source =~ "Second paragraph"
      assert source =~ ~S|#link("mailto:erika@example.com")[erika\@example.com]|

      assert source =~
               ~S|#link("https://example.com/erika?a=1&b=2")[https:\/\/example.com\/erika?a\=1&b\=2]|

      refute source =~ "\\cvsection"
    end

    test "puts the organization below the title when workplace-below-title is set" do
      sections = [
        %{
          heading: "Experience",
          source: :work_experiences,
          entries: [
            %{
              role: "Engineer",
              organization: "Acme",
              workplace_below_title?: true,
              period: nil,
              description: nil
            }
          ]
        }
      ]

      source = Typst.render(cv(%{sections: sections}))

      # Batch-6: the role heading carries the organization as a *hidden* comma
      # label, so the PDF outline reads "Engineer, Acme" while the printed
      # role line shows only "Engineer"; the organization is printed bold on
      # its own line below, never comma-joined into the visible role.
      assert source =~ ~s|#heading(level: 2)[Engineer#hide[, Acme]]|
      assert source =~ ~s|#text(weight: "bold")[Acme]|
      refute source =~ ~s|#heading(level: 2)[Engineer, Acme]|
    end

    test "does not bookmark custom-section entries" do
      sections = [
        %{
          heading: "Interests",
          source: :custom_section_entries,
          entries: [%{role: "Choir", organization: nil, period: nil, description: nil}]
        }
      ]

      source = Typst.render(cv(%{sections: sections}))

      # Only the organization/school sections (work, education) are PDF outline
      # bookmarks; a custom-section entry's role is a plain bold line, not a
      # level-2 heading.
      assert source =~ ~s|#text(weight: "bold")[Choir]|
      refute source =~ "#heading(level: 2)[Choir]"
    end

    test "justifies and hyphenates the description text" do
      sections = [
        %{
          heading: "Experience",
          source: :work_experiences,
          entries: [%{role: "Engineer", period: nil, description: "Built things fast."}]
        }
      ]

      source = Typst.render(cv(%{sections: sections}))

      # Batch-6: descriptions justify and hyphenate; the rest of the document
      # keeps the global ragged-right setting (the masthead is the only other
      # justified block, and it is indented differently).
      assert source =~
               "#block(width: 100%)[\n#set par(justify: true)\n#set text(hyphenate: true)\nBuilt things fast."
    end

    test "the standard density is roomier than the compact one" do
      standard = Typst.render(cv(%{density: :standard}))
      compact = Typst.render(cv(%{density: :compact}))

      # compact preserves the tight one-page-CV spacing; standard (the default
      # for untouched members) uses upstream vutuv's 25mm margin plus roomier
      # leading and heading spacing.
      assert standard =~ ~s|#set page(paper: "a4", margin: 25mm)|
      assert standard =~ "leading: 0.7em, spacing: 0.7em"
      assert standard =~ "block(above: 16pt, below: 10pt, width: 100%)"
      assert compact =~ ~s|#set page(paper: "a4", margin: 22mm)|
      assert compact =~ "leading: 0.55em, spacing: 0.55em"
      assert compact =~ "block(above: 10pt, below: 6pt, width: 100%)"
    end

    test "concise listing modes keep the plain item description" do
      entry = %{
        title: "Chess",
        organization: "Club",
        description: "Meets **weekly**"
      }

      for {mode, label} <- [
            {"comma", "Chess, Club, Meets weekly"},
            {"inline", "Chess, Club (Meets weekly)"},
            {"bullets", "Chess, Club (Meets weekly)"}
          ] do
        sections = [%{heading: "Interests", listing_mode: mode, entries: [entry]}]
        source = Typst.render(cv(%{sections: sections}))
        assert source =~ label, mode
      end
    end

    test "renders description paragraphs and lists with escaped content" do
      sections = [
        %{
          heading: "Experience",
          entries: [
            %{
              role: "Engineer",
              period: nil,
              description: "- Built things\n- Fixed things"
            }
          ]
        }
      ]

      source = Typst.render(cv(%{sections: sections}))

      assert source =~ ~S|#list([Built things], [Fixed things])|
    end

    test "renders an ordered list and line breaks inside a paragraph" do
      sections = [
        %{
          heading: "Experience",
          entries: [
            %{
              role: "Engineer",
              period: nil,
              description: "line one\nline two\n\n1. first\n2. second"
            }
          ]
        }
      ]

      source = Typst.render(cv(%{sections: sections}))

      assert source =~ "line one #linebreak() line two"
      assert source =~ ~S|#enum([first], [second])|
    end
  end
end
