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
        sections: [
          %{
            heading: "Experience",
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

    test "uses bold role headings, a right-aligned grid date and a plain faculty" do
      sections = [
        %{
          heading: "Education",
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
      assert source =~ "\nFaculty 0]"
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

      assert source =~ "#heading(level: 2)[Engineer]\nAcme]"
      refute source =~ "Engineer, Acme"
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
